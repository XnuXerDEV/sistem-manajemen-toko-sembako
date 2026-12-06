-- ============================================================================
-- 20261206110900_pricing_and_unit_conversions.sql
-- Tahap 4b: konversi satuan, harga bertingkat, riwayat, dan margin minimum.
-- ============================================================================

CREATE TABLE public.product_unit_conversions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  unit_id UUID NOT NULL REFERENCES public.units(id) ON DELETE RESTRICT,
  factor_to_base NUMERIC(20,8) NOT NULL CHECK (factor_to_base > 0),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  updated_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  CONSTRAINT uq_product_unit_conversions_product_unit UNIQUE (product_id, unit_id)
);

CREATE INDEX idx_product_unit_conversions_unit_id
  ON public.product_unit_conversions(unit_id);

CREATE TABLE public.product_prices (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  price_type TEXT NOT NULL CHECK (price_type IN ('NORMAL', 'WHOLESALE')),
  unit_id UUID NOT NULL REFERENCES public.units(id) ON DELETE RESTRICT,
  min_quantity NUMERIC(18,3),
  price BIGINT NOT NULL CHECK (price > 0),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  updated_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  CONSTRAINT ck_product_prices_quantity_by_type CHECK (
    (price_type = 'NORMAL' AND min_quantity IS NULL)
    OR (price_type = 'WHOLESALE' AND min_quantity IS NOT NULL AND min_quantity > 0)
  )
);

CREATE UNIQUE INDEX uq_product_prices_active_normal
  ON public.product_prices(product_id, unit_id)
  WHERE is_active AND price_type = 'NORMAL';
CREATE UNIQUE INDEX uq_product_prices_active_wholesale
  ON public.product_prices(product_id, unit_id, min_quantity)
  WHERE is_active AND price_type = 'WHOLESALE';
CREATE INDEX idx_product_prices_product_unit
  ON public.product_prices(product_id, unit_id);

CREATE TABLE public.price_histories (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  price_type TEXT NOT NULL CHECK (price_type IN ('NORMAL', 'WHOLESALE')),
  unit_id UUID NOT NULL REFERENCES public.units(id) ON DELETE RESTRICT,
  min_quantity NUMERIC(18,3),
  old_price BIGINT,
  new_price BIGINT NOT NULL CHECK (new_price > 0),
  reason TEXT NOT NULL CHECK (length(btrim(reason)) > 0),
  changed_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  changed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  updated_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  CONSTRAINT ck_price_histories_quantity_by_type CHECK (
    (price_type = 'NORMAL' AND min_quantity IS NULL)
    OR (price_type = 'WHOLESALE' AND min_quantity IS NOT NULL AND min_quantity > 0)
  )
);

CREATE INDEX idx_price_histories_product_changed_at
  ON public.price_histories(product_id, changed_at DESC);

CREATE TABLE public.pricing_settings (
  id UUID PRIMARY KEY DEFAULT '00000000-0000-0000-0000-000000000001',
  min_margin_percent NUMERIC(5,2)
    CHECK (min_margin_percent IS NULL OR min_margin_percent BETWEEN 0 AND 100),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  updated_by UUID REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  CONSTRAINT ck_pricing_settings_singleton
    CHECK (id = '00000000-0000-0000-0000-000000000001'::UUID)
);

INSERT INTO public.pricing_settings (id, min_margin_percent)
VALUES ('00000000-0000-0000-0000-000000000001', NULL);

CREATE OR REPLACE FUNCTION public.fn_price_histories_immutable()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'price_histories bersifat append-only'
    USING ERRCODE = '42501';
END;
$$;

CREATE TRIGGER trg_price_histories_immutable
  BEFORE UPDATE OR DELETE ON public.price_histories
  FOR EACH ROW EXECUTE FUNCTION public.fn_price_histories_immutable();

ALTER TABLE public.product_unit_conversions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.product_unit_conversions FORCE ROW LEVEL SECURITY;
ALTER TABLE public.product_prices ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.product_prices FORCE ROW LEVEL SECURITY;
ALTER TABLE public.price_histories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.price_histories FORCE ROW LEVEL SECURITY;
ALTER TABLE public.pricing_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pricing_settings FORCE ROW LEVEL SECURITY;

CREATE POLICY product_unit_conversions_select_role ON public.product_unit_conversions
  FOR SELECT TO authenticated
  USING (
    public.current_user_role() IN ('OWNER', 'ADMIN')
    OR (
      public.current_user_role() = 'CASHIER'
      AND EXISTS (
        SELECT 1 FROM public.products p
        WHERE p.id = product_id AND p.is_active
      )
    )
  );

CREATE POLICY product_prices_select_role ON public.product_prices
  FOR SELECT TO authenticated
  USING (
    public.current_user_role() IN ('OWNER', 'ADMIN')
    OR (
      public.current_user_role() = 'CASHIER'
      AND is_active
      AND EXISTS (
        SELECT 1 FROM public.products p
        WHERE p.id = product_id AND p.is_active
      )
    )
  );

CREATE POLICY price_histories_select_manager ON public.price_histories
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

-- pricing_settings intentionally has no policy and no direct SELECT privilege.
REVOKE ALL ON TABLE
  public.product_unit_conversions, public.product_prices,
  public.price_histories, public.pricing_settings
FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE
  public.product_unit_conversions, public.product_prices, public.price_histories
TO authenticated;

REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON TABLE
  public.product_unit_conversions, public.product_prices,
  public.price_histories, public.pricing_settings
FROM authenticated;

CREATE OR REPLACE FUNCTION public.master_conversion_set(
  p_product_id UUID,
  p_unit_id UUID,
  p_factor_to_base NUMERIC,
  p_reason TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_product public.products%ROWTYPE;
  v_unit public.units%ROWTYPE;
  v_old public.product_unit_conversions%ROWTYPE;
  v_new public.product_unit_conversions%ROWTYPE;
  v_exists BOOLEAN;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_conversion_set', 'product_unit_conversions', NULL, 'ADMIN',
    jsonb_build_object('product_id', p_product_id, 'unit_id', p_unit_id,
      'factor_to_base', p_factor_to_base), p_reason
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_reason IS NULL OR length(btrim(p_reason)) = 0
     OR p_factor_to_base IS NULL OR p_factor_to_base <= 0
     OR p_factor_to_base > 999999999999.99999999
     OR p_factor_to_base::TEXT = 'NaN'
     OR p_factor_to_base <> round(p_factor_to_base, 8) THEN
    RETURN public.fn_master_data_deny(
      'master_conversion_set', 'product_unit_conversions', NULL, 'MD02',
      'Alasan wajib diisi dan faktor harus positif dengan maksimal 8 desimal.',
      NULL, jsonb_build_object('product_id', p_product_id, 'unit_id', p_unit_id,
        'factor_to_base', p_factor_to_base), p_reason
    );
  END IF;

  SELECT * INTO v_product FROM public.products WHERE id = p_product_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_conversion_set', 'product_unit_conversions', NULL, 'MD03',
      'Produk tidak ditemukan.', NULL,
      jsonb_build_object('product_id', p_product_id), p_reason
    );
  END IF;

  SELECT * INTO v_unit FROM public.units WHERE id = p_unit_id;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_conversion_set', 'product_unit_conversions', NULL, 'MD03',
      'Satuan tidak ditemukan.', NULL, jsonb_build_object('unit_id', p_unit_id), p_reason
    );
  END IF;
  IF NOT v_unit.is_active OR p_unit_id = v_product.base_unit_id THEN
    RETURN public.fn_master_data_deny(
      'master_conversion_set', 'product_unit_conversions', NULL, 'MD02',
      'Konversi memerlukan satuan aktif yang bukan satuan dasar produk.',
      NULL, jsonb_build_object('product_id', p_product_id, 'unit_id', p_unit_id), p_reason
    );
  END IF;

  SELECT * INTO v_old
  FROM public.product_unit_conversions
  WHERE product_id = p_product_id AND unit_id = p_unit_id
  FOR UPDATE;
  v_exists := FOUND;

  IF v_exists AND v_old.factor_to_base <> p_factor_to_base
     AND EXISTS (
       SELECT 1 FROM public.product_prices
       WHERE product_id = p_product_id AND unit_id = p_unit_id AND is_active
     ) THEN
    RETURN public.fn_master_data_deny(
      'master_conversion_set', 'product_unit_conversions', v_old.id::TEXT, 'MD02',
      'Faktor konversi tidak dapat diubah selama ada harga aktif pada satuan ini.',
      to_jsonb(v_old), jsonb_build_object('factor_to_base', p_factor_to_base), p_reason
    );
  END IF;

  IF v_exists THEN
    UPDATE public.product_unit_conversions
    SET factor_to_base = p_factor_to_base, updated_at = now(), updated_by = auth.uid()
    WHERE id = v_old.id
    RETURNING * INTO v_new;
  ELSE
    INSERT INTO public.product_unit_conversions (
      product_id, unit_id, factor_to_base, created_by, updated_by
    ) VALUES (
      p_product_id, p_unit_id, p_factor_to_base, auth.uid(), auth.uid()
    ) RETURNING * INTO v_new;
  END IF;

  PERFORM public.fn_master_data_audit_write(
    'master_conversion_set', 'product_unit_conversions', v_new.id::TEXT, 'SUCCESS',
    CASE WHEN v_exists THEN to_jsonb(v_old) ELSE NULL END,
    to_jsonb(v_new), btrim(p_reason)
  );
  RETURN public.fn_foundation_result_ok(to_jsonb(v_new));
EXCEPTION
  WHEN unique_violation THEN
    RETURN public.fn_master_data_deny(
      'master_conversion_set', 'product_unit_conversions', NULL, 'MD01',
      'Konversi produk dan satuan sudah ada.', NULL,
      jsonb_build_object('product_id', p_product_id, 'unit_id', p_unit_id), p_reason
    );
  WHEN check_violation THEN
    RETURN public.fn_master_data_deny(
      'master_conversion_set', 'product_unit_conversions', NULL, 'MD02',
      'Faktor konversi tidak valid.', NULL,
      jsonb_build_object('factor_to_base', p_factor_to_base), p_reason
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.master_conversion_remove(
  p_product_id UUID,
  p_unit_id UUID,
  p_reason TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_product public.products%ROWTYPE;
  v_old public.product_unit_conversions%ROWTYPE;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_conversion_remove', 'product_unit_conversions', NULL, 'ADMIN',
    jsonb_build_object('product_id', p_product_id, 'unit_id', p_unit_id), p_reason
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_reason IS NULL OR length(btrim(p_reason)) = 0 THEN
    RETURN public.fn_master_data_deny(
      'master_conversion_remove', 'product_unit_conversions', NULL, 'MD02',
      'Alasan penghapusan konversi wajib diisi.', NULL,
      jsonb_build_object('product_id', p_product_id, 'unit_id', p_unit_id), p_reason
    );
  END IF;

  SELECT * INTO v_product FROM public.products WHERE id = p_product_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_conversion_remove', 'product_unit_conversions', NULL, 'MD03',
      'Produk tidak ditemukan.', NULL,
      jsonb_build_object('product_id', p_product_id), p_reason
    );
  END IF;

  SELECT * INTO v_old
  FROM public.product_unit_conversions
  WHERE product_id = p_product_id AND unit_id = p_unit_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_conversion_remove', 'product_unit_conversions', NULL, 'MD03',
      'Konversi tidak ditemukan.', NULL,
      jsonb_build_object('product_id', p_product_id, 'unit_id', p_unit_id), p_reason
    );
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.product_prices
    WHERE product_id = p_product_id AND unit_id = p_unit_id
  ) OR v_product.purchase_unit_id = p_unit_id
    OR v_product.sale_unit_id = p_unit_id THEN
    RETURN public.fn_master_data_deny(
      'master_conversion_remove', 'product_unit_conversions', v_old.id::TEXT, 'MD02',
      'Konversi tidak dapat dihapus selama memiliki harga atau digunakan sebagai satuan beli/jual.',
      to_jsonb(v_old), jsonb_build_object('product_id', p_product_id, 'unit_id', p_unit_id), p_reason
    );
  END IF;

  DELETE FROM public.product_unit_conversions WHERE id = v_old.id;

  PERFORM public.fn_master_data_audit_write(
    'master_conversion_remove', 'product_unit_conversions', v_old.id::TEXT, 'SUCCESS',
    to_jsonb(v_old), NULL, btrim(p_reason)
  );
  RETURN public.fn_foundation_result_ok(
    jsonb_build_object('id', v_old.id, 'removed', true)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.master_price_set(
  p_product_id UUID,
  p_price_type TEXT,
  p_unit_id UUID,
  p_min_quantity NUMERIC,
  p_price BIGINT,
  p_reason TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_product public.products%ROWTYPE;
  v_unit public.units%ROWTYPE;
  v_old public.product_prices%ROWTYPE;
  v_new public.product_prices%ROWTYPE;
  v_old_price BIGINT;
  v_normal_price BIGINT;
  v_factor NUMERIC;
  v_reference_cost BIGINT;
  v_floor NUMERIC;
  v_margin NUMERIC;
  v_min_margin NUMERIC;
  v_warnings JSONB := '[]'::JSONB;
  v_exists BOOLEAN;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_price_set', 'product_prices', NULL, 'ADMIN',
    jsonb_build_object('product_id', p_product_id, 'price_type', p_price_type,
      'unit_id', p_unit_id, 'min_quantity', p_min_quantity, 'price', p_price), p_reason
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_reason IS NULL OR length(btrim(p_reason)) = 0
     OR p_price IS NULL OR p_price <= 0 THEN
    RETURN public.fn_master_data_deny(
      'master_price_set', 'product_prices', NULL, 'MD02',
      'Alasan wajib diisi dan harga harus berupa Rupiah integer positif.',
      NULL, jsonb_build_object('price_type', p_price_type, 'price', p_price), p_reason
    );
  END IF;

  IF p_price_type = 'NORMAL' THEN
    IF p_min_quantity IS NOT NULL THEN
      RETURN public.fn_master_data_deny(
        'master_price_set', 'product_prices', NULL, 'MD02',
        'Harga NORMAL harus memiliki min_quantity NULL.',
        NULL, jsonb_build_object('min_quantity', p_min_quantity), p_reason
      );
    END IF;
  ELSIF p_price_type = 'WHOLESALE' THEN
    IF p_min_quantity IS NULL OR p_min_quantity <= 0
       OR p_min_quantity > 999999999999999.999
       OR p_min_quantity::TEXT = 'NaN'
       OR p_min_quantity <> round(p_min_quantity, 3) THEN
      RETURN public.fn_master_data_deny(
        'master_price_set', 'product_prices', NULL, 'MD02',
        'Harga WHOLESALE memerlukan min_quantity positif dengan maksimal 3 desimal.',
        NULL, jsonb_build_object('min_quantity', p_min_quantity), p_reason
      );
    END IF;
  ELSE
    RETURN public.fn_master_data_deny(
      'master_price_set', 'product_prices', NULL, 'MD02',
      'price_type harus NORMAL atau WHOLESALE.',
      NULL, jsonb_build_object('price_type', p_price_type), p_reason
    );
  END IF;

  SELECT * INTO v_product FROM public.products WHERE id = p_product_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_price_set', 'product_prices', NULL, 'MD03',
      'Produk tidak ditemukan.', NULL, jsonb_build_object('product_id', p_product_id), p_reason
    );
  END IF;

  SELECT * INTO v_unit FROM public.units WHERE id = p_unit_id;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_price_set', 'product_prices', NULL, 'MD03',
      'Satuan harga tidak ditemukan.', NULL, jsonb_build_object('unit_id', p_unit_id), p_reason
    );
  END IF;
  IF NOT v_unit.is_active THEN
    RETURN public.fn_master_data_deny(
      'master_price_set', 'product_prices', NULL, 'MD02',
      'Satuan harga tidak aktif.', NULL, jsonb_build_object('unit_id', p_unit_id), p_reason
    );
  END IF;

  IF p_unit_id = v_product.base_unit_id THEN
    v_factor := 1;
  ELSE
    SELECT factor_to_base INTO v_factor
    FROM public.product_unit_conversions
    WHERE product_id = p_product_id AND unit_id = p_unit_id
    FOR SHARE;
    IF NOT FOUND THEN
      RETURN public.fn_master_data_deny(
        'master_price_set', 'product_prices', NULL, 'MD03',
        'Satuan harga belum memiliki konversi untuk produk ini.',
        NULL, jsonb_build_object('product_id', p_product_id, 'unit_id', p_unit_id), p_reason
      );
    END IF;
  END IF;

  IF p_price_type = 'WHOLESALE' AND NOT v_unit.allow_fraction
     AND p_min_quantity <> trunc(p_min_quantity) THEN
    RETURN public.fn_master_data_deny(
      'master_price_set', 'product_prices', NULL, 'MD02',
      'min_quantity pecahan tidak diizinkan untuk satuan ini.',
      NULL, jsonb_build_object('unit_id', p_unit_id, 'min_quantity', p_min_quantity), p_reason
    );
  END IF;

  SELECT * INTO v_old
  FROM public.product_prices
  WHERE product_id = p_product_id
    AND price_type = p_price_type
    AND unit_id = p_unit_id
    AND min_quantity IS NOT DISTINCT FROM p_min_quantity
  ORDER BY is_active DESC, updated_at DESC
  LIMIT 1
  FOR UPDATE;
  v_exists := FOUND;

  SELECT reference_cost INTO v_reference_cost
  FROM public.product_costs
  WHERE product_id = p_product_id;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_price_set', 'product_prices', NULL, 'MD02',
      'HPP referensi belum ditetapkan; harga tidak dapat divalidasi.',
      CASE WHEN v_exists THEN to_jsonb(v_old) ELSE NULL END,
      jsonb_build_object('product_id', p_product_id, 'price', p_price), p_reason
    );
  END IF;

  v_floor := v_reference_cost::NUMERIC * v_factor;
  IF p_price::NUMERIC < v_floor THEN
    RETURN public.fn_master_data_deny(
      'master_price_set', 'product_prices', NULL, 'MD02',
      'Harga tidak boleh di bawah HPP referensi dikalikan faktor satuan.',
      CASE WHEN v_exists THEN to_jsonb(v_old) ELSE NULL END,
      jsonb_build_object('floor_price', v_floor, 'price', p_price), p_reason
    );
  END IF;

  IF p_price_type = 'NORMAL' THEN
    IF EXISTS (
      SELECT 1 FROM public.product_prices
      WHERE product_id = p_product_id AND unit_id = p_unit_id
        AND price_type = 'WHOLESALE' AND is_active
        AND p_price <= price
    ) THEN
      RETURN public.fn_master_data_deny(
        'master_price_set', 'product_prices', NULL, 'MD02',
        'Harga NORMAL harus lebih tinggi dari seluruh harga WHOLESALE aktif.',
        CASE WHEN v_exists THEN to_jsonb(v_old) ELSE NULL END,
        jsonb_build_object('price', p_price), p_reason
      );
    END IF;
  ELSE
    SELECT price INTO v_normal_price
    FROM public.product_prices
    WHERE product_id = p_product_id AND unit_id = p_unit_id
      AND price_type = 'NORMAL' AND is_active
    LIMIT 1;
    IF NOT FOUND THEN
      RETURN public.fn_master_data_deny(
        'master_price_set', 'product_prices', NULL, 'MD02',
        'Harga NORMAL aktif harus dibuat sebelum harga WHOLESALE.',
        CASE WHEN v_exists THEN to_jsonb(v_old) ELSE NULL END,
        jsonb_build_object('unit_id', p_unit_id), p_reason
      );
    END IF;
    IF p_price >= v_normal_price THEN
      RETURN public.fn_master_data_deny(
        'master_price_set', 'product_prices', NULL, 'MD02',
        'Harga WHOLESALE harus lebih rendah dari harga NORMAL aktif.',
        CASE WHEN v_exists THEN to_jsonb(v_old) ELSE NULL END,
        jsonb_build_object('normal_price', v_normal_price, 'price', p_price), p_reason
      );
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.product_prices tier
      WHERE tier.product_id = p_product_id AND tier.unit_id = p_unit_id
        AND tier.price_type = 'WHOLESALE' AND tier.is_active
        AND tier.id IS DISTINCT FROM CASE WHEN v_exists THEN v_old.id ELSE NULL END
        AND (
          (p_min_quantity > tier.min_quantity AND p_price > tier.price)
          OR (p_min_quantity < tier.min_quantity AND p_price < tier.price)
        )
    ) THEN
      RETURN public.fn_master_data_deny(
        'master_price_set', 'product_prices', NULL, 'MD02',
        'Harga pada tingkat quantity lebih besar tidak boleh lebih tinggi.',
        CASE WHEN v_exists THEN to_jsonb(v_old) ELSE NULL END,
        jsonb_build_object('min_quantity', p_min_quantity, 'price', p_price), p_reason
      );
    END IF;
  END IF;

  SELECT min_margin_percent INTO v_min_margin
  FROM public.pricing_settings
  WHERE id = '00000000-0000-0000-0000-000000000001';
  IF v_min_margin IS NOT NULL THEN
    v_margin := ((p_price::NUMERIC - v_floor) / p_price::NUMERIC) * 100;
    IF v_margin < v_min_margin THEN
      v_warnings := jsonb_build_array(jsonb_build_object(
        'code', 'MARGIN_LOW',
        'message', 'Margin harga berada di bawah batas minimum yang ditetapkan.',
        'margin_percent', v_margin,
        'min_margin_percent', v_min_margin
      ));
    END IF;
  END IF;

  IF v_exists THEN
    v_old_price := CASE WHEN v_old.is_active THEN v_old.price ELSE NULL END;
    UPDATE public.product_prices
    SET price = p_price, is_active = true, updated_at = now(), updated_by = auth.uid()
    WHERE id = v_old.id
    RETURNING * INTO v_new;
  ELSE
    v_old_price := NULL;
    INSERT INTO public.product_prices (
      product_id, price_type, unit_id, min_quantity, price,
      is_active, created_by, updated_by
    ) VALUES (
      p_product_id, p_price_type, p_unit_id, p_min_quantity, p_price,
      true, auth.uid(), auth.uid()
    ) RETURNING * INTO v_new;
  END IF;

  INSERT INTO public.price_histories (
    product_id, price_type, unit_id, min_quantity, old_price, new_price,
    reason, changed_by, created_by, updated_by
  ) VALUES (
    p_product_id, p_price_type, p_unit_id, p_min_quantity, v_old_price, p_price,
    btrim(p_reason), auth.uid(), auth.uid(), auth.uid()
  );

  PERFORM public.fn_master_data_audit_write(
    'master_price_set', 'product_prices', v_new.id::TEXT, 'SUCCESS',
    CASE WHEN v_exists THEN to_jsonb(v_old) ELSE NULL END,
    to_jsonb(v_new), btrim(p_reason)
  );
  RETURN public.fn_foundation_result_ok(to_jsonb(v_new) || jsonb_build_object('warnings', v_warnings));
EXCEPTION
  WHEN unique_violation THEN
    RETURN public.fn_master_data_deny(
      'master_price_set', 'product_prices', NULL, 'MD01',
      'Harga aktif dengan kombinasi produk, jenis, satuan, dan quantity tersebut sudah ada.',
      NULL, jsonb_build_object('product_id', p_product_id, 'price_type', p_price_type,
        'unit_id', p_unit_id, 'min_quantity', p_min_quantity), p_reason
    );
  WHEN check_violation THEN
    RETURN public.fn_master_data_deny(
      'master_price_set', 'product_prices', NULL, 'MD02',
      'Data harga tidak valid.', NULL,
      jsonb_build_object('price_type', p_price_type, 'min_quantity', p_min_quantity,
        'price', p_price), p_reason
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.master_price_deactivate(
  p_price_id UUID,
  p_reason TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_product_id UUID;
  v_old public.product_prices%ROWTYPE;
  v_new public.product_prices%ROWTYPE;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_price_deactivate', 'product_prices', p_price_id::TEXT, 'ADMIN',
    jsonb_build_object('price_id', p_price_id), p_reason
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_reason IS NULL OR length(btrim(p_reason)) = 0 THEN
    RETURN public.fn_master_data_deny(
      'master_price_deactivate', 'product_prices', p_price_id::TEXT, 'MD02',
      'Alasan penonaktifan harga wajib diisi.', NULL,
      jsonb_build_object('price_id', p_price_id), p_reason
    );
  END IF;

  SELECT product_id INTO v_product_id
  FROM public.product_prices
  WHERE id = p_price_id;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_price_deactivate', 'product_prices', p_price_id::TEXT, 'MD03',
      'Harga tidak ditemukan.', NULL, jsonb_build_object('price_id', p_price_id), p_reason
    );
  END IF;

  PERFORM 1 FROM public.products WHERE id = v_product_id FOR UPDATE;
  SELECT * INTO v_old FROM public.product_prices WHERE id = p_price_id FOR UPDATE;
  IF NOT FOUND OR NOT v_old.is_active THEN
    RETURN public.fn_master_data_deny(
      'master_price_deactivate', 'product_prices', p_price_id::TEXT, 'MD03',
      'Harga aktif tidak ditemukan.', NULL, jsonb_build_object('price_id', p_price_id), p_reason
    );
  END IF;

  IF v_old.price_type = 'NORMAL' AND EXISTS (
    SELECT 1 FROM public.product_prices
    WHERE product_id = v_old.product_id AND unit_id = v_old.unit_id
      AND price_type = 'WHOLESALE' AND is_active
  ) THEN
    RETURN public.fn_master_data_deny(
      'master_price_deactivate', 'product_prices', p_price_id::TEXT, 'MD02',
      'Harga NORMAL tidak dapat dinonaktifkan selama masih ada harga WHOLESALE aktif.',
      to_jsonb(v_old), jsonb_build_object('is_active', false), p_reason
    );
  END IF;

  UPDATE public.product_prices
  SET is_active = false, updated_at = now(), updated_by = auth.uid()
  WHERE id = p_price_id
  RETURNING * INTO v_new;

  INSERT INTO public.price_histories (
    product_id, price_type, unit_id, min_quantity, old_price, new_price,
    reason, changed_by, created_by, updated_by
  ) VALUES (
    v_old.product_id, v_old.price_type, v_old.unit_id, v_old.min_quantity,
    v_old.price, v_old.price, btrim(p_reason), auth.uid(), auth.uid(), auth.uid()
  );

  PERFORM public.fn_master_data_audit_write(
    'master_price_deactivate', 'product_prices', p_price_id::TEXT, 'SUCCESS',
    to_jsonb(v_old), to_jsonb(v_new), btrim(p_reason)
  );
  RETURN public.fn_foundation_result_ok(to_jsonb(v_new));
END;
$$;

CREATE OR REPLACE FUNCTION public.master_pricing_settings_get()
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
    'master_pricing_settings_get', 'pricing_settings', NULL, 'MANAGER'
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  SELECT jsonb_build_object(
    'min_margin_percent', min_margin_percent,
    'updated_at', updated_at,
    'updated_by', updated_by
  ) INTO v_data
  FROM public.pricing_settings
  WHERE id = '00000000-0000-0000-0000-000000000001';

  IF v_data IS NULL THEN
    RETURN public.fn_master_data_deny(
      'master_pricing_settings_get', 'pricing_settings', NULL, 'MD03',
      'Pengaturan harga belum tersedia.', NULL
    );
  END IF;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

CREATE OR REPLACE FUNCTION public.master_pricing_margin_set(
  p_min_margin_percent NUMERIC,
  p_reason TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_old public.pricing_settings%ROWTYPE;
  v_new public.pricing_settings%ROWTYPE;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_pricing_margin_set', 'pricing_settings', NULL, 'ADMIN',
    jsonb_build_object('min_margin_percent', p_min_margin_percent), p_reason
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_reason IS NULL OR length(btrim(p_reason)) = 0
     OR (p_min_margin_percent IS NOT NULL
       AND (p_min_margin_percent < 0 OR p_min_margin_percent > 100
         OR p_min_margin_percent::TEXT = 'NaN'
         OR p_min_margin_percent <> round(p_min_margin_percent, 2))) THEN
    RETURN public.fn_master_data_deny(
      'master_pricing_margin_set', 'pricing_settings', NULL, 'MD02',
      'Alasan wajib diisi; persentase harus NULL atau 0-100 dengan maksimal 2 desimal.',
      NULL, jsonb_build_object('min_margin_percent', p_min_margin_percent), p_reason
    );
  END IF;

  SELECT * INTO v_old
  FROM public.pricing_settings
  WHERE id = '00000000-0000-0000-0000-000000000001'
  FOR UPDATE;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_pricing_margin_set', 'pricing_settings', NULL, 'MD03',
      'Pengaturan harga belum tersedia.', NULL,
      jsonb_build_object('min_margin_percent', p_min_margin_percent), p_reason
    );
  END IF;

  UPDATE public.pricing_settings
  SET min_margin_percent = p_min_margin_percent,
      updated_at = now(), updated_by = auth.uid()
  WHERE id = v_old.id
  RETURNING * INTO v_new;

  PERFORM public.fn_master_data_audit_write(
    'master_pricing_margin_set', 'pricing_settings', v_new.id::TEXT, 'SUCCESS',
    to_jsonb(v_old), to_jsonb(v_new), btrim(p_reason)
  );
  RETURN public.fn_foundation_result_ok(to_jsonb(v_new));
END;
$$;

REVOKE ALL ON FUNCTION public.fn_price_histories_immutable()
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.master_conversion_set(UUID, UUID, NUMERIC, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_conversion_set(UUID, UUID, NUMERIC, TEXT)
  TO authenticated;
REVOKE ALL ON FUNCTION public.master_conversion_remove(UUID, UUID, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_conversion_remove(UUID, UUID, TEXT)
  TO authenticated;
REVOKE ALL ON FUNCTION public.master_price_set(UUID, TEXT, UUID, NUMERIC, BIGINT, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_price_set(UUID, TEXT, UUID, NUMERIC, BIGINT, TEXT)
  TO authenticated;
REVOKE ALL ON FUNCTION public.master_price_deactivate(UUID, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_price_deactivate(UUID, TEXT)
  TO authenticated;
REVOKE ALL ON FUNCTION public.master_pricing_settings_get()
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_pricing_settings_get()
  TO authenticated;
REVOKE ALL ON FUNCTION public.master_pricing_margin_set(NUMERIC, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_pricing_margin_set(NUMERIC, TEXT)
  TO authenticated;
