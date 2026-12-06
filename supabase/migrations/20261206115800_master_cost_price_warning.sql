-- ============================================================================
-- 20261206115800_master_cost_price_warning.sql
-- Peringatkan ADMIN bila HPP baru membuat harga aktif berada di bawah lantai.
-- ============================================================================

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
  v_warnings JSONB := '[]'::JSONB;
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

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'code', 'PRICE_BELOW_COST',
        'price_id', priced.id,
        'price_type', priced.price_type,
        'unit_id', priced.unit_id,
        'min_quantity', priced.min_quantity,
        'price', priced.price,
        'floor_price', priced.floor_price
      ) ORDER BY priced.id
    ),
    '[]'::JSONB
  )
  INTO v_warnings
  FROM (
    SELECT pp.id, pp.price_type, pp.unit_id, pp.min_quantity, pp.price,
      p_reference_cost::NUMERIC
        * CASE
            WHEN pp.unit_id = p.base_unit_id THEN 1::NUMERIC
            ELSE puc.factor_to_base
          END AS floor_price
    FROM public.product_prices pp
    JOIN public.products p ON p.id = pp.product_id
    LEFT JOIN public.product_unit_conversions puc
      ON puc.product_id = pp.product_id AND puc.unit_id = pp.unit_id
    WHERE pp.product_id = p_product_id AND pp.is_active
  ) AS priced
  WHERE priced.price::NUMERIC < priced.floor_price;

  PERFORM public.fn_master_data_audit_write(
    'master_cost_set', 'product_costs', p_product_id::TEXT, 'SUCCESS',
    CASE WHEN v_old.product_id IS NULL THEN NULL ELSE to_jsonb(v_old) END,
    to_jsonb(v_new), btrim(p_reason),
    jsonb_build_object('price_below_cost_count', jsonb_array_length(v_warnings))
  );
  RETURN public.fn_foundation_result_ok(
    to_jsonb(v_new) || jsonb_build_object('warnings', v_warnings)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.master_cost_set(UUID, BIGINT, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_cost_set(UUID, BIGINT, TEXT)
  TO authenticated;
