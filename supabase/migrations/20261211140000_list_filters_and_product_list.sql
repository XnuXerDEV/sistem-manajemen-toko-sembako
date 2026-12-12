-- ============================================================================
-- Tahap 4e: filter status daftar supplier/pelanggan dan daftar produk dengan HPP.
--
-- Perubahan:
--   1. master_supplier_list: p_include_inactive -> p_status (ACTIVE/INACTIVE/ALL).
--   2. master_customer_list: idem; KASIR selalu hanya melihat pelanggan aktif.
--   3. master_product_list: RPC baru OWNER/ADMIN untuk daftar produk + HPP.
--
-- Tidak ada perubahan tabel, kebijakan RLS, atau GRANT tabel.
-- ============================================================================

-- Tanda tangan lama harus hilang agar PostgREST tidak bingung memilih overload.
DROP FUNCTION IF EXISTS public.master_supplier_list(TEXT, BOOLEAN, INTEGER, INTEGER);
DROP FUNCTION IF EXISTS public.master_customer_list(TEXT, TEXT, BOOLEAN, INTEGER, INTEGER);

CREATE OR REPLACE FUNCTION public.master_supplier_list(
  p_search TEXT DEFAULT NULL,
  p_status TEXT DEFAULT 'ACTIVE',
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
  v_status TEXT := btrim(COALESCE(p_status, ''));
  v_search TEXT := NULLIF(btrim(p_search), '');
  v_items JSONB;
  v_total BIGINT;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_supplier_list', 'suppliers', NULL, 'MANAGER',
    jsonb_build_object('search', p_search, 'status', p_status,
      'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;
  IF v_status NOT IN ('ACTIVE', 'INACTIVE', 'ALL') THEN
    RETURN public.fn_master_data_deny(
      'master_supplier_list', 'suppliers', NULL, 'MD02',
      'Status harus ACTIVE, INACTIVE, atau ALL.',
      NULL, jsonb_build_object('status', p_status)
    );
  END IF;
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
  WHERE (v_status = 'ALL' OR s.is_active = (v_status = 'ACTIVE'))
    AND (
      v_search IS NULL
      OR s.name ILIKE '%' || v_search || '%' ESCAPE E'\\'
      OR COALESCE(s.contact_person, '') ILIKE '%' || v_search || '%' ESCAPE E'\\'
      OR COALESCE(s.phone, '') ILIKE '%' || v_search || '%' ESCAPE E'\\'
    );

  SELECT COALESCE(jsonb_agg(to_jsonb(page_row)), '[]'::JSONB) INTO v_items
  FROM (
    SELECT s.* FROM public.suppliers s
    WHERE (v_status = 'ALL' OR s.is_active = (v_status = 'ACTIVE'))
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

CREATE OR REPLACE FUNCTION public.master_customer_list(
  p_search TEXT DEFAULT NULL,
  p_category TEXT DEFAULT NULL,
  p_status TEXT DEFAULT 'ACTIVE',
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
  v_status TEXT := btrim(COALESCE(p_status, ''));
  v_search TEXT := NULLIF(btrim(p_search), '');
  v_phone_search TEXT;
  v_items JSONB;
  v_total BIGINT;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_customer_list', 'customers', NULL, 'STAFF',
    jsonb_build_object('search', p_search, 'category', p_category,
      'status', p_status, 'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;
  IF p_category IS NOT NULL AND p_category NOT IN ('UMUM', 'LANGGANAN', 'GROSIR') THEN
    RETURN public.fn_master_data_deny(
      'master_customer_list', 'customers', NULL, 'MD02',
      'Kategori pelanggan tidak valid.', NULL, jsonb_build_object('category', p_category)
    );
  END IF;
  IF v_status NOT IN ('ACTIVE', 'INACTIVE', 'ALL') THEN
    RETURN public.fn_master_data_deny(
      'master_customer_list', 'customers', NULL, 'MD02',
      'Status harus ACTIVE, INACTIVE, atau ALL.',
      NULL, jsonb_build_object('status', p_status)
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

  -- KASIR tidak pernah boleh melihat pelanggan nonaktif, apa pun p_status-nya.
  IF v_role = 'CASHIER' THEN
    v_status := 'ACTIVE';
  END IF;

  v_phone_search := regexp_replace(COALESCE(v_search, ''), '[[:space:]().-]', '', 'g');
  IF left(v_phone_search, 3) = '+62' THEN
    v_phone_search := '0' || substring(v_phone_search FROM 4);
  ELSIF left(v_phone_search, 2) = '62' THEN
    v_phone_search := '0' || substring(v_phone_search FROM 3);
  END IF;

  SELECT count(*) INTO v_total FROM public.customers c
  WHERE (v_status = 'ALL' OR c.is_active = (v_status = 'ACTIVE'))
    AND (p_category IS NULL OR c.category = p_category)
    AND (
      v_search IS NULL OR c.name ILIKE '%' || v_search || '%'
      OR c.phone ILIKE '%' || v_search || '%'
      OR c.phone_normalized ILIKE '%' || v_phone_search || '%'
    );
  SELECT COALESCE(jsonb_agg(to_jsonb(page_row)), '[]'::JSONB) INTO v_items
  FROM (
    SELECT c.* FROM public.customers c
    WHERE (v_status = 'ALL' OR c.is_active = (v_status = 'ACTIVE'))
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

CREATE OR REPLACE FUNCTION public.master_product_list(
  p_search TEXT DEFAULT NULL,
  p_category_id UUID DEFAULT NULL,
  p_status TEXT DEFAULT 'ALL',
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
  v_status TEXT := btrim(COALESCE(p_status, ''));
  v_search TEXT := NULLIF(btrim(p_search), '');
  v_alias_search TEXT;
  v_items JSONB;
  v_total BIGINT;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_product_list', 'products', NULL, 'MANAGER',
    jsonb_build_object('search', p_search, 'category_id', p_category_id,
      'status', p_status, 'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;
  IF v_status NOT IN ('ACTIVE', 'INACTIVE', 'ALL') THEN
    RETURN public.fn_master_data_deny(
      'master_product_list', 'products', NULL, 'MD02',
      'Status harus ACTIVE, INACTIVE, atau ALL.',
      NULL, jsonb_build_object('status', p_status)
    );
  END IF;
  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_master_data_deny(
      'master_product_list', 'products', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;
  IF p_category_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.categories WHERE id = p_category_id) THEN
    RETURN public.fn_master_data_deny(
      'master_product_list', 'products', NULL, 'MD03',
      'Kategori filter tidak ditemukan.',
      NULL, jsonb_build_object('category_id', p_category_id)
    );
  END IF;

  -- Pencarian nama/SKU memakai LIKE; alias memakai alias_normalized (lowercase,
  -- spasi dirapatkan) sehingga masukan perlu dinormalisasi lebih dulu.
  IF v_search IS NOT NULL THEN
    v_alias_search := regexp_replace(lower(v_search), '[[:space:]]+', ' ', 'g');
    v_alias_search := replace(replace(replace(v_alias_search,
      E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_');
    v_search := replace(replace(replace(v_search,
      E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_');
  END IF;

  SELECT count(*) INTO v_total
  FROM public.products p
  WHERE (v_status = 'ALL' OR p.is_active = (v_status = 'ACTIVE'))
    AND (p_category_id IS NULL OR p.category_id = p_category_id)
    AND (
      v_search IS NULL
      OR p.name ILIKE '%' || v_search || '%' ESCAPE E'\\'
      OR p.sku ILIKE '%' || v_search || '%' ESCAPE E'\\'
      OR EXISTS (
        SELECT 1 FROM public.product_aliases pa
        WHERE pa.product_id = p.id
          AND pa.is_active
          AND pa.alias_normalized LIKE '%' || v_alias_search || '%' ESCAPE E'\\'
      )
    );

  WITH filtered AS (
    SELECT p.*
    FROM public.products p
    WHERE (v_status = 'ALL' OR p.is_active = (v_status = 'ACTIVE'))
      AND (p_category_id IS NULL OR p.category_id = p_category_id)
      AND (
        v_search IS NULL
        OR p.name ILIKE '%' || v_search || '%' ESCAPE E'\\'
        OR p.sku ILIKE '%' || v_search || '%' ESCAPE E'\\'
        OR EXISTS (
          SELECT 1 FROM public.product_aliases pa
          WHERE pa.product_id = p.id
            AND pa.is_active
            AND pa.alias_normalized LIKE '%' || v_alias_search || '%' ESCAPE E'\\'
        )
      )
    ORDER BY p.sku, p.id
    LIMIT p_limit OFFSET p_offset
  ),
  page AS (
    SELECT f.*,
      (SELECT pp.price FROM public.product_prices pp
       WHERE pp.product_id = f.id
         AND pp.unit_id = f.sale_unit_id
         AND pp.price_type = 'NORMAL'
         AND pp.is_active
       LIMIT 1) AS normal_price,
      pc.reference_cost
    FROM filtered f
    LEFT JOIN public.product_costs pc ON pc.product_id = f.id
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', page.id,
    'sku', page.sku,
    'name', page.name,
    'category_id', page.category_id,
    'base_unit_id', page.base_unit_id,
    'purchase_unit_id', page.purchase_unit_id,
    'sale_unit_id', page.sale_unit_id,
    'min_stock', page.min_stock,
    'is_active', page.is_active,
    'normal_price', page.normal_price,
    'reference_cost', page.reference_cost,
    'price_below_cost', (
      page.reference_cost IS NOT NULL
      AND EXISTS (
        SELECT 1
        FROM public.product_prices pp
        LEFT JOIN public.product_unit_conversions puc
          ON puc.product_id = pp.product_id AND puc.unit_id = pp.unit_id
        WHERE pp.product_id = page.id
          AND pp.is_active
          AND pp.price::NUMERIC < page.reference_cost::NUMERIC *
            CASE WHEN pp.unit_id = page.base_unit_id THEN 1::NUMERIC
                 ELSE puc.factor_to_base END
      )
    )
  ) ORDER BY page.sku, page.id), '[]'::JSONB)
  INTO v_items
  FROM page;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'items', v_items, 'total', v_total, 'limit', p_limit, 'offset', p_offset
  ));
END;
$$;

REVOKE ALL ON FUNCTION public.master_supplier_list(TEXT, TEXT, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_supplier_list(TEXT, TEXT, INTEGER, INTEGER)
  TO authenticated;

REVOKE ALL ON FUNCTION public.master_customer_list(TEXT, TEXT, TEXT, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_customer_list(TEXT, TEXT, TEXT, INTEGER, INTEGER)
  TO authenticated;

REVOKE ALL ON FUNCTION public.master_product_list(TEXT, UUID, TEXT, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_product_list(TEXT, UUID, TEXT, INTEGER, INTEGER)
  TO authenticated;
