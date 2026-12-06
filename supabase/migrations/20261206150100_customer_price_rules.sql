-- ============================================================================
-- 20261206150100_customer_price_rules.sql
-- Tahap 4c-B: harga tetap per pelanggan dan integrasi guard HPP/konversi.
-- ============================================================================

CREATE TABLE public.customer_price_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id UUID NOT NULL REFERENCES public.customers(id) ON DELETE RESTRICT,
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  unit_id UUID NOT NULL REFERENCES public.units(id) ON DELETE RESTRICT,
  price BIGINT NOT NULL CHECK (price > 0),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  updated_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT
);
CREATE UNIQUE INDEX uq_customer_price_rules_active
  ON public.customer_price_rules(customer_id, product_id, unit_id)
  WHERE is_active;
CREATE INDEX idx_customer_price_rules_product_unit
  ON public.customer_price_rules(product_id, unit_id);
CREATE INDEX idx_customer_price_rules_customer
  ON public.customer_price_rules(customer_id);
CREATE TRIGGER trg_customer_price_rules_set_updated_at
  BEFORE UPDATE ON public.customer_price_rules
  FOR EACH ROW EXECUTE FUNCTION public.fn_set_updated_at();

CREATE TABLE public.customer_price_histories (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id UUID NOT NULL REFERENCES public.customers(id) ON DELETE RESTRICT,
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  unit_id UUID NOT NULL REFERENCES public.units(id) ON DELETE RESTRICT,
  old_price BIGINT,
  new_price BIGINT NOT NULL CHECK (new_price > 0),
  reason TEXT NOT NULL CHECK (length(btrim(reason)) > 0),
  changed_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  changed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  updated_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT
);
CREATE INDEX idx_customer_price_histories_customer_product_changed
  ON public.customer_price_histories(customer_id, product_id, changed_at DESC);

CREATE OR REPLACE FUNCTION public.fn_customer_price_histories_immutable()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'customer_price_histories bersifat append-only'
    USING ERRCODE = '42501';
END;
$$;
CREATE TRIGGER trg_customer_price_histories_immutable
  BEFORE UPDATE OR DELETE ON public.customer_price_histories
  FOR EACH ROW EXECUTE FUNCTION public.fn_customer_price_histories_immutable();

ALTER TABLE public.customer_price_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_price_rules FORCE ROW LEVEL SECURITY;
ALTER TABLE public.customer_price_histories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_price_histories FORCE ROW LEVEL SECURITY;

CREATE POLICY customer_price_rules_select_manager
  ON public.customer_price_rules FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));
CREATE POLICY customer_price_histories_select_manager
  ON public.customer_price_histories FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

REVOKE ALL ON TABLE public.customer_price_rules, public.customer_price_histories
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.customer_price_rules, public.customer_price_histories
  TO authenticated;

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
     AND (
       EXISTS (
         SELECT 1 FROM public.product_prices
         WHERE product_id = p_product_id AND unit_id = p_unit_id AND is_active
       )
       OR EXISTS (
         SELECT 1 FROM public.customer_price_rules
         WHERE product_id = p_product_id AND unit_id = p_unit_id AND is_active
       )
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
    WHERE id = v_old.id RETURNING * INTO v_new;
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
  SELECT * INTO v_old FROM public.product_unit_conversions
  WHERE product_id = p_product_id AND unit_id = p_unit_id FOR UPDATE;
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
  ) OR EXISTS (
    SELECT 1 FROM public.customer_price_rules
    WHERE product_id = p_product_id AND unit_id = p_unit_id
  ) OR EXISTS (
    SELECT 1 FROM public.customer_price_histories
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
  RETURN public.fn_foundation_result_ok(jsonb_build_object('id', v_old.id, 'removed', true));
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

  SELECT COALESCE(jsonb_agg(w.warning ORDER BY w.sort_key), '[]'::JSONB)
  INTO v_warnings
  FROM (
    SELECT jsonb_build_object(
      'code', 'PRICE_BELOW_COST',
      'price_id', priced.id,
      'price_type', priced.price_type,
      'unit_id', priced.unit_id,
      'min_quantity', priced.min_quantity,
      'price', priced.price,
      'floor_price', priced.floor_price
    ) AS warning, priced.id::TEXT AS sort_key
    FROM (
      SELECT pp.id, pp.price_type, pp.unit_id, pp.min_quantity, pp.price,
        p_reference_cost::NUMERIC
          * CASE WHEN pp.unit_id = p.base_unit_id THEN 1::NUMERIC
                 ELSE puc.factor_to_base END AS floor_price
      FROM public.product_prices pp
      JOIN public.products p ON p.id = pp.product_id
      LEFT JOIN public.product_unit_conversions puc
        ON puc.product_id = pp.product_id AND puc.unit_id = pp.unit_id
      WHERE pp.product_id = p_product_id AND pp.is_active
    ) priced
    WHERE priced.price::NUMERIC < priced.floor_price
    UNION ALL
    SELECT jsonb_build_object(
      'code', 'PRICE_BELOW_COST',
      'price_id', priced.id,
      'price_type', NULL,
      'unit_id', priced.unit_id,
      'min_quantity', NULL,
      'price', priced.price,
      'floor_price', priced.floor_price,
      'price_source', 'CUSTOMER',
      'customer_id', priced.customer_id,
      'rule_id', priced.id
    ) AS warning, priced.id::TEXT AS sort_key
    FROM (
      SELECT cpr.id, cpr.customer_id, cpr.unit_id, cpr.price,
        p_reference_cost::NUMERIC
          * CASE WHEN cpr.unit_id = p.base_unit_id THEN 1::NUMERIC
                 ELSE puc.factor_to_base END AS floor_price
      FROM public.customer_price_rules cpr
      JOIN public.products p ON p.id = cpr.product_id
      LEFT JOIN public.product_unit_conversions puc
        ON puc.product_id = cpr.product_id AND puc.unit_id = cpr.unit_id
      WHERE cpr.product_id = p_product_id AND cpr.is_active
    ) priced
    WHERE priced.price::NUMERIC < priced.floor_price
  ) w;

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

CREATE OR REPLACE FUNCTION public.master_customer_price_set(
  p_customer_id UUID,
  p_product_id UUID,
  p_unit_id UUID,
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
  v_customer public.customers%ROWTYPE;
  v_product public.products%ROWTYPE;
  v_unit public.units%ROWTYPE;
  v_old public.customer_price_rules%ROWTYPE;
  v_new public.customer_price_rules%ROWTYPE;
  v_reference_cost BIGINT;
  v_factor NUMERIC;
  v_floor NUMERIC;
  v_margin NUMERIC;
  v_min_margin NUMERIC;
  v_warnings JSONB := '[]'::JSONB;
  v_exists BOOLEAN;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_customer_price_set', 'customer_price_rules', NULL, 'ADMIN',
    jsonb_build_object('customer_id', p_customer_id, 'product_id', p_product_id,
      'unit_id', p_unit_id, 'price', p_price), p_reason
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  SELECT * INTO v_customer FROM public.customers WHERE id = p_customer_id FOR SHARE;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_customer_price_set', 'customer_price_rules', NULL, 'MD03',
      'Pelanggan tidak ditemukan.', NULL, jsonb_build_object('customer_id', p_customer_id), p_reason
    );
  END IF;
  IF NOT v_customer.is_active THEN
    RETURN public.fn_master_data_deny(
      'master_customer_price_set', 'customer_price_rules', NULL, 'MD02',
      'Pelanggan tidak aktif.', to_jsonb(v_customer),
      jsonb_build_object('customer_id', p_customer_id), p_reason
    );
  END IF;

  SELECT * INTO v_product FROM public.products WHERE id = p_product_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_customer_price_set', 'customer_price_rules', NULL, 'MD03',
      'Produk tidak ditemukan.', NULL, jsonb_build_object('product_id', p_product_id), p_reason
    );
  END IF;
  IF NOT v_product.is_active THEN
    RETURN public.fn_master_data_deny(
      'master_customer_price_set', 'customer_price_rules', NULL, 'MD02',
      'Produk tidak aktif.', to_jsonb(v_product),
      jsonb_build_object('product_id', p_product_id), p_reason
    );
  END IF;

  SELECT * INTO v_unit FROM public.units WHERE id = p_unit_id;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_customer_price_set', 'customer_price_rules', NULL, 'MD03',
      'Satuan harga tidak ditemukan.', NULL, jsonb_build_object('unit_id', p_unit_id), p_reason
    );
  END IF;
  IF NOT v_unit.is_active THEN
    RETURN public.fn_master_data_deny(
      'master_customer_price_set', 'customer_price_rules', NULL, 'MD02',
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
        'master_customer_price_set', 'customer_price_rules', NULL, 'MD03',
        'Satuan harga belum memiliki konversi untuk produk ini.',
        NULL, jsonb_build_object('product_id', p_product_id, 'unit_id', p_unit_id), p_reason
      );
    END IF;
  END IF;

  SELECT reference_cost INTO v_reference_cost
  FROM public.product_costs WHERE product_id = p_product_id;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_customer_price_set', 'customer_price_rules', NULL, 'MD02',
      'HPP referensi belum ditetapkan; harga tidak dapat divalidasi.',
      NULL, jsonb_build_object('product_id', p_product_id), p_reason
    );
  END IF;
  v_floor := v_reference_cost::NUMERIC * v_factor;
  IF p_price IS NULL OR p_price <= 0 OR p_price::NUMERIC < v_floor THEN
    RETURN public.fn_master_data_deny(
      'master_customer_price_set', 'customer_price_rules', NULL, 'MD02',
      'Harga harus positif dan tidak boleh di bawah HPP referensi dikalikan faktor satuan.',
      NULL, jsonb_build_object('floor_price', v_floor, 'price', p_price), p_reason
    );
  END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) = 0 THEN
    RETURN public.fn_master_data_deny(
      'master_customer_price_set', 'customer_price_rules', NULL, 'MD02',
      'Alasan wajib diisi.', NULL,
      jsonb_build_object('customer_id', p_customer_id, 'product_id', p_product_id), p_reason
    );
  END IF;

  SELECT * INTO v_old FROM public.customer_price_rules
  WHERE customer_id = p_customer_id AND product_id = p_product_id
    AND unit_id = p_unit_id AND is_active
  FOR UPDATE;
  v_exists := FOUND;
  SELECT min_margin_percent INTO v_min_margin
  FROM public.pricing_settings WHERE id = '00000000-0000-0000-0000-000000000001';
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
    UPDATE public.customer_price_rules
    SET price = p_price, updated_at = now(), updated_by = auth.uid()
    WHERE id = v_old.id RETURNING * INTO v_new;
  ELSE
    INSERT INTO public.customer_price_rules (
      customer_id, product_id, unit_id, price, is_active, created_by, updated_by
    ) VALUES (
      p_customer_id, p_product_id, p_unit_id, p_price, true, auth.uid(), auth.uid()
    ) RETURNING * INTO v_new;
  END IF;
  INSERT INTO public.customer_price_histories (
    customer_id, product_id, unit_id, old_price, new_price, reason,
    changed_by, created_by, updated_by
  ) VALUES (
    p_customer_id, p_product_id, p_unit_id,
    CASE WHEN v_exists THEN v_old.price ELSE NULL END,
    p_price, btrim(p_reason), auth.uid(), auth.uid(), auth.uid()
  );
  PERFORM public.fn_master_data_audit_write(
    'master_customer_price_set', 'customer_price_rules', v_new.id::TEXT, 'SUCCESS',
    CASE WHEN v_exists THEN to_jsonb(v_old) ELSE NULL END,
    to_jsonb(v_new), btrim(p_reason)
  );
  RETURN public.fn_foundation_result_ok(
    to_jsonb(v_new) || jsonb_build_object('warnings', v_warnings)
  );
EXCEPTION
  WHEN unique_violation THEN
    RETURN public.fn_master_data_deny(
      'master_customer_price_set', 'customer_price_rules', NULL, 'MD01',
      'Aturan harga khusus pelanggan untuk produk dan satuan tersebut sudah ada.',
      NULL, jsonb_build_object('customer_id', p_customer_id, 'product_id', p_product_id,
        'unit_id', p_unit_id), p_reason
    );
  WHEN check_violation THEN
    RETURN public.fn_master_data_deny(
      'master_customer_price_set', 'customer_price_rules', NULL, 'MD02',
      'Harga khusus pelanggan tidak valid.',
      NULL, jsonb_build_object('price', p_price), p_reason
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.master_customer_price_deactivate(
  p_rule_id UUID,
  p_reason TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_old public.customer_price_rules%ROWTYPE;
  v_new public.customer_price_rules%ROWTYPE;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_customer_price_deactivate', 'customer_price_rules', p_rule_id::TEXT, 'ADMIN',
    jsonb_build_object('rule_id', p_rule_id), p_reason
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) = 0 THEN
    RETURN public.fn_master_data_deny(
      'master_customer_price_deactivate', 'customer_price_rules', p_rule_id::TEXT, 'MD02',
      'Alasan penonaktifan aturan harga wajib diisi.',
      NULL, jsonb_build_object('rule_id', p_rule_id), p_reason
    );
  END IF;
  SELECT * INTO v_old FROM public.customer_price_rules WHERE id = p_rule_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN public.fn_master_data_deny(
      'master_customer_price_deactivate', 'customer_price_rules', p_rule_id::TEXT, 'MD03',
      'Aturan harga tidak ditemukan.', NULL, jsonb_build_object('rule_id', p_rule_id), p_reason
    );
  END IF;
  IF NOT v_old.is_active THEN
    RETURN public.fn_master_data_deny(
      'master_customer_price_deactivate', 'customer_price_rules', p_rule_id::TEXT, 'MD02',
      'Aturan harga sudah tidak aktif.', to_jsonb(v_old),
      jsonb_build_object('rule_id', p_rule_id), p_reason
    );
  END IF;

  UPDATE public.customer_price_rules
  SET is_active = false, updated_at = now(), updated_by = auth.uid()
  WHERE id = p_rule_id RETURNING * INTO v_new;
  INSERT INTO public.customer_price_histories (
    customer_id, product_id, unit_id, old_price, new_price, reason,
    changed_by, created_by, updated_by
  ) VALUES (
    v_old.customer_id, v_old.product_id, v_old.unit_id, v_old.price, v_old.price,
    btrim(p_reason), auth.uid(), auth.uid(), auth.uid()
  );
  PERFORM public.fn_master_data_audit_write(
    'master_customer_price_deactivate', 'customer_price_rules', p_rule_id::TEXT, 'SUCCESS',
    to_jsonb(v_old), to_jsonb(v_new), btrim(p_reason)
  );
  RETURN public.fn_foundation_result_ok(to_jsonb(v_new));
END;
$$;

CREATE OR REPLACE FUNCTION public.master_customer_price_list(
  p_customer_id UUID,
  p_include_inactive BOOLEAN DEFAULT false
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_items JSONB;
BEGIN
  v_denial := public.fn_master_data_authorize(
    'master_customer_price_list', 'customer_price_rules', NULL, 'MANAGER',
    jsonb_build_object('customer_id', p_customer_id, 'include_inactive', p_include_inactive)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.customers WHERE id = p_customer_id) THEN
    RETURN public.fn_master_data_deny(
      'master_customer_price_list', 'customer_price_rules', NULL, 'MD03',
      'Pelanggan tidak ditemukan.', NULL, jsonb_build_object('customer_id', p_customer_id)
    );
  END IF;
  SELECT COALESCE(jsonb_agg(to_jsonb(page_row) ORDER BY page_row.product_name, page_row.unit_code),
    '[]'::JSONB) INTO v_items
  FROM (
    SELECT cpr.id AS rule_id, cpr.customer_id, cpr.product_id,
      p.name AS product_name, p.sku, cpr.unit_id, u.code AS unit_code,
      cpr.price, cpr.is_active, cpr.updated_at
    FROM public.customer_price_rules cpr
    JOIN public.products p ON p.id = cpr.product_id
    JOIN public.units u ON u.id = cpr.unit_id
    WHERE cpr.customer_id = p_customer_id
      AND (p_include_inactive OR cpr.is_active)
  ) page_row;
  RETURN public.fn_foundation_result_ok(jsonb_build_object('items', v_items));
END;
$$;

REVOKE ALL ON FUNCTION public.fn_customer_price_histories_immutable()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.master_conversion_set(UUID, UUID, NUMERIC, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_conversion_set(UUID, UUID, NUMERIC, TEXT)
  TO authenticated;
REVOKE ALL ON FUNCTION public.master_conversion_remove(UUID, UUID, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_conversion_remove(UUID, UUID, TEXT)
  TO authenticated;
REVOKE ALL ON FUNCTION public.master_cost_set(UUID, BIGINT, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_cost_set(UUID, BIGINT, TEXT)
  TO authenticated;
REVOKE ALL ON FUNCTION public.master_customer_price_set(UUID, UUID, UUID, BIGINT, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_customer_price_set(UUID, UUID, UUID, BIGINT, TEXT)
  TO authenticated;
REVOKE ALL ON FUNCTION public.master_customer_price_deactivate(UUID, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_customer_price_deactivate(UUID, TEXT)
  TO authenticated;
REVOKE ALL ON FUNCTION public.master_customer_price_list(UUID, BOOLEAN)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.master_customer_price_list(UUID, BOOLEAN)
  TO authenticated;
