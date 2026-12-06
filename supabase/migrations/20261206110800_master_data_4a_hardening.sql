-- ============================================================================
-- 20261206110800_master_data_4a_hardening.sql
-- Tahap 4b-A: hardening master data Tahap 4a sebelum harga/konversi.
-- ============================================================================

DO $precision_preflight$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.products
    WHERE min_stock::TEXT = 'NaN'
       OR min_stock <> round(min_stock, 3)
  ) THEN
    RAISE EXCEPTION 'products.min_stock memiliki nilai dengan lebih dari 3 desimal';
  END IF;
END;
$precision_preflight$;

ALTER TABLE public.products
  ALTER COLUMN min_stock TYPE NUMERIC(18,3)
  USING min_stock::NUMERIC(18,3);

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
     OR p_min_stock IS NULL OR p_min_stock < 0
     OR p_min_stock::TEXT = 'NaN'
     OR p_min_stock > 999999999999999.999
     OR p_min_stock <> round(p_min_stock, 3) THEN
    RETURN jsonb_build_object('code', 'MD02', 'message', 'Nama produk dan min_stock dengan maksimal 3 desimal wajib valid.');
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
  FROM public.units
  WHERE id = p_base_unit_id;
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
    SELECT 1 FROM public.units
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

CREATE OR REPLACE FUNCTION public.fn_master_product_base_unit_locked(p_product_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_has_dependency BOOLEAN;
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.product_costs WHERE product_id = p_product_id
  ) THEN
    RETURN true;
  END IF;

  IF to_regclass('public.product_prices') IS NOT NULL THEN
    EXECUTE 'SELECT EXISTS (SELECT 1 FROM public.product_prices WHERE product_id = $1)'
      INTO v_has_dependency USING p_product_id;
    IF v_has_dependency THEN RETURN true; END IF;
  END IF;

  IF to_regclass('public.product_unit_conversions') IS NOT NULL THEN
    EXECUTE 'SELECT EXISTS (SELECT 1 FROM public.product_unit_conversions WHERE product_id = $1)'
      INTO v_has_dependency USING p_product_id;
    IF v_has_dependency THEN RETURN true; END IF;
  END IF;

  RETURN false;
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

  IF p_base_unit_id IS DISTINCT FROM v_old.base_unit_id
     AND public.fn_master_product_base_unit_locked(p_id) THEN
    RETURN public.fn_master_data_deny(
      'master_product_update', 'products', p_id::TEXT, 'MD02',
      'Satuan dasar tidak dapat diubah setelah produk memiliki biaya, harga, atau konversi.',
      to_jsonb(v_old),
      jsonb_build_object('base_unit_id', p_base_unit_id)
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

  IF p_is_active AND (
    NOT EXISTS (SELECT 1 FROM public.categories WHERE id = v_old.category_id AND is_active)
    OR NOT EXISTS (SELECT 1 FROM public.units WHERE id = v_old.base_unit_id AND is_active)
    OR NOT EXISTS (SELECT 1 FROM public.units WHERE id = v_old.purchase_unit_id AND is_active)
    OR NOT EXISTS (SELECT 1 FROM public.units WHERE id = v_old.sale_unit_id AND is_active)
  ) THEN
    RETURN public.fn_master_data_deny(
      'master_product_set_active', 'products', p_id::TEXT, 'MD02',
      'Kategori dan semua satuan produk harus aktif sebelum produk diaktifkan.',
      to_jsonb(v_old), jsonb_build_object('is_active', p_is_active)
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

CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA extensions;

CREATE INDEX idx_products_name_trgm
  ON public.products USING GIN (lower(name) extensions.gin_trgm_ops);
CREATE INDEX idx_product_aliases_alias_trgm
  ON public.product_aliases USING GIN (alias_normalized extensions.gin_trgm_ops);
CREATE INDEX idx_products_sku_lower
  ON public.products (lower(sku));

REVOKE ALL ON FUNCTION public.fn_master_data_validate_product(TEXT, UUID, UUID, UUID, UUID, NUMERIC)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_master_product_base_unit_locked(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.master_product_update(UUID, TEXT, UUID, UUID, UUID, UUID, NUMERIC, TEXT, BOOLEAN)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_product_update(UUID, TEXT, UUID, UUID, UUID, UUID, NUMERIC, TEXT, BOOLEAN)
  TO authenticated;
REVOKE ALL ON FUNCTION public.master_product_set_active(UUID, BOOLEAN)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_product_set_active(UUID, BOOLEAN)
  TO authenticated;
