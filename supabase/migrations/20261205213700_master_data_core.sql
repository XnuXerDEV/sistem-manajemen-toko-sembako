-- ============================================================================
-- 20261205213700_master_data_core.sql
-- Tahap 4a: kategori, satuan, produk, alias, dan biaya referensi.
--
-- Kode hasil domain:
--   MD01 : data duplikat (nama kategori per parent, kode unit, SKU, alias)
--   MD02 : argumen atau keadaan data tidak valid
--   MD03 : referensi atau data master tidak ditemukan
--
-- AUTH1: tidak terautentikasi/profil tidak aktif.
-- AUTH2: role tidak diizinkan.
-- Seluruh mutasi hanya melalui RPC SECURITY DEFINER. Audit DENIED ditulis
-- untuk setiap penolakan tanpa deduplikasi; sukses mencatat nilai lama/baru.
--
-- product_costs adalah HPP referensi untuk margin saja. HPP transaksi berasal
-- dari batch FIFO pada tahap persediaan. Tidak ada harga jual/konversi satuan.
-- ============================================================================

CREATE SEQUENCE public.product_sku_seq AS BIGINT START WITH 1 INCREMENT BY 1 NO CYCLE;
REVOKE ALL ON SEQUENCE public.product_sku_seq FROM PUBLIC, anon, authenticated, service_role;

CREATE TABLE public.categories (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  parent_id UUID REFERENCES public.categories(id) ON DELETE RESTRICT,
  name TEXT NOT NULL CHECK (length(btrim(name)) > 0),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  updated_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT
);

CREATE UNIQUE INDEX uq_categories_root_name_ci
  ON public.categories (lower(btrim(name)))
  WHERE parent_id IS NULL;
CREATE UNIQUE INDEX uq_categories_child_name_ci
  ON public.categories (parent_id, lower(btrim(name)))
  WHERE parent_id IS NOT NULL;
CREATE INDEX idx_categories_parent_id ON public.categories(parent_id);

CREATE TABLE public.units (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  code TEXT NOT NULL UNIQUE CHECK (length(btrim(code)) > 0),
  name TEXT NOT NULL CHECK (length(btrim(name)) > 0),
  allow_fraction BOOLEAN NOT NULL DEFAULT false,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  updated_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT
);

CREATE TABLE public.products (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sku TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL CHECK (length(btrim(name)) > 0),
  category_id UUID NOT NULL REFERENCES public.categories(id) ON DELETE RESTRICT,
  base_unit_id UUID NOT NULL REFERENCES public.units(id) ON DELETE RESTRICT,
  purchase_unit_id UUID NOT NULL REFERENCES public.units(id) ON DELETE RESTRICT,
  sale_unit_id UUID NOT NULL REFERENCES public.units(id) ON DELETE RESTRICT,
  min_stock NUMERIC NOT NULL DEFAULT 0 CHECK (min_stock >= 0),
  photo_path TEXT,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  updated_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT
);
CREATE INDEX idx_products_category_id ON public.products(category_id);
CREATE INDEX idx_products_base_unit_id ON public.products(base_unit_id);

CREATE TABLE public.product_aliases (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  alias TEXT NOT NULL CHECK (length(btrim(alias)) > 0),
  alias_normalized TEXT GENERATED ALWAYS AS (
    regexp_replace(lower(btrim(alias)), '[[:space:]]+', ' ', 'g')
  ) STORED,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  updated_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  CONSTRAINT uq_product_aliases_alias_normalized UNIQUE (alias_normalized)
);
CREATE INDEX idx_product_aliases_product_id ON public.product_aliases(product_id);

CREATE TABLE public.product_costs (
  product_id UUID PRIMARY KEY REFERENCES public.products(id) ON DELETE RESTRICT,
  reference_cost BIGINT NOT NULL CHECK (reference_cost >= 0),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT
);

-- Hierarki kategori dibatasi root -> child. Advisory lock mencegah dua
-- perubahan parent bersamaan membentuk siklus/kedalaman lebih dari dua.
CREATE OR REPLACE FUNCTION public.fn_master_data_category_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_parent_parent_id UUID;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('public.categories.hierarchy'));

  IF NEW.parent_id IS NULL THEN
    RETURN NEW;
  END IF;

  IF NEW.parent_id = NEW.id THEN
    RAISE EXCEPTION 'Kategori tidak boleh menjadi parent dirinya sendiri'
      USING ERRCODE = '23514';
  END IF;

  SELECT parent_id INTO v_parent_parent_id
  FROM public.categories
  WHERE id = NEW.parent_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Parent kategori tidak ditemukan' USING ERRCODE = '23503';
  END IF;

  IF v_parent_parent_id IS NOT NULL THEN
    RAISE EXCEPTION 'Kategori hanya boleh memiliki maksimal dua tingkat'
      USING ERRCODE = '23514';
  END IF;

  IF TG_OP = 'UPDATE' AND EXISTS (
    SELECT 1 FROM public.categories WHERE parent_id = OLD.id
  ) THEN
    RAISE EXCEPTION 'Kategori yang memiliki child harus tetap menjadi kategori root'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_categories_guard_parent
  BEFORE INSERT OR UPDATE ON public.categories
  FOR EACH ROW EXECUTE FUNCTION public.fn_master_data_category_guard();

CREATE OR REPLACE FUNCTION public.fn_master_data_product_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_sku_number BIGINT;
  v_allow_fraction BOOLEAN;
BEGIN
  IF TG_OP = 'INSERT' THEN
    v_sku_number := nextval('public.product_sku_seq'::regclass);
    NEW.sku := 'SKU-' || CASE
      WHEN v_sku_number < 1000000 THEN lpad(v_sku_number::TEXT, 6, '0')
      ELSE v_sku_number::TEXT
    END;
  ELSIF NEW.sku IS DISTINCT FROM OLD.sku THEN
    RAISE EXCEPTION 'SKU tidak dapat diubah' USING ERRCODE = '23514';
  END IF;

  SELECT allow_fraction INTO v_allow_fraction
  FROM public.units
  WHERE id = NEW.base_unit_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Satuan dasar tidak ditemukan' USING ERRCODE = '23503';
  END IF;

  IF NEW.min_stock IS NULL OR NEW.min_stock < 0 THEN
    RAISE EXCEPTION 'min_stock harus bilangan NUMERIC >= 0' USING ERRCODE = '23514';
  END IF;

  IF NOT v_allow_fraction AND NEW.min_stock <> trunc(NEW.min_stock) THEN
    RAISE EXCEPTION 'min_stock pecahan tidak diizinkan untuk satuan dasar ini'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_products_guard
  BEFORE INSERT OR UPDATE ON public.products
  FOR EACH ROW EXECUTE FUNCTION public.fn_master_data_product_guard();

CREATE OR REPLACE FUNCTION public.fn_master_data_audit_write(
  p_action TEXT,
  p_entity_type TEXT,
  p_entity_id TEXT,
  p_outcome TEXT,
  p_old_values JSONB DEFAULT NULL,
  p_new_values JSONB DEFAULT NULL,
  p_reason TEXT DEFAULT NULL,
  p_metadata JSONB DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID := auth.uid();
  v_role TEXT;
  v_is_active BOOLEAN := false;
  v_profile_exists BOOLEAN := false;
BEGIN
  IF v_actor IS NOT NULL THEN
    SELECT role_code, is_active INTO v_role, v_is_active
    FROM public.profiles
    WHERE user_id = v_actor;
    v_profile_exists := FOUND;
  END IF;

  IF v_profile_exists AND v_is_active THEN
    PERFORM public.fn_foundation_audit_write(
      p_action, p_entity_type, p_entity_id, p_outcome,
      NULL, NULL, p_old_values, p_new_values, p_reason, p_metadata
    );
    RETURN;
  END IF;

  -- AUTH1 may have no profile or no login, so the common helper cannot be used.
  INSERT INTO public.audit_logs (
    actor_user_id, actor_role_code, action, entity_type, entity_id,
    old_values, new_values, reason, outcome, metadata
  ) VALUES (
    CASE WHEN v_profile_exists THEN v_actor ELSE NULL END,
    CASE WHEN v_profile_exists THEN v_role ELSE NULL END,
    p_action, p_entity_type, p_entity_id,
    p_old_values, p_new_values, p_reason, p_outcome,
    COALESCE(p_metadata, '{}'::JSONB)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_master_data_deny(
  p_action TEXT,
  p_entity_type TEXT,
  p_entity_id TEXT,
  p_code TEXT,
  p_message TEXT,
  p_old_values JSONB DEFAULT NULL,
  p_attempt JSONB DEFAULT NULL,
  p_reason TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  PERFORM public.fn_master_data_audit_write(
    p_action, p_entity_type, p_entity_id, 'DENIED',
    p_old_values, p_attempt, COALESCE(p_reason, p_message),
    jsonb_build_object('error_code', p_code)
  );
  RETURN public.fn_foundation_result_deny(
    p_code, p_message, COALESCE(p_attempt, '{}'::JSONB)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_master_data_authorize(
  p_action TEXT,
  p_entity_type TEXT,
  p_entity_id TEXT,
  p_required_role TEXT,
  p_attempt JSONB DEFAULT NULL,
  p_reason TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID := auth.uid();
  v_role TEXT;
BEGIN
  IF v_actor IS NULL THEN
    RETURN public.fn_master_data_deny(
      p_action, p_entity_type, p_entity_id, 'AUTH1',
      'Membutuhkan pengguna terautentikasi.',
      NULL, p_attempt, p_reason
    );
  END IF;

  SELECT role_code INTO v_role
  FROM public.profiles
  WHERE user_id = v_actor AND is_active = true;

  IF v_role IS NULL THEN
    RETURN public.fn_master_data_deny(
      p_action, p_entity_type, p_entity_id, 'AUTH1',
      'Profil tidak aktif atau tidak ditemukan.',
      NULL, p_attempt, p_reason
    );
  END IF;

  IF (p_required_role = 'ADMIN' AND v_role <> 'ADMIN')
     OR (p_required_role = 'MANAGER' AND v_role NOT IN ('OWNER', 'ADMIN')) THEN
    RETURN public.fn_master_data_deny(
      p_action, p_entity_type, p_entity_id, 'AUTH2',
      CASE p_required_role
        WHEN 'ADMIN' THEN 'Hanya ADMIN yang boleh menulis master data.'
        ELSE 'Hanya OWNER atau ADMIN yang boleh membaca biaya referensi.'
      END,
      NULL,
      COALESCE(p_attempt, '{}'::JSONB) || jsonb_build_object('attempted_role', v_role),
      p_reason
    );
  END IF;

  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_master_data_validate_product(
  p_name TEXT,
  p_category_id UUID,
  p_base_unit_id UUID,
  p_purchase_unit_id UUID,
  p_sale_unit_id UUID,
  p_min_stock NUMERIC
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_allow_fraction BOOLEAN;
  v_is_active BOOLEAN;
BEGIN
  IF p_name IS NULL OR length(btrim(p_name)) = 0
     OR p_min_stock IS NULL OR p_min_stock < 0 THEN
    RETURN jsonb_build_object('code', 'MD02', 'message', 'Nama produk dan min_stock >= 0 wajib valid.');
  END IF;

  SELECT is_active INTO v_is_active
  FROM public.categories
  WHERE id = p_category_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('code', 'MD03', 'message', 'Kategori produk tidak ditemukan.');
  END IF;
  IF NOT v_is_active THEN
    RETURN jsonb_build_object('code', 'MD02', 'message', 'Kategori produk tidak aktif.');
  END IF;

  SELECT allow_fraction, is_active INTO v_allow_fraction, v_is_active
  FROM public.units WHERE id = p_base_unit_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('code', 'MD03', 'message', 'Satuan dasar tidak ditemukan.');
  END IF;
  IF NOT v_is_active THEN
    RETURN jsonb_build_object('code', 'MD02', 'message', 'Satuan dasar tidak aktif.');
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.units WHERE id = p_purchase_unit_id)
     OR NOT EXISTS (SELECT 1 FROM public.units WHERE id = p_sale_unit_id) THEN
    RETURN jsonb_build_object('code', 'MD03', 'message', 'Satuan pembelian atau penjualan tidak ditemukan.');
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.units
    WHERE id IN (p_purchase_unit_id, p_sale_unit_id)
      AND NOT is_active
  ) THEN
    RETURN jsonb_build_object('code', 'MD02', 'message', 'Satuan pembelian atau penjualan tidak aktif.');
  END IF;

  IF NOT v_allow_fraction AND p_min_stock <> trunc(p_min_stock) THEN
    RETURN jsonb_build_object('code', 'MD02', 'message', 'min_stock pecahan tidak diizinkan untuk satuan dasar ini.');
  END IF;

  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.master_category_upsert(
  p_name TEXT,
  p_parent_id UUID DEFAULT NULL,
  p_is_active BOOLEAN DEFAULT true,
  p_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_old public.categories%ROWTYPE;
  v_new public.categories%ROWTYPE;
  v_parent_parent UUID;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_category_upsert', 'categories', p_id::TEXT, 'ADMIN',
    jsonb_build_object('name', p_name, 'parent_id', p_parent_id, 'is_active', p_is_active)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_name IS NULL OR length(btrim(p_name)) = 0 OR p_is_active IS NULL THEN
    RETURN public.fn_master_data_deny(
      'master_category_upsert', 'categories', p_id::TEXT, 'MD02',
      'Nama kategori dan status aktif wajib valid.',
      NULL, jsonb_build_object('name', p_name, 'parent_id', p_parent_id, 'is_active', p_is_active)
    );
  END IF;

  IF p_id IS NOT NULL THEN
    SELECT * INTO v_old FROM public.categories WHERE id = p_id FOR UPDATE;
    IF NOT FOUND THEN
      RETURN public.fn_master_data_deny(
        'master_category_upsert', 'categories', p_id::TEXT, 'MD03',
        'Kategori tidak ditemukan.', NULL,
        jsonb_build_object('name', p_name, 'parent_id', p_parent_id)
      );
    END IF;
  END IF;

  IF p_id IS NOT NULL AND v_old.is_active AND NOT p_is_active
     AND (
       EXISTS (
         SELECT 1 FROM public.categories
         WHERE parent_id = p_id AND is_active
       )
       OR EXISTS (
         SELECT 1 FROM public.products
         WHERE category_id = p_id AND is_active
       )
     ) THEN
    RETURN public.fn_master_data_deny(
      'master_category_upsert', 'categories', p_id::TEXT, 'MD02',
      'Kategori yang memiliki subkategori aktif atau produk aktif tidak dapat dinonaktifkan.',
      to_jsonb(v_old), jsonb_build_object('name', p_name, 'parent_id', p_parent_id, 'is_active', p_is_active)
    );
  END IF;

  IF p_parent_id IS NOT NULL THEN
    SELECT parent_id INTO v_parent_parent
    FROM public.categories WHERE id = p_parent_id;
    IF NOT FOUND THEN
      RETURN public.fn_master_data_deny(
        'master_category_upsert', 'categories', p_id::TEXT, 'MD03',
        'Parent kategori tidak ditemukan.',
        CASE WHEN p_id IS NULL THEN NULL ELSE to_jsonb(v_old) END,
        jsonb_build_object('name', p_name, 'parent_id', p_parent_id)
      );
    END IF;
    IF v_parent_parent IS NOT NULL
       OR p_parent_id = p_id
       OR (p_id IS NOT NULL AND EXISTS (
         SELECT 1 FROM public.categories WHERE parent_id = p_id
       )) THEN
      RETURN public.fn_master_data_deny(
        'master_category_upsert', 'categories', p_id::TEXT, 'MD02',
        'Hierarki kategori maksimal dua tingkat dan tidak boleh membentuk siklus.',
        CASE WHEN p_id IS NULL THEN NULL ELSE to_jsonb(v_old) END,
        jsonb_build_object('name', p_name, 'parent_id', p_parent_id)
      );
    END IF;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.categories
    WHERE parent_id IS NOT DISTINCT FROM p_parent_id
      AND lower(btrim(name)) = lower(btrim(p_name))
      AND id IS DISTINCT FROM p_id
  ) THEN
    RETURN public.fn_master_data_deny(
      'master_category_upsert', 'categories', p_id::TEXT, 'MD01',
      'Nama kategori sudah digunakan pada parent yang sama.',
      CASE WHEN p_id IS NULL THEN NULL ELSE to_jsonb(v_old) END,
      jsonb_build_object('name', p_name, 'parent_id', p_parent_id)
    );
  END IF;

  BEGIN
    IF p_id IS NULL THEN
      INSERT INTO public.categories (
        parent_id, name, is_active, created_by, updated_by
      ) VALUES (
        p_parent_id, btrim(p_name), p_is_active, auth.uid(), auth.uid()
      ) RETURNING * INTO v_new;
    ELSE
      UPDATE public.categories
      SET parent_id = p_parent_id,
          name = btrim(p_name),
          is_active = p_is_active,
          updated_at = now(),
          updated_by = auth.uid()
      WHERE id = p_id
      RETURNING * INTO v_new;
    END IF;
  EXCEPTION
    WHEN unique_violation THEN
      RETURN public.fn_master_data_deny(
        'master_category_upsert', 'categories', p_id::TEXT, 'MD01',
        'Nama kategori sudah digunakan pada parent yang sama.',
        CASE WHEN p_id IS NULL THEN NULL ELSE to_jsonb(v_old) END,
        jsonb_build_object('name', p_name, 'parent_id', p_parent_id)
      );
    WHEN check_violation THEN
      RETURN public.fn_master_data_deny(
        'master_category_upsert', 'categories', p_id::TEXT, 'MD02',
        'Hierarki atau data kategori tidak valid.',
        CASE WHEN p_id IS NULL THEN NULL ELSE to_jsonb(v_old) END,
        jsonb_build_object('name', p_name, 'parent_id', p_parent_id)
      );
    WHEN foreign_key_violation THEN
      RETURN public.fn_master_data_deny(
        'master_category_upsert', 'categories', p_id::TEXT, 'MD03',
        'Parent kategori tidak ditemukan.',
        CASE WHEN p_id IS NULL THEN NULL ELSE to_jsonb(v_old) END,
        jsonb_build_object('name', p_name, 'parent_id', p_parent_id)
      );
  END;

  PERFORM public.fn_master_data_audit_write(
    'master_category_upsert', 'categories', v_new.id::TEXT, 'SUCCESS',
    CASE WHEN p_id IS NULL THEN NULL ELSE to_jsonb(v_old) END,
    to_jsonb(v_new)
  );
  RETURN public.fn_foundation_result_ok(to_jsonb(v_new));
END;
$$;

CREATE OR REPLACE FUNCTION public.master_unit_upsert(
  p_code TEXT,
  p_name TEXT,
  p_allow_fraction BOOLEAN,
  p_is_active BOOLEAN DEFAULT true,
  p_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_old public.units%ROWTYPE;
  v_new public.units%ROWTYPE;
  v_old_values JSONB;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_unit_upsert', 'units', p_id::TEXT, 'ADMIN',
    jsonb_build_object('code', p_code, 'name', p_name, 'allow_fraction', p_allow_fraction, 'is_active', p_is_active)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_code IS NULL OR length(btrim(p_code)) = 0
     OR p_name IS NULL OR length(btrim(p_name)) = 0
     OR p_allow_fraction IS NULL OR p_is_active IS NULL THEN
    RETURN public.fn_master_data_deny(
      'master_unit_upsert', 'units', p_id::TEXT, 'MD02',
      'Kode, nama, allow_fraction, dan status aktif wajib valid.',
      NULL, jsonb_build_object('code', p_code, 'name', p_name)
    );
  END IF;

  IF p_id IS NOT NULL THEN
    SELECT * INTO v_old FROM public.units WHERE id = p_id FOR UPDATE;
    IF NOT FOUND THEN
      RETURN public.fn_master_data_deny(
        'master_unit_upsert', 'units', p_id::TEXT, 'MD03',
        'Satuan tidak ditemukan.', NULL, jsonb_build_object('code', p_code, 'name', p_name)
      );
    END IF;
  END IF;

  v_old_values := CASE WHEN p_id IS NULL THEN NULL ELSE to_jsonb(v_old) END;

  IF p_id IS NOT NULL AND v_old.is_active AND NOT p_is_active
     AND EXISTS (
       SELECT 1
       FROM public.products
       WHERE is_active
         AND p_id IN (base_unit_id, purchase_unit_id, sale_unit_id)
     ) THEN
    RETURN public.fn_master_data_deny(
      'master_unit_upsert', 'units', p_id::TEXT, 'MD02',
      'Satuan yang digunakan produk aktif tidak dapat dinonaktifkan.',
      v_old_values, jsonb_build_object('code', p_code, 'name', p_name, 'is_active', p_is_active)
    );
  END IF;

  IF p_id IS NOT NULL AND v_old.allow_fraction AND NOT p_allow_fraction
     AND EXISTS (
       SELECT 1 FROM public.products
       WHERE base_unit_id = p_id AND min_stock <> trunc(min_stock)
     ) THEN
    RETURN public.fn_master_data_deny(
      'master_unit_upsert', 'units', p_id::TEXT, 'MD02',
      'Satuan yang memiliki produk dengan min_stock pecahan tidak dapat diubah menjadi satuan integer.',
      v_old_values, jsonb_build_object('code', p_code, 'allow_fraction', p_allow_fraction)
    );
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.units
    WHERE code = btrim(p_code) AND id IS DISTINCT FROM p_id
  ) THEN
    RETURN public.fn_master_data_deny(
      'master_unit_upsert', 'units', p_id::TEXT, 'MD01',
      'Kode satuan sudah digunakan.', v_old_values,
      jsonb_build_object('code', p_code, 'name', p_name)
    );
  END IF;

  BEGIN
    IF p_id IS NULL THEN
      INSERT INTO public.units (
        code, name, allow_fraction, is_active, created_by, updated_by
      ) VALUES (
        btrim(p_code), btrim(p_name), p_allow_fraction, p_is_active, auth.uid(), auth.uid()
      ) RETURNING * INTO v_new;
    ELSE
      UPDATE public.units
      SET code = btrim(p_code), name = btrim(p_name),
          allow_fraction = p_allow_fraction, is_active = p_is_active,
          updated_at = now(), updated_by = auth.uid()
      WHERE id = p_id
      RETURNING * INTO v_new;
    END IF;
  EXCEPTION
    WHEN unique_violation THEN
      RETURN public.fn_master_data_deny(
        'master_unit_upsert', 'units', p_id::TEXT, 'MD01',
        'Kode satuan sudah digunakan.', v_old_values,
        jsonb_build_object('code', p_code, 'name', p_name)
      );
    WHEN check_violation THEN
      RETURN public.fn_master_data_deny(
        'master_unit_upsert', 'units', p_id::TEXT, 'MD02',
        'Data satuan tidak valid.', v_old_values,
        jsonb_build_object('code', p_code, 'name', p_name)
      );
  END;

  PERFORM public.fn_master_data_audit_write(
    'master_unit_upsert', 'units', v_new.id::TEXT, 'SUCCESS',
    CASE WHEN p_id IS NULL THEN NULL ELSE to_jsonb(v_old) END,
    to_jsonb(v_new)
  );
  RETURN public.fn_foundation_result_ok(to_jsonb(v_new));
END;
$$;

CREATE OR REPLACE FUNCTION public.master_product_create(
  p_name TEXT,
  p_category_id UUID,
  p_base_unit_id UUID,
  p_purchase_unit_id UUID,
  p_sale_unit_id UUID,
  p_min_stock NUMERIC DEFAULT 0,
  p_photo_path TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_validation JSONB;
  v_new public.products%ROWTYPE;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_product_create', 'products', NULL, 'ADMIN',
    jsonb_build_object('name', p_name, 'category_id', p_category_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_validation := public.fn_master_data_validate_product(
    p_name, p_category_id, p_base_unit_id, p_purchase_unit_id, p_sale_unit_id, p_min_stock
  );
  IF v_validation IS NOT NULL THEN
    RETURN public.fn_master_data_deny(
      'master_product_create', 'products', NULL,
      v_validation->>'code', v_validation->>'message', NULL,
      jsonb_build_object('name', p_name, 'category_id', p_category_id, 'min_stock', p_min_stock)
    );
  END IF;

  BEGIN
    INSERT INTO public.products (
      name, category_id, base_unit_id, purchase_unit_id, sale_unit_id,
      min_stock, photo_path, is_active, created_by, updated_by
    ) VALUES (
      btrim(p_name), p_category_id, p_base_unit_id, p_purchase_unit_id, p_sale_unit_id,
      p_min_stock, p_photo_path, true, auth.uid(), auth.uid()
    ) RETURNING * INTO v_new;
  EXCEPTION
    WHEN unique_violation THEN
      RETURN public.fn_master_data_deny(
        'master_product_create', 'products', NULL, 'MD01',
        'SKU produk duplikat.', NULL, jsonb_build_object('name', p_name)
      );
    WHEN check_violation THEN
      RETURN public.fn_master_data_deny(
        'master_product_create', 'products', NULL, 'MD02',
        'Data produk atau min_stock tidak valid.', NULL,
        jsonb_build_object('name', p_name, 'min_stock', p_min_stock)
      );
    WHEN foreign_key_violation THEN
      RETURN public.fn_master_data_deny(
        'master_product_create', 'products', NULL, 'MD03',
        'Kategori atau satuan produk tidak ditemukan.', NULL,
        jsonb_build_object('name', p_name, 'category_id', p_category_id)
      );
  END;

  PERFORM public.fn_master_data_audit_write(
    'master_product_create', 'products', v_new.id::TEXT, 'SUCCESS',
    NULL, to_jsonb(v_new)
  );
  RETURN public.fn_foundation_result_ok(to_jsonb(v_new));
END;
$$;

CREATE OR REPLACE FUNCTION public.master_product_update(
  p_id UUID,
  p_name TEXT,
  p_category_id UUID,
  p_base_unit_id UUID,
  p_purchase_unit_id UUID,
  p_sale_unit_id UUID,
  p_min_stock NUMERIC,
  p_photo_path TEXT,
  p_is_active BOOLEAN
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_validation JSONB;
  v_old public.products%ROWTYPE;
  v_new public.products%ROWTYPE;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_product_update', 'products', p_id::TEXT, 'ADMIN',
    jsonb_build_object('name', p_name, 'category_id', p_category_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  SELECT * INTO v_old FROM public.products WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_product_update', 'products', p_id::TEXT, 'MD03',
      'Produk tidak ditemukan.', NULL, jsonb_build_object('id', p_id)
    );
  END IF;

  v_validation := public.fn_master_data_validate_product(
    p_name, p_category_id, p_base_unit_id, p_purchase_unit_id, p_sale_unit_id, p_min_stock
  );
  IF v_validation IS NOT NULL OR p_is_active IS NULL THEN
    RETURN public.fn_master_data_deny(
      'master_product_update', 'products', p_id::TEXT,
      COALESCE(v_validation->>'code', 'MD02'),
      COALESCE(v_validation->>'message', 'Status aktif produk wajib valid.'),
      to_jsonb(v_old),
      jsonb_build_object('name', p_name, 'category_id', p_category_id, 'min_stock', p_min_stock)
    );
  END IF;

  BEGIN
    UPDATE public.products
    SET name = btrim(p_name), category_id = p_category_id,
        base_unit_id = p_base_unit_id, purchase_unit_id = p_purchase_unit_id,
        sale_unit_id = p_sale_unit_id, min_stock = p_min_stock,
        photo_path = p_photo_path, is_active = p_is_active,
        updated_at = now(), updated_by = auth.uid()
    WHERE id = p_id
    RETURNING * INTO v_new;
  EXCEPTION
    WHEN check_violation THEN
      RETURN public.fn_master_data_deny(
        'master_product_update', 'products', p_id::TEXT, 'MD02',
        'Data produk atau min_stock tidak valid.', to_jsonb(v_old),
        jsonb_build_object('name', p_name, 'min_stock', p_min_stock)
      );
    WHEN foreign_key_violation THEN
      RETURN public.fn_master_data_deny(
        'master_product_update', 'products', p_id::TEXT, 'MD03',
        'Kategori atau satuan produk tidak ditemukan.', to_jsonb(v_old),
        jsonb_build_object('category_id', p_category_id)
      );
  END;

  PERFORM public.fn_master_data_audit_write(
    'master_product_update', 'products', p_id::TEXT, 'SUCCESS',
    to_jsonb(v_old), to_jsonb(v_new)
  );
  RETURN public.fn_foundation_result_ok(to_jsonb(v_new));
END;
$$;

CREATE OR REPLACE FUNCTION public.master_product_set_active(
  p_id UUID,
  p_is_active BOOLEAN
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_old public.products%ROWTYPE;
  v_new public.products%ROWTYPE;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_product_set_active', 'products', p_id::TEXT, 'ADMIN',
    jsonb_build_object('is_active', p_is_active)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_is_active IS NULL THEN
    RETURN public.fn_master_data_deny(
      'master_product_set_active', 'products', p_id::TEXT, 'MD02',
      'Status aktif produk wajib diisi.', NULL,
      jsonb_build_object('is_active', p_is_active)
    );
  END IF;

  SELECT * INTO v_old FROM public.products WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_product_set_active', 'products', p_id::TEXT, 'MD03',
      'Produk tidak ditemukan.', NULL, jsonb_build_object('id', p_id)
    );
  END IF;

  UPDATE public.products
  SET is_active = p_is_active, updated_at = now(), updated_by = auth.uid()
  WHERE id = p_id
  RETURNING * INTO v_new;

  PERFORM public.fn_master_data_audit_write(
    'master_product_set_active', 'products', p_id::TEXT, 'SUCCESS',
    to_jsonb(v_old), to_jsonb(v_new)
  );
  RETURN public.fn_foundation_result_ok(to_jsonb(v_new));
END;
$$;

CREATE OR REPLACE FUNCTION public.master_alias_add(
  p_product_id UUID,
  p_alias TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_new public.product_aliases%ROWTYPE;
  v_normalized TEXT;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_alias_add', 'product_aliases', NULL, 'ADMIN',
    jsonb_build_object('product_id', p_product_id, 'alias', p_alias)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_alias IS NULL OR length(btrim(p_alias)) = 0 THEN
    RETURN public.fn_master_data_deny(
      'master_alias_add', 'product_aliases', NULL, 'MD02',
      'Alias wajib diisi.', NULL, jsonb_build_object('product_id', p_product_id)
    );
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.products WHERE id = p_product_id) THEN
    RETURN public.fn_master_data_deny(
      'master_alias_add', 'product_aliases', NULL, 'MD03',
      'Produk tidak ditemukan.', NULL, jsonb_build_object('product_id', p_product_id)
    );
  END IF;

  v_normalized := regexp_replace(lower(btrim(p_alias)), '[[:space:]]+', ' ', 'g');
  IF EXISTS (
    SELECT 1 FROM public.product_aliases WHERE alias_normalized = v_normalized
  ) THEN
    RETURN public.fn_master_data_deny(
      'master_alias_add', 'product_aliases', NULL, 'MD01',
      'Alias sudah digunakan secara global.', NULL,
      jsonb_build_object('product_id', p_product_id, 'alias_normalized', v_normalized)
    );
  END IF;

  BEGIN
    INSERT INTO public.product_aliases (
      product_id, alias, is_active, created_by, updated_by
    ) VALUES (
      p_product_id, btrim(p_alias), true, auth.uid(), auth.uid()
    ) RETURNING * INTO v_new;
  EXCEPTION
    WHEN unique_violation THEN
      RETURN public.fn_master_data_deny(
        'master_alias_add', 'product_aliases', NULL, 'MD01',
        'Alias sudah digunakan secara global.', NULL,
        jsonb_build_object('product_id', p_product_id, 'alias_normalized', v_normalized)
      );
    WHEN foreign_key_violation THEN
      RETURN public.fn_master_data_deny(
        'master_alias_add', 'product_aliases', NULL, 'MD03',
        'Produk tidak ditemukan.', NULL, jsonb_build_object('product_id', p_product_id)
      );
  END;

  PERFORM public.fn_master_data_audit_write(
    'master_alias_add', 'product_aliases', v_new.id::TEXT, 'SUCCESS',
    NULL, to_jsonb(v_new)
  );
  RETURN public.fn_foundation_result_ok(to_jsonb(v_new));
END;
$$;

CREATE OR REPLACE FUNCTION public.master_alias_remove(p_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_old public.product_aliases%ROWTYPE;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_alias_remove', 'product_aliases', p_id::TEXT, 'ADMIN',
    jsonb_build_object('id', p_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  DELETE FROM public.product_aliases WHERE id = p_id RETURNING * INTO v_old;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_alias_remove', 'product_aliases', p_id::TEXT, 'MD03',
      'Alias tidak ditemukan.', NULL, jsonb_build_object('id', p_id)
    );
  END IF;

  PERFORM public.fn_master_data_audit_write(
    'master_alias_remove', 'product_aliases', p_id::TEXT, 'SUCCESS',
    to_jsonb(v_old), NULL
  );
  RETURN public.fn_foundation_result_ok(jsonb_build_object('id', p_id, 'removed', true));
END;
$$;

CREATE OR REPLACE FUNCTION public.master_cost_set(
  p_product_id UUID,
  p_reference_cost BIGINT,
  p_reason TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_old public.product_costs%ROWTYPE;
  v_new public.product_costs%ROWTYPE;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_cost_set', 'product_costs', p_product_id::TEXT, 'ADMIN',
    jsonb_build_object('product_id', p_product_id, 'reference_cost', p_reference_cost),
    p_reason
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_reason IS NULL OR length(btrim(p_reason)) = 0
     OR p_reference_cost IS NULL OR p_reference_cost < 0 THEN
    RETURN public.fn_master_data_deny(
      'master_cost_set', 'product_costs', p_product_id::TEXT, 'MD02',
      'Alasan wajib diisi dan reference_cost harus BIGINT >= 0.',
      NULL, jsonb_build_object('product_id', p_product_id, 'reference_cost', p_reference_cost),
      p_reason
    );
  END IF;

  PERFORM 1 FROM public.products WHERE id = p_product_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_cost_set', 'product_costs', p_product_id::TEXT, 'MD03',
      'Produk tidak ditemukan.', NULL, jsonb_build_object('product_id', p_product_id), p_reason
    );
  END IF;

  SELECT * INTO v_old FROM public.product_costs
  WHERE product_id = p_product_id FOR UPDATE;

  INSERT INTO public.product_costs (product_id, reference_cost, updated_at, updated_by)
  VALUES (p_product_id, p_reference_cost, now(), auth.uid())
  ON CONFLICT (product_id) DO UPDATE
    SET reference_cost = EXCLUDED.reference_cost,
        updated_at = EXCLUDED.updated_at,
        updated_by = EXCLUDED.updated_by
  RETURNING * INTO v_new;

  PERFORM public.fn_master_data_audit_write(
    'master_cost_set', 'product_costs', p_product_id::TEXT, 'SUCCESS',
    CASE WHEN v_old.product_id IS NULL THEN NULL ELSE to_jsonb(v_old) END,
    to_jsonb(v_new), btrim(p_reason)
  );
  RETURN public.fn_foundation_result_ok(to_jsonb(v_new));
END;
$$;

CREATE OR REPLACE FUNCTION public.master_cost_get(p_product_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_data JSONB;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_cost_get', 'product_costs', p_product_id::TEXT, 'MANAGER',
    jsonb_build_object('product_id', p_product_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  SELECT jsonb_build_object(
    'product_id', p.id,
    'reference_cost', c.reference_cost,
    'updated_at', c.updated_at,
    'updated_by', c.updated_by,
    'sku', p.sku,
    'name', p.name
  ) INTO v_data
  FROM public.products p
  LEFT JOIN public.product_costs c ON c.product_id = p.id
  WHERE p.id = p_product_id;

  IF v_data IS NULL THEN
    RETURN public.fn_master_data_deny(
      'master_cost_get', 'product_costs', p_product_id::TEXT, 'MD03',
      'Produk tidak ditemukan.', NULL,
      jsonb_build_object('product_id', p_product_id)
    );
  END IF;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

CREATE OR REPLACE FUNCTION public.master_cost_list(
  p_search TEXT DEFAULT NULL,
  p_category_id UUID DEFAULT NULL,
  p_is_active BOOLEAN DEFAULT NULL,
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_total BIGINT;
  v_items JSONB;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_cost_list', 'product_costs', NULL, 'MANAGER',
    jsonb_build_object(
      'search', p_search, 'category_id', p_category_id,
      'is_active', p_is_active, 'limit', p_limit, 'offset', p_offset
    )
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 100
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_master_data_deny(
      'master_cost_list', 'product_costs', NULL, 'MD02',
      'limit harus 1-100 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  IF p_category_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.categories WHERE id = p_category_id) THEN
    RETURN public.fn_master_data_deny(
      'master_cost_list', 'product_costs', NULL, 'MD03',
      'Kategori filter tidak ditemukan.', NULL,
      jsonb_build_object('category_id', p_category_id)
    );
  END IF;

  SELECT count(*) INTO v_total
  FROM public.products p
  LEFT JOIN public.product_costs c ON c.product_id = p.id
  WHERE (p_search IS NULL OR p.sku ILIKE '%' || btrim(p_search) || '%'
         OR p.name ILIKE '%' || btrim(p_search) || '%')
    AND (p_category_id IS NULL OR p.category_id = p_category_id)
    AND (p_is_active IS NULL OR p.is_active = p_is_active);

  SELECT COALESCE(jsonb_agg(to_jsonb(page_row)), '[]'::JSONB) INTO v_items
  FROM (
    SELECT p.id AS product_id, c.reference_cost, c.updated_at, c.updated_by,
           p.sku, p.name, p.category_id, p.is_active,
           c.product_id IS NOT NULL AS has_cost
    FROM public.products p
    LEFT JOIN public.product_costs c ON c.product_id = p.id
    WHERE (p_search IS NULL OR p.sku ILIKE '%' || btrim(p_search) || '%'
           OR p.name ILIKE '%' || btrim(p_search) || '%')
      AND (p_category_id IS NULL OR p.category_id = p_category_id)
      AND (p_is_active IS NULL OR p.is_active = p_is_active)
    ORDER BY p.sku
    LIMIT p_limit OFFSET p_offset
  ) AS page_row;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'items', v_items, 'total', v_total, 'limit', p_limit, 'offset', p_offset
  ));
END;
$$;

ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.categories FORCE ROW LEVEL SECURITY;
ALTER TABLE public.units ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.units FORCE ROW LEVEL SECURITY;
ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.products FORCE ROW LEVEL SECURITY;
ALTER TABLE public.product_aliases ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.product_aliases FORCE ROW LEVEL SECURITY;
ALTER TABLE public.product_costs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.product_costs FORCE ROW LEVEL SECURITY;

CREATE POLICY categories_select_active_user ON public.categories
  FOR SELECT TO authenticated
  USING (
    public.current_user_role() IN ('OWNER', 'ADMIN')
    OR (public.current_user_role() = 'CASHIER' AND is_active)
  );

CREATE POLICY units_select_active_user ON public.units
  FOR SELECT TO authenticated
  USING (
    public.current_user_role() IN ('OWNER', 'ADMIN')
    OR (public.current_user_role() = 'CASHIER' AND is_active)
  );

CREATE POLICY products_select_active_user ON public.products
  FOR SELECT TO authenticated
  USING (
    public.current_user_role() IN ('OWNER', 'ADMIN')
    OR (public.current_user_role() = 'CASHIER' AND is_active)
  );

CREATE POLICY product_aliases_select_active_user ON public.product_aliases
  FOR SELECT TO authenticated
  USING (
    public.current_user_role() IN ('OWNER', 'ADMIN')
    OR (public.current_user_role() = 'CASHIER' AND is_active)
  );

-- product_costs sengaja tanpa policy dan tanpa privilege SELECT langsung.
REVOKE ALL ON TABLE
  public.categories, public.units, public.products,
  public.product_aliases, public.product_costs
FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE
  public.categories, public.units, public.products, public.product_aliases
TO authenticated;

REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON TABLE
  public.categories, public.units, public.products, public.product_aliases
FROM authenticated;

REVOKE ALL ON FUNCTION public.fn_master_data_category_guard() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_master_data_product_guard() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_master_data_audit_write(TEXT, TEXT, TEXT, TEXT, JSONB, JSONB, TEXT, JSONB)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_master_data_deny(TEXT, TEXT, TEXT, TEXT, TEXT, JSONB, JSONB, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_master_data_authorize(TEXT, TEXT, TEXT, TEXT, JSONB, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_master_data_validate_product(TEXT, UUID, UUID, UUID, UUID, NUMERIC)
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.master_category_upsert(TEXT, UUID, BOOLEAN, UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_category_upsert(TEXT, UUID, BOOLEAN, UUID) TO authenticated;
REVOKE ALL ON FUNCTION public.master_unit_upsert(TEXT, TEXT, BOOLEAN, BOOLEAN, UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_unit_upsert(TEXT, TEXT, BOOLEAN, BOOLEAN, UUID) TO authenticated;
REVOKE ALL ON FUNCTION public.master_product_create(TEXT, UUID, UUID, UUID, UUID, NUMERIC, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_product_create(TEXT, UUID, UUID, UUID, UUID, NUMERIC, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.master_product_update(UUID, TEXT, UUID, UUID, UUID, UUID, NUMERIC, TEXT, BOOLEAN)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_product_update(UUID, TEXT, UUID, UUID, UUID, UUID, NUMERIC, TEXT, BOOLEAN)
  TO authenticated;
REVOKE ALL ON FUNCTION public.master_product_set_active(UUID, BOOLEAN)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_product_set_active(UUID, BOOLEAN) TO authenticated;
REVOKE ALL ON FUNCTION public.master_alias_add(UUID, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_alias_add(UUID, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.master_alias_remove(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_alias_remove(UUID) TO authenticated;
REVOKE ALL ON FUNCTION public.master_cost_set(UUID, BIGINT, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_cost_set(UUID, BIGINT, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.master_cost_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_cost_get(UUID) TO authenticated;
REVOKE ALL ON FUNCTION public.master_cost_list(TEXT, UUID, BOOLEAN, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_cost_list(TEXT, UUID, BOOLEAN, INTEGER, INTEGER)
  TO authenticated;
