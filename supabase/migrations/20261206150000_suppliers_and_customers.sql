-- ============================================================================
-- 20261206150000_suppliers_and_customers.sql
-- Tahap 4c-A: supplier, pelanggan, dan catatan append-only.
-- Kode: MD01 duplikat; MD02 tidak valid; MD03 tidak ditemukan.
-- AUTH1 autentikasi/profil gagal; AUTH2 role tidak berwenang.
-- ============================================================================

CREATE TABLE public.suppliers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL CHECK (length(btrim(name)) > 0),
  contact_person TEXT,
  phone TEXT,
  address TEXT,
  notes TEXT,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  updated_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT
);
CREATE UNIQUE INDEX uq_suppliers_name_normalized ON public.suppliers (lower(btrim(name)));
CREATE INDEX idx_suppliers_is_active ON public.suppliers (is_active);
CREATE TRIGGER trg_suppliers_set_updated_at
  BEFORE UPDATE ON public.suppliers
  FOR EACH ROW EXECUTE FUNCTION public.fn_set_updated_at();

CREATE TABLE public.customers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL CHECK (length(btrim(name)) > 0),
  phone TEXT NOT NULL CHECK (length(btrim(phone)) > 0),
  phone_normalized TEXT NOT NULL UNIQUE
    CHECK (phone_normalized ~ '^[0-9]{9,15}$'),
  address TEXT,
  category TEXT NOT NULL DEFAULT 'UMUM'
    CHECK (category IN ('UMUM', 'LANGGANAN', 'GROSIR')),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  updated_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT
);
CREATE INDEX idx_customers_name_lower ON public.customers (lower(name));
CREATE INDEX idx_customers_is_active ON public.customers (is_active);
CREATE TRIGGER trg_customers_set_updated_at
  BEFORE UPDATE ON public.customers
  FOR EACH ROW EXECUTE FUNCTION public.fn_set_updated_at();

CREATE TABLE public.customer_notes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id UUID NOT NULL REFERENCES public.customers(id) ON DELETE RESTRICT,
  note TEXT NOT NULL CHECK (length(btrim(note)) BETWEEN 1 AND 1000),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_customer_notes_customer_created_at
  ON public.customer_notes (customer_id, created_at DESC);

CREATE OR REPLACE FUNCTION public.fn_customer_notes_immutable()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'customer_notes bersifat append-only'
    USING ERRCODE = '42501';
END;
$$;
CREATE TRIGGER trg_customer_notes_immutable
  BEFORE UPDATE OR DELETE ON public.customer_notes
  FOR EACH ROW EXECUTE FUNCTION public.fn_customer_notes_immutable();

CREATE POLICY customers_select_staff ON public.customers
  FOR SELECT TO authenticated
  USING (
    public.current_user_role() IN ('OWNER', 'ADMIN')
    OR (public.current_user_role() = 'CASHIER' AND is_active)
  );
CREATE POLICY customer_notes_select_staff ON public.customer_notes
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.customers c
      WHERE c.id = customer_id
        AND (
          public.current_user_role() IN ('OWNER', 'ADMIN')
          OR (public.current_user_role() = 'CASHIER' AND c.is_active)
        )
    )
  );

ALTER TABLE public.suppliers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.suppliers FORCE ROW LEVEL SECURITY;
ALTER TABLE public.customers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customers FORCE ROW LEVEL SECURITY;
ALTER TABLE public.customer_notes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_notes FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.suppliers, public.customers, public.customer_notes
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.customers, public.customer_notes TO authenticated;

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

CREATE OR REPLACE FUNCTION public.master_supplier_upsert(
  p_name TEXT,
  p_contact_person TEXT,
  p_phone TEXT,
  p_address TEXT,
  p_notes TEXT,
  p_is_active BOOLEAN,
  p_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_old public.suppliers%ROWTYPE;
  v_new public.suppliers%ROWTYPE;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_supplier_upsert', 'suppliers', p_id::TEXT, 'ADMIN',
    jsonb_build_object('name', p_name, 'is_active', p_is_active)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_name IS NULL OR length(btrim(p_name)) = 0 OR p_is_active IS NULL THEN
    RETURN public.fn_master_data_deny(
      'master_supplier_upsert', 'suppliers', p_id::TEXT, 'MD02',
      'Nama supplier dan status aktif wajib valid.',
      NULL, jsonb_build_object('name', p_name, 'is_active', p_is_active)
    );
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO public.suppliers (
      name, contact_person, phone, address, notes, is_active, created_by, updated_by
    ) VALUES (
      btrim(p_name), NULLIF(btrim(p_contact_person), ''),
      NULLIF(btrim(p_phone), ''), NULLIF(btrim(p_address), ''),
      NULLIF(btrim(p_notes), ''), p_is_active, auth.uid(), auth.uid()
    ) RETURNING * INTO v_new;
  ELSE
    SELECT * INTO v_old FROM public.suppliers WHERE id = p_id FOR UPDATE;
    IF NOT FOUND THEN
      RETURN public.fn_master_data_deny(
        'master_supplier_upsert', 'suppliers', p_id::TEXT, 'MD03',
        'Supplier tidak ditemukan.', NULL, jsonb_build_object('id', p_id)
      );
    END IF;
    UPDATE public.suppliers
    SET name = btrim(p_name), contact_person = NULLIF(btrim(p_contact_person), ''),
        phone = NULLIF(btrim(p_phone), ''), address = NULLIF(btrim(p_address), ''),
        notes = NULLIF(btrim(p_notes), ''), is_active = p_is_active,
        updated_at = now(), updated_by = auth.uid()
    WHERE id = p_id RETURNING * INTO v_new;
  END IF;

  PERFORM public.fn_master_data_audit_write(
    'master_supplier_upsert', 'suppliers', v_new.id::TEXT, 'SUCCESS',
    CASE WHEN p_id IS NULL THEN NULL ELSE to_jsonb(v_old) END,
    to_jsonb(v_new)
  );
  RETURN public.fn_foundation_result_ok(to_jsonb(v_new));
EXCEPTION WHEN unique_violation THEN
  RETURN public.fn_master_data_deny(
    'master_supplier_upsert', 'suppliers', p_id::TEXT, 'MD01',
    'Nama supplier sudah digunakan.', NULL, jsonb_build_object('name', p_name)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.master_supplier_list(
  p_search TEXT DEFAULT NULL,
  p_include_inactive BOOLEAN DEFAULT false,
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
  v_search TEXT := NULLIF(btrim(p_search), '');
  v_items JSONB;
  v_total BIGINT;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_supplier_list', 'suppliers', NULL, 'MANAGER',
    jsonb_build_object('search', p_search, 'include_inactive', p_include_inactive,
      'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;
  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_master_data_deny(
      'master_supplier_list', 'suppliers', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  v_search := replace(replace(replace(v_search, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_');
  SELECT count(*) INTO v_total FROM public.suppliers s
  WHERE (p_include_inactive OR s.is_active)
    AND (
      v_search IS NULL
      OR s.name ILIKE '%' || v_search || '%' ESCAPE E'\\'
      OR COALESCE(s.contact_person, '') ILIKE '%' || v_search || '%' ESCAPE E'\\'
      OR COALESCE(s.phone, '') ILIKE '%' || v_search || '%' ESCAPE E'\\'
    );

  SELECT COALESCE(jsonb_agg(to_jsonb(page_row)), '[]'::JSONB) INTO v_items
  FROM (
    SELECT s.* FROM public.suppliers s
    WHERE (p_include_inactive OR s.is_active)
      AND (
        v_search IS NULL
        OR s.name ILIKE '%' || v_search || '%' ESCAPE E'\\'
        OR COALESCE(s.contact_person, '') ILIKE '%' || v_search || '%' ESCAPE E'\\'
        OR COALESCE(s.phone, '') ILIKE '%' || v_search || '%' ESCAPE E'\\'
      )
    ORDER BY s.name, s.id
    LIMIT p_limit OFFSET p_offset
  ) page_row;
  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'items', v_items, 'total', v_total, 'limit', p_limit, 'offset', p_offset
  ));
END;
$$;

CREATE OR REPLACE FUNCTION public.master_supplier_get(p_id UUID)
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
    'master_supplier_get', 'suppliers', p_id::TEXT, 'MANAGER',
    jsonb_build_object('id', p_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;
  SELECT to_jsonb(s) INTO v_data FROM public.suppliers s WHERE s.id = p_id;
  IF v_data IS NULL THEN
    RETURN public.fn_master_data_deny(
      'master_supplier_get', 'suppliers', p_id::TEXT, 'MD03',
      'Supplier tidak ditemukan.', NULL, jsonb_build_object('id', p_id)
    );
  END IF;
  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

CREATE OR REPLACE FUNCTION public.master_customer_upsert(
  p_name TEXT,
  p_phone TEXT,
  p_address TEXT,
  p_category TEXT,
  p_is_active BOOLEAN,
  p_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_phone TEXT;
  v_normalized TEXT;
  v_category TEXT := COALESCE(p_category, 'UMUM');
  v_old public.customers%ROWTYPE;
  v_new public.customers%ROWTYPE;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_customer_upsert', 'customers', p_id::TEXT, 'ADMIN',
    jsonb_build_object('name', p_name, 'phone', p_phone, 'category', v_category,
      'is_active', p_is_active)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_name IS NULL OR length(btrim(p_name)) = 0
     OR p_phone IS NULL OR length(btrim(p_phone)) = 0
     OR p_is_active IS NULL
     OR v_category NOT IN ('UMUM', 'LANGGANAN', 'GROSIR') THEN
    RETURN public.fn_master_data_deny(
      'master_customer_upsert', 'customers', p_id::TEXT, 'MD02',
      'Nama, telepon, kategori, dan status aktif pelanggan wajib valid.',
      NULL, jsonb_build_object('name', p_name, 'category', v_category, 'is_active', p_is_active)
    );
  END IF;

  v_phone := btrim(p_phone);
  v_normalized := regexp_replace(v_phone, '[[:space:]().-]', '', 'g');
  IF left(v_normalized, 3) = '+62' THEN
    v_normalized := '0' || substring(v_normalized FROM 4);
  ELSIF left(v_normalized, 2) = '62' THEN
    v_normalized := '0' || substring(v_normalized FROM 3);
  END IF;
  IF v_normalized !~ '^[0-9]{9,15}$' THEN
    RETURN public.fn_master_data_deny(
      'master_customer_upsert', 'customers', p_id::TEXT, 'MD02',
      'Nomor telepon harus 9-15 digit setelah normalisasi.',
      NULL, jsonb_build_object('phone', p_phone)
    );
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO public.customers (
      name, phone, phone_normalized, address, category, is_active, created_by, updated_by
    ) VALUES (
      btrim(p_name), v_phone, v_normalized, NULLIF(btrim(p_address), ''),
      v_category, p_is_active, auth.uid(), auth.uid()
    ) RETURNING * INTO v_new;
  ELSE
    SELECT * INTO v_old FROM public.customers WHERE id = p_id FOR UPDATE;
    IF NOT FOUND THEN
      RETURN public.fn_master_data_deny(
        'master_customer_upsert', 'customers', p_id::TEXT, 'MD03',
        'Pelanggan tidak ditemukan.', NULL, jsonb_build_object('id', p_id)
      );
    END IF;
    UPDATE public.customers
    SET name = btrim(p_name), phone = v_phone, phone_normalized = v_normalized,
        address = NULLIF(btrim(p_address), ''), category = v_category,
        is_active = p_is_active, updated_at = now(), updated_by = auth.uid()
    WHERE id = p_id RETURNING * INTO v_new;
  END IF;

  PERFORM public.fn_master_data_audit_write(
    'master_customer_upsert', 'customers', v_new.id::TEXT, 'SUCCESS',
    CASE WHEN p_id IS NULL THEN NULL ELSE to_jsonb(v_old) END, to_jsonb(v_new)
  );
  RETURN public.fn_foundation_result_ok(to_jsonb(v_new));
EXCEPTION WHEN unique_violation THEN
  RETURN public.fn_master_data_deny(
    'master_customer_upsert', 'customers', p_id::TEXT, 'MD01',
    'Nomor telepon pelanggan sudah digunakan.',
    NULL, jsonb_build_object('phone_normalized', v_normalized)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.master_customer_list(
  p_search TEXT DEFAULT NULL,
  p_category TEXT DEFAULT NULL,
  p_include_inactive BOOLEAN DEFAULT false,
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
  v_role TEXT := public.current_user_role();
  v_search TEXT := NULLIF(btrim(p_search), '');
  v_phone_search TEXT;
  v_items JSONB;
  v_total BIGINT;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_customer_list', 'customers', NULL, 'STAFF',
    jsonb_build_object('search', p_search, 'category', p_category,
      'include_inactive', p_include_inactive, 'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;
  IF p_category IS NOT NULL AND p_category NOT IN ('UMUM', 'LANGGANAN', 'GROSIR') THEN
    RETURN public.fn_master_data_deny(
      'master_customer_list', 'customers', NULL, 'MD02',
      'Kategori pelanggan tidak valid.', NULL, jsonb_build_object('category', p_category)
    );
  END IF;
  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_master_data_deny(
      'master_customer_list', 'customers', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;
  v_phone_search := regexp_replace(COALESCE(v_search, ''), '[[:space:]().-]', '', 'g');
  IF left(v_phone_search, 3) = '+62' THEN
    v_phone_search := '0' || substring(v_phone_search FROM 4);
  ELSIF left(v_phone_search, 2) = '62' THEN
    v_phone_search := '0' || substring(v_phone_search FROM 3);
  END IF;

  SELECT count(*) INTO v_total FROM public.customers c
  WHERE (v_role <> 'CASHIER' AND p_include_inactive OR c.is_active)
    AND (p_category IS NULL OR c.category = p_category)
    AND (
      v_search IS NULL OR c.name ILIKE '%' || v_search || '%'
      OR c.phone ILIKE '%' || v_search || '%'
      OR c.phone_normalized ILIKE '%' || v_phone_search || '%'
    );
  SELECT COALESCE(jsonb_agg(to_jsonb(page_row)), '[]'::JSONB) INTO v_items
  FROM (
    SELECT c.* FROM public.customers c
    WHERE (v_role <> 'CASHIER' AND p_include_inactive OR c.is_active)
      AND (p_category IS NULL OR c.category = p_category)
      AND (
        v_search IS NULL OR c.name ILIKE '%' || v_search || '%'
        OR c.phone ILIKE '%' || v_search || '%'
        OR c.phone_normalized ILIKE '%' || v_phone_search || '%'
      )
    ORDER BY c.name, c.id
    LIMIT p_limit OFFSET p_offset
  ) page_row;
  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'items', v_items, 'total', v_total, 'limit', p_limit, 'offset', p_offset
  ));
END;
$$;

CREATE OR REPLACE FUNCTION public.master_customer_get(p_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_customer public.customers%ROWTYPE;
  v_data JSONB;
  v_notes JSONB;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_customer_get', 'customers', p_id::TEXT, 'STAFF',
    jsonb_build_object('id', p_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;
  SELECT * INTO v_customer FROM public.customers WHERE id = p_id;
  IF NOT FOUND OR (public.current_user_role() = 'CASHIER' AND NOT v_customer.is_active) THEN
    RETURN public.fn_master_data_deny(
      'master_customer_get', 'customers', p_id::TEXT, 'MD03',
      'Pelanggan tidak ditemukan.', NULL, jsonb_build_object('id', p_id)
    );
  END IF;

  SELECT COALESCE(jsonb_agg(note_row ORDER BY note_row->>'created_at' DESC), '[]'::JSONB)
  INTO v_notes
  FROM (
    SELECT jsonb_build_object(
      'note', n.note, 'created_at', n.created_at,
      'created_by', COALESCE(p.full_name, n.created_by::TEXT)
    ) AS note_row
    FROM public.customer_notes n
    LEFT JOIN public.profiles p ON p.user_id = n.created_by
    WHERE n.customer_id = p_id
    ORDER BY n.created_at DESC, n.id DESC
    LIMIT 50
  ) notes;
  v_data := to_jsonb(v_customer) || jsonb_build_object('notes', v_notes);
  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

CREATE OR REPLACE FUNCTION public.master_customer_note_add(
  p_customer_id UUID,
  p_note TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_customer public.customers%ROWTYPE;
  v_note public.customer_notes%ROWTYPE;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_customer_note_add', 'customer_notes', NULL, 'STAFF',
    jsonb_build_object('customer_id', p_customer_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;
  IF p_note IS NULL OR length(btrim(p_note)) = 0 OR length(btrim(p_note)) > 1000 THEN
    RETURN public.fn_master_data_deny(
      'master_customer_note_add', 'customer_notes', NULL, 'MD02',
      'Catatan wajib diisi dan maksimal 1000 karakter.',
      NULL, jsonb_build_object('customer_id', p_customer_id, 'length', length(p_note))
    );
  END IF;

  SELECT * INTO v_customer FROM public.customers WHERE id = p_customer_id FOR SHARE;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_customer_note_add', 'customer_notes', NULL, 'MD03',
      'Pelanggan tidak ditemukan.', NULL, jsonb_build_object('customer_id', p_customer_id)
    );
  END IF;
  IF NOT v_customer.is_active THEN
    RETURN public.fn_master_data_deny(
      'master_customer_note_add', 'customer_notes', NULL, 'MD02',
      'Catatan hanya dapat ditambahkan ke pelanggan aktif.',
      to_jsonb(v_customer), jsonb_build_object('customer_id', p_customer_id)
    );
  END IF;

  INSERT INTO public.customer_notes (customer_id, note, created_by)
  VALUES (p_customer_id, btrim(p_note), auth.uid())
  RETURNING * INTO v_note;
  PERFORM public.fn_master_data_audit_write(
    'master_customer_note_add', 'customer_notes', v_note.id::TEXT, 'SUCCESS',
    NULL, to_jsonb(v_note)
  );
  RETURN public.fn_foundation_result_ok(to_jsonb(v_note));
END;
$$;

REVOKE ALL ON FUNCTION public.fn_customer_notes_immutable()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_master_data_authorize(TEXT, TEXT, TEXT, TEXT, JSONB, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.master_supplier_upsert(TEXT, TEXT, TEXT, TEXT, TEXT, BOOLEAN, UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_supplier_upsert(TEXT, TEXT, TEXT, TEXT, TEXT, BOOLEAN, UUID) TO authenticated;
REVOKE ALL ON FUNCTION public.master_supplier_list(TEXT, BOOLEAN, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_supplier_list(TEXT, BOOLEAN, INTEGER, INTEGER) TO authenticated;
REVOKE ALL ON FUNCTION public.master_supplier_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_supplier_get(UUID) TO authenticated;
REVOKE ALL ON FUNCTION public.master_customer_upsert(TEXT, TEXT, TEXT, TEXT, BOOLEAN, UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_customer_upsert(TEXT, TEXT, TEXT, TEXT, BOOLEAN, UUID) TO authenticated;
REVOKE ALL ON FUNCTION public.master_customer_list(TEXT, TEXT, BOOLEAN, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_customer_list(TEXT, TEXT, BOOLEAN, INTEGER, INTEGER) TO authenticated;
REVOKE ALL ON FUNCTION public.master_customer_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_customer_get(UUID) TO authenticated;
REVOKE ALL ON FUNCTION public.master_customer_note_add(UUID, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_customer_note_add(UUID, TEXT) TO authenticated;
