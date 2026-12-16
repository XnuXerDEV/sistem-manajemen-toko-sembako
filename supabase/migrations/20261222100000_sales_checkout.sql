-- ============================================================================
-- 20261222100000_sales_checkout.sql
-- Tahap 7c-2: checkout penjualan (database + RPC, TANPA UI).
--
-- Satu RPC tulis `sale_create` benar-benar menyimpan penjualan: stok Toko
-- dipotong FIFO nyata (fn_stock_fifo_plan versi mengunci), kas laci dicatat
-- lewat fn_cash_movement_post (SALE_CASH sebesar cash_due bersih), dan
-- persetujuan DISCOUNT/BELOW_COST_SALE dikonsumsi atomik. Semua harga,
-- diskon, pembulatan, dan kembalian dihitung ULANG di server lewat
-- fn_sale_calculate dari 7c-1 apa adanya (tidak ada duplikasi rumus; klien
-- tidak dipercaya angkanya). Pembayaran wajib lunas saat itu juga; kredit = 7d.
-- Satu transaksi database: kegagalan apa pun tidak menyimpan apa pun, dan
-- tahap konsumsi approval dibungkus sub-blok savepoint (BEGIN..EXCEPTION)
-- agar persetujuan pertama tidak tertinggal terpakai bila kedua gagal.
-- Kode baru: SAL01 keranjang/pembayaran belum valid; SAL03 harga/HPP berubah
-- saat penguncian; SAL02 dicadangkan Tahap 8. Modul tidak mengubah migration
-- 7c-1. Gaya meniru 6a/7b/7c-1 persis: RLS ENABLE+FORCE, SELECT langsung hanya
-- OWNER/ADMIN, tanpa GRANT tulis, REVOKE ALL lalu GRANT EXECUTE ke
-- authenticated hanya RPC, SECURITY DEFINER `search_path = public, pg_temp`.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Tabel sales: header penjualan (append-only lewat trigger guard).
-- ---------------------------------------------------------------------------
CREATE TABLE public.sales (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sale_number TEXT NOT NULL UNIQUE
    CHECK (sale_number ~ '^SAL-[0-9]{6}-[0-9]{3,}$'),
  sold_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  status TEXT NOT NULL DEFAULT 'POSTED' CHECK (status IN ('POSTED', 'VOIDED')),
  cashier_user_id UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  cashier_session_id UUID REFERENCES public.cashier_sessions(id) ON DELETE RESTRICT,
  cash_session_id UUID NOT NULL REFERENCES public.cash_sessions(id) ON DELETE RESTRICT,
  customer_id UUID REFERENCES public.customers(id) ON DELETE RESTRICT,
  subtotal BIGINT NOT NULL,
  discount_total BIGINT NOT NULL,
  total_exact BIGINT NOT NULL,
  rounding_amount BIGINT NOT NULL,
  total_final BIGINT NOT NULL,
  cash_received BIGINT NOT NULL,
  cash_due BIGINT NOT NULL,
  change_given BIGINT NOT NULL,
  qris_amount BIGINT NOT NULL,
  transfer_amount BIGINT NOT NULL,
  has_discount BOOLEAN NOT NULL DEFAULT false,
  has_below_cost BOOLEAN NOT NULL DEFAULT false,
  discount_approval_id UUID REFERENCES public.approval_grants(id) ON DELETE RESTRICT,
  below_cost_approval_id UUID REFERENCES public.approval_grants(id) ON DELETE RESTRICT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  CHECK (subtotal >= 0 AND discount_total >= 0 AND total_exact >= 0
    AND rounding_amount >= 0 AND total_final >= 0 AND cash_received >= 0
    AND cash_due >= 0 AND change_given >= 0 AND qris_amount >= 0
    AND transfer_amount >= 0),
  CHECK (subtotal - discount_total = total_exact),
  CHECK (total_exact + rounding_amount = total_final),
  CHECK (cash_due + qris_amount + transfer_amount = total_final),
  CHECK (change_given = cash_received - cash_due),
  CHECK (rounding_amount BETWEEN 0 AND 499),
  CHECK (rounding_amount = 0 OR cash_due > 0)
);

CREATE TABLE public.sale_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sale_id UUID NOT NULL REFERENCES public.sales(id) ON DELETE RESTRICT,
  line_no INTEGER NOT NULL CHECK (line_no > 0),
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  sku TEXT NOT NULL,
  product_name TEXT NOT NULL,
  unit_id UUID NOT NULL REFERENCES public.units(id) ON DELETE RESTRICT,
  quantity NUMERIC(18,3) NOT NULL CHECK (quantity > 0),
  factor_to_base NUMERIC(20,8) NOT NULL CHECK (factor_to_base > 0),
  base_quantity NUMERIC(18,3) NOT NULL CHECK (base_quantity > 0),
  price_source TEXT NOT NULL CHECK (price_source IN ('NORMAL', 'WHOLESALE', 'CUSTOMER')),
  unit_price BIGINT NOT NULL,
  line_subtotal BIGINT NOT NULL,
  discount_amount BIGINT NOT NULL,
  line_net BIGINT NOT NULL,
  cogs_amount BIGINT NOT NULL CHECK (cogs_amount >= 0),
  below_cost BOOLEAN,
  UNIQUE (sale_id, line_no)
);

CREATE TABLE public.sale_batch_allocations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sale_item_id UUID NOT NULL REFERENCES public.sale_items(id) ON DELETE RESTRICT,
  batch_id UUID NOT NULL REFERENCES public.inventory_batches(id) ON DELETE RESTRICT,
  quantity NUMERIC(18,3) NOT NULL CHECK (quantity > 0),
  unit_cost BIGINT NOT NULL CHECK (unit_cost >= 0)
);

CREATE TABLE public.sale_payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sale_id UUID NOT NULL REFERENCES public.sales(id) ON DELETE RESTRICT,
  method TEXT NOT NULL CHECK (method IN ('CASH', 'QRIS', 'TRANSFER')),
  amount BIGINT NOT NULL CHECK (amount > 0)
);

CREATE INDEX idx_sales_sold_at ON public.sales (sold_at DESC);
CREATE INDEX idx_sales_cash_session ON public.sales (cash_session_id);
CREATE INDEX idx_sales_customer_sold_at ON public.sales (customer_id, sold_at DESC);
CREATE INDEX idx_sales_cashier ON public.sales (cashier_user_id);
CREATE INDEX idx_sale_items_sale ON public.sale_items (sale_id);
CREATE INDEX idx_sale_items_product ON public.sale_items (product_id);
CREATE INDEX idx_allocations_item ON public.sale_batch_allocations (sale_item_id);
CREATE INDEX idx_allocations_batch ON public.sale_batch_allocations (batch_id);
CREATE INDEX idx_sale_payments_sale ON public.sale_payments (sale_id);

-- ---------------------------------------------------------------------------
-- 2. Trigger append-only untuk keempat tabel (Tahap 8 menambah jalur
--    pembatalan lewat migration sendiri).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_sales_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'Data penjualan bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;
CREATE TRIGGER trg_sales_append_only
  BEFORE UPDATE OR DELETE ON public.sales
  FOR EACH ROW EXECUTE FUNCTION public.fn_sales_append_only();
CREATE TRIGGER trg_sale_items_append_only
  BEFORE UPDATE OR DELETE ON public.sale_items
  FOR EACH ROW EXECUTE FUNCTION public.fn_sales_append_only();
CREATE TRIGGER trg_sale_batch_allocations_append_only
  BEFORE UPDATE OR DELETE ON public.sale_batch_allocations
  FOR EACH ROW EXECUTE FUNCTION public.fn_sales_append_only();
CREATE TRIGGER trg_sale_payments_append_only
  BEFORE UPDATE OR DELETE ON public.sale_payments
  FOR EACH ROW EXECUTE FUNCTION public.fn_sales_append_only();
CREATE TRIGGER trg_sales_no_truncate
  BEFORE TRUNCATE ON public.sales
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_sales_append_only();
CREATE TRIGGER trg_sale_items_no_truncate
  BEFORE TRUNCATE ON public.sale_items
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_sales_append_only();
CREATE TRIGGER trg_sale_batch_allocations_no_truncate
  BEFORE TRUNCATE ON public.sale_batch_allocations
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_sales_append_only();
CREATE TRIGGER trg_sale_payments_no_truncate
  BEFORE TRUNCATE ON public.sale_payments
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_sales_append_only();

-- ---------------------------------------------------------------------------
-- 3. Penomoran SAL-YYYYMM-NNN lewat stock_document_counters (pola PUR 6a).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_sale_next_doc_number()
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_period TEXT := to_char(clock_timestamp() AT TIME ZONE 'Asia/Jakarta', 'YYYYMM');
  v_value INTEGER;
BEGIN
  INSERT INTO public.stock_document_counters (prefix, period, last_value)
  VALUES ('SAL', v_period, 1)
  ON CONFLICT (prefix, period)
  DO UPDATE SET last_value = public.stock_document_counters.last_value + 1
  RETURNING last_value INTO v_value;

  RETURN 'SAL-' || v_period || '-' || lpad(v_value::TEXT, 3, '0');
END;
$$;

-- ---------------------------------------------------------------------------
-- 4. RLS ENABLE+FORCE; SELECT langsung hanya OWNER/ADMIN; tanpa GRANT tulis.
-- ---------------------------------------------------------------------------
ALTER TABLE public.sales ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sales FORCE ROW LEVEL SECURITY;
ALTER TABLE public.sale_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sale_items FORCE ROW LEVEL SECURITY;
ALTER TABLE public.sale_batch_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sale_batch_allocations FORCE ROW LEVEL SECURITY;
ALTER TABLE public.sale_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sale_payments FORCE ROW LEVEL SECURITY;

CREATE POLICY sales_select_owner_admin ON public.sales
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));
CREATE POLICY sale_items_select_owner_admin ON public.sale_items
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));
CREATE POLICY sale_batch_allocations_select_owner_admin ON public.sale_batch_allocations
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));
CREATE POLICY sale_payments_select_owner_admin ON public.sale_payments
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

REVOKE ALL ON TABLE public.sales
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.sale_items
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.sale_batch_allocations
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.sale_payments
  FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE public.sales TO authenticated;
GRANT SELECT ON TABLE public.sale_items TO authenticated;
GRANT SELECT ON TABLE public.sale_batch_allocations TO authenticated;
GRANT SELECT ON TABLE public.sale_payments TO authenticated;

-- ---------------------------------------------------------------------------
-- 5. RPC sale_create (satu-satunya RPC tulis penjualan).
--    Urutan keras: authorize -> validasi bentuk kasir -> idempotensi ->
--    sesi kas OPEN (CSH03) -> fn_sale_calculate (SAL01) -> kelengkapan
--    approval (APR01/MD02) -> kunci stok FIFO urut product_id + hitung ulang
--    HPP nyata & below_cost (STK02/SAL03) -> [savepoint: konsumsi approval,
--    nomor dokumen, tulis sales/items/allocations/payments, potong stok,
--    kas SALE_CASH, audit] -> complete idempotensi.
--    Nomor dokumen diambil INSIDE savepoint sehingga kegagalan checkout
--    tidak memajukan counter (rollback savepoint membatalkan increment).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sale_create(
  p_lines JSONB DEFAULT NULL,
  p_customer_id UUID DEFAULT NULL,
  p_payment JSONB DEFAULT NULL,
  p_approvals JSONB DEFAULT NULL,
  p_idempotency_key UUID DEFAULT NULL,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_create';
  v_scope CONSTANT TEXT := 'sale_create';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_discount_appr UUID;
  v_below_appr UUID;
  v_cash_session public.cash_sessions%ROWTYPE;
  v_calc JSONB;
  v_data JSONB;
  v_pay JSONB;
  v_calc_issues JSONB;
  v_stock_only BOOLEAN := false;
  v_sal01 JSONB;
  v_req_appr JSONB;
  v_req_discount JSONB := NULL;
  v_req_below JSONB := NULL;
  v_store_id UUID;
  v_line RECORD;
  v_plan JSONB;
  v_alloc RECORD;
  v_plans JSONB := '[]'::JSONB;
  v_real_below_ids UUID[] := '{}';
  v_calc_below_ids UUID[] := '{}';
  v_cogs BIGINT;
  v_below_real BOOLEAN;
  v_sale_id UUID;
  v_sale_number TEXT;
  v_sold_at TIMESTAMPTZ;
  v_consume JSONB;
  v_fail JSONB;
  v_approver_discount UUID;
  v_approver_below UUID;
  v_post JSONB;
  v_apply JSONB;
  v_item_id UUID;
  v_factor NUMERIC;
  v_result_lines JSONB := '[]'::JSONB;
  v_result JSONB;
  v_line_no INTEGER;
  v_methods JSONB := '[]'::JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sales', NULL, 'CASHIER',
    jsonb_build_object('customer_id', p_customer_id, 'has_payment', p_payment IS NOT NULL)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_payment IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'sales', NULL, 'MD02',
      'Pembayaran wajib diisi untuk checkout.',
      NULL, jsonb_build_object('payment', NULL)
    );
  END IF;

  IF p_approvals IS NOT NULL THEN
    IF jsonb_typeof(p_approvals) <> 'object' THEN
      RETURN public.fn_stock_deny(
        v_action, 'sales', NULL, 'MD02',
        'approvals wajib berupa objek JSON.',
        NULL, jsonb_build_object('approvals_type', jsonb_typeof(p_approvals))
      );
    END IF;
    IF p_approvals ? 'discount_approval_id' AND p_approvals -> 'discount_approval_id' IS NOT NULL THEN
      v_discount_appr := public.fn_stock_parse_uuid(p_approvals ->> 'discount_approval_id');
      IF v_discount_appr IS NULL THEN
        RETURN public.fn_stock_deny(
          v_action, 'sales', NULL, 'MD02',
          'discount_approval_id tidak valid.',
          NULL, jsonb_build_object('discount_approval_id', p_approvals ->> 'discount_approval_id')
        );
      END IF;
    END IF;
    IF p_approvals ? 'below_cost_approval_id' AND p_approvals -> 'below_cost_approval_id' IS NOT NULL THEN
      v_below_appr := public.fn_stock_parse_uuid(p_approvals ->> 'below_cost_approval_id');
      IF v_below_appr IS NULL THEN
        RETURN public.fn_stock_deny(
          v_action, 'sales', NULL, 'MD02',
          'below_cost_approval_id tidak valid.',
          NULL, jsonb_build_object('below_cost_approval_id', p_approvals ->> 'below_cost_approval_id')
        );
      END IF;
    END IF;
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'sales', NULL, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_request_hash := md5(jsonb_build_object(
    'lines', p_lines,
    'customer_id', p_customer_id,
    'payment', p_payment,
    'discount_approval_id', v_discount_appr,
    'below_cost_approval_id', v_below_appr,
    'cashier_session_id', p_cashier_session_id,
    'epoch', p_epoch
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  -- Sesi kas wajib OPEN; kunci barisnya agar hitungan kas tidak menyela.
  SELECT * INTO v_cash_session FROM public.cash_sessions
  WHERE status = 'OPEN'
  ORDER BY opened_at, id
  LIMIT 1
  FOR UPDATE;
  IF NOT FOUND THEN
    v_denial := public.fn_stock_deny(
      v_action, 'sales', NULL, 'CSH03',
      'Buka kas terlebih dahulu.',
      NULL, jsonb_build_object()
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  -- Hitung ulang di server (sumber kebenaran yang sama dengan preview).
  v_calc := public.fn_sale_calculate(p_lines, p_customer_id, p_payment);
  IF v_calc->>'ok' IS DISTINCT FROM 'true' THEN
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_calc);
    RETURN v_calc;
  END IF;
  v_data := v_calc -> 'data';
  v_pay := v_data -> 'payment';
  v_store_id := v_data #>> '{internal,store_location_id}';

  -- Issue STK02 murni (stok Toko kurang menurut hitung baca) diteruskan ke
  -- langkah penguncian FIFO di bawah yang mengembalikan STK02 tingkat atas;
  -- issue baris lain atau pembayaran tak valid -> SAL01 di sini.
  SELECT COALESCE(bool_and((iss ->> 'code') = 'STK02'), false)
    AND EXISTS (
      SELECT 1 FROM jsonb_array_elements(v_data -> 'lines') ln0,
             jsonb_array_elements(ln0 -> 'issues') iss0
    )
  INTO v_stock_only
  FROM jsonb_array_elements(v_data -> 'lines') ln,
       jsonb_array_elements(ln -> 'issues') iss;

  IF (v_data #>> '{can_checkout}') IS DISTINCT FROM 'true'
     AND NOT (v_stock_only AND (v_pay ->> 'payment_valid') = 'true') THEN
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'product_id', ln -> 'product_id',
      'issues', ln -> 'issues'
    )), '[]'::JSONB) INTO v_calc_issues
    FROM jsonb_array_elements(v_data -> 'lines') ln
    WHERE jsonb_array_length(ln -> 'issues') > 0;
    v_sal01 := public.fn_stock_deny(
      v_action, 'sales', NULL, 'SAL01',
      'Keranjang atau pembayaran belum valid.',
      NULL, jsonb_build_object(
        'issues', COALESCE(v_calc_issues, '[]'::JSONB),
        'payment_issue', v_pay -> 'payment_issue'
      )
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_sal01);
    RETURN v_sal01;
  END IF;

  -- Kelengkapan persetujuan sesuai approvals_required.
  FOR v_req_appr IN SELECT value FROM jsonb_array_elements(v_data -> 'approvals_required') LOOP
    IF v_req_appr ->> 'action' = 'DISCOUNT' THEN
      v_req_discount := v_req_appr;
    ELSIF v_req_appr ->> 'action' = 'BELOW_COST_SALE' THEN
      v_req_below := v_req_appr;
    END IF;
  END LOOP;

  IF v_req_discount IS NOT NULL AND v_discount_appr IS NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'sales', NULL, 'APR01',
      'Persetujuan tidak ditemukan.',
      NULL, jsonb_build_object('action', 'DISCOUNT')
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;
  IF v_req_below IS NOT NULL AND v_below_appr IS NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'sales', NULL, 'APR01',
      'Persetujuan tidak ditemukan.',
      NULL, jsonb_build_object('action', 'BELOW_COST_SALE')
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;
  IF v_req_discount IS NULL AND v_discount_appr IS NOT NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'sales', NULL, 'MD02',
      'Persetujuan diskon tidak diperlukan untuk penjualan ini.',
      NULL, jsonb_build_object('discount_approval_id', v_discount_appr)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;
  IF v_req_below IS NULL AND v_below_appr IS NOT NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'sales', NULL, 'MD02',
      'Persetujuan di bawah HPP tidak diperlukan untuk penjualan ini.',
      NULL, jsonb_build_object('below_cost_approval_id', v_below_appr)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  -- Kunci stok urut product_id, hitung ulang HPP nyata & below_cost.
  FOR v_line IN
    SELECT elem AS ln
    FROM jsonb_array_elements(v_data -> 'lines') elem
    ORDER BY (elem ->> 'product_id')::UUID
  LOOP
    v_plan := public.fn_stock_fifo_plan(
      (v_line.ln ->> 'product_id')::UUID,
      v_store_id::UUID,
      (v_line.ln ->> 'base_quantity')::NUMERIC
    );
    IF v_plan->>'ok' IS DISTINCT FROM 'true' THEN
      v_denial := public.fn_stock_deny(
        v_action, 'sales', NULL, 'STK02',
        'Stok Toko tidak mencukupi.',
        NULL, jsonb_build_object('product_id', v_line.ln -> 'product_id')
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    v_cogs := 0;
    FOR v_alloc IN SELECT value FROM jsonb_array_elements(v_plan #> '{data,items}') LOOP
      v_cogs := v_cogs + round((v_alloc.value ->> 'quantity')::NUMERIC
                                * (v_alloc.value ->> 'unit_cost')::BIGINT)::BIGINT;
    END LOOP;
    v_below_real := (v_line.ln ->> 'line_net')::BIGINT < v_cogs;
    IF v_below_real THEN
      v_real_below_ids := v_real_below_ids || (v_line.ln ->> 'product_id')::UUID;
    END IF;
    IF (v_line.ln ->> 'below_cost') = 'true' THEN
      v_calc_below_ids := v_calc_below_ids || (v_line.ln ->> 'product_id')::UUID;
    END IF;

    v_plans := v_plans || jsonb_build_array(jsonb_build_object(
      'product_id', v_line.ln -> 'product_id',
      'items', v_plan #> '{data,items}',
      'cogs_amount', v_cogs,
      'below_cost', v_below_real
    ));
  END LOOP;

  IF v_real_below_ids IS DISTINCT FROM v_calc_below_ids THEN
    v_denial := public.fn_stock_deny(
      v_action, 'sales', NULL, 'SAL03',
      'Harga/HPP berubah, ulangi checkout.',
      NULL, jsonb_build_object()
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  -- ================================================================
  -- Savepoint: konsumsi approval + semua tulisan. Kegagalan sentinel
  -- P0001 me-rollback seluruh sub-blok (approval pertama ikut batal).
  -- ================================================================
  BEGIN
    v_sale_id := gen_random_uuid();
    v_sold_at := clock_timestamp();

    IF v_req_discount IS NOT NULL THEN
      v_consume := public.fn_approval_consume(
        v_discount_appr, 'DISCOUNT', v_req_discount -> 'subject',
        (v_req_discount ->> 'amount')::BIGINT, 'sale:' || v_sale_id::TEXT
      );
      IF v_consume->>'ok' IS DISTINCT FROM 'true' THEN
        v_fail := v_consume;
        RAISE EXCEPTION 'sale approval failed' USING ERRCODE = 'P0001';
      END IF;
      v_approver_discount := (v_consume #>> '{data,approver_user_id}')::UUID;
    END IF;

    IF v_req_below IS NOT NULL THEN
      v_consume := public.fn_approval_consume(
        v_below_appr, 'BELOW_COST_SALE', v_req_below -> 'subject',
        (v_req_below ->> 'amount')::BIGINT, 'sale:' || v_sale_id::TEXT
      );
      IF v_consume->>'ok' IS DISTINCT FROM 'true' THEN
        v_fail := v_consume;
        RAISE EXCEPTION 'sale approval failed' USING ERRCODE = 'P0001';
      END IF;
      v_approver_below := (v_consume #>> '{data,approver_user_id}')::UUID;
    END IF;

    v_sale_number := public.fn_sale_next_doc_number();

    INSERT INTO public.sales (
      id, sale_number, sold_at, status, cashier_user_id, cashier_session_id,
      cash_session_id, customer_id, subtotal, discount_total, total_exact,
      rounding_amount, total_final, cash_received, cash_due, change_given,
      qris_amount, transfer_amount, has_discount, has_below_cost,
      discount_approval_id, below_cost_approval_id
    ) VALUES (
      v_sale_id, v_sale_number, v_sold_at, 'POSTED', v_actor,
      CASE WHEN v_role = 'CASHIER' THEN p_cashier_session_id ELSE NULL END,
      v_cash_session.id, p_customer_id,
      (v_data ->> 'subtotal')::BIGINT, (v_data ->> 'discount_total')::BIGINT,
      (v_data ->> 'total_exact')::BIGINT, (v_pay ->> 'rounding')::BIGINT,
      (v_pay ->> 'total_final')::BIGINT, (v_pay ->> 'cash_received')::BIGINT,
      (v_pay ->> 'cash_due')::BIGINT, (v_pay ->> 'change')::BIGINT,
      (v_pay ->> 'qris')::BIGINT, (v_pay ->> 'transfer')::BIGINT,
      v_req_discount IS NOT NULL, v_req_below IS NOT NULL,
      CASE WHEN v_req_discount IS NOT NULL THEN v_discount_appr ELSE NULL END,
      CASE WHEN v_req_below IS NOT NULL THEN v_below_appr ELSE NULL END
    );

    v_line_no := 0;
    FOR v_line IN SELECT value AS ln FROM jsonb_array_elements(v_data -> 'lines') LOOP
      v_line_no := v_line_no + 1;

      IF (v_line.ln ->> 'unit_id')::UUID IN (
        SELECT base_unit_id FROM public.products WHERE id = (v_line.ln ->> 'product_id')::UUID
      ) THEN
        v_factor := 1;
      ELSE
        SELECT factor_to_base INTO v_factor FROM public.product_unit_conversions
        WHERE product_id = (v_line.ln ->> 'product_id')::UUID
          AND unit_id = (v_line.ln ->> 'unit_id')::UUID;
      END IF;

      INSERT INTO public.sale_items (
        sale_id, line_no, product_id, sku, product_name, unit_id,
        quantity, factor_to_base, base_quantity, price_source, unit_price,
        line_subtotal, discount_amount, line_net, cogs_amount, below_cost
      ) VALUES (
        v_sale_id, v_line_no, (v_line.ln ->> 'product_id')::UUID,
        v_line.ln ->> 'sku', v_line.ln ->> 'product_name',
        (v_line.ln ->> 'unit_id')::UUID,
        (v_line.ln ->> 'quantity')::NUMERIC, v_factor,
        (v_line.ln ->> 'base_quantity')::NUMERIC,
        v_line.ln ->> 'price_source', (v_line.ln ->> 'unit_price')::BIGINT,
        (v_line.ln ->> 'line_subtotal')::BIGINT,
        (v_line.ln ->> 'discount_amount')::BIGINT,
        (v_line.ln ->> 'line_net')::BIGINT,
        (SELECT (pl ->> 'cogs_amount')::BIGINT FROM jsonb_array_elements(v_plans) pl
          WHERE pl ->> 'product_id' = v_line.ln ->> 'product_id'),
        (SELECT (pl ->> 'below_cost')::BOOLEAN FROM jsonb_array_elements(v_plans) pl
          WHERE pl ->> 'product_id' = v_line.ln ->> 'product_id')
      ) RETURNING id INTO v_item_id;

      FOR v_alloc IN
        SELECT value FROM jsonb_array_elements((
          SELECT pl -> 'items' FROM jsonb_array_elements(v_plans) pl
          WHERE pl ->> 'product_id' = v_line.ln ->> 'product_id'
        ))
      LOOP
        INSERT INTO public.sale_batch_allocations (sale_item_id, batch_id, quantity, unit_cost)
        VALUES (
          v_item_id, (v_alloc.value ->> 'batch_id')::UUID,
          (v_alloc.value ->> 'quantity')::NUMERIC, (v_alloc.value ->> 'unit_cost')::BIGINT
        );
        v_apply := public.fn_stock_apply_movement(
          (v_alloc.value ->> 'batch_id')::UUID, v_store_id::UUID, 'SALE',
          -((v_alloc.value ->> 'quantity')::NUMERIC), 'SALE', v_sale_id::TEXT, NULL
        );
        IF v_apply->>'ok' IS DISTINCT FROM 'true' THEN
          v_fail := v_apply;
          RAISE EXCEPTION 'sale stock apply failed' USING ERRCODE = 'P0001';
        END IF;
      END LOOP;

      v_result_lines := v_result_lines || jsonb_build_array(jsonb_build_object(
        'product_id', v_line.ln -> 'product_id',
        'product_name', v_line.ln -> 'product_name',
        'quantity', v_line.ln -> 'quantity',
        'unit_price', v_line.ln -> 'unit_price',
        'line_net', v_line.ln -> 'line_net'
      ));
    END LOOP;

    IF (v_pay ->> 'qris')::BIGINT > 0 THEN
      INSERT INTO public.sale_payments (sale_id, method, amount)
      VALUES (v_sale_id, 'QRIS', (v_pay ->> 'qris')::BIGINT);
      v_methods := v_methods || jsonb_build_array('QRIS');
    END IF;
    IF (v_pay ->> 'transfer')::BIGINT > 0 THEN
      INSERT INTO public.sale_payments (sale_id, method, amount)
      VALUES (v_sale_id, 'TRANSFER', (v_pay ->> 'transfer')::BIGINT);
      v_methods := v_methods || jsonb_build_array('TRANSFER');
    END IF;
    IF (v_pay ->> 'cash_due')::BIGINT > 0 THEN
      INSERT INTO public.sale_payments (sale_id, method, amount)
      VALUES (v_sale_id, 'CASH', (v_pay ->> 'cash_due')::BIGINT);
      v_methods := v_methods || jsonb_build_array('CASH');
    END IF;

    IF (v_pay ->> 'cash_due')::BIGINT > 0 THEN
      v_post := public.fn_cash_movement_post(
        v_cash_session.id, 'SALE_CASH', (v_pay ->> 'cash_due')::BIGINT,
        'SALE', v_sale_id::TEXT, NULL, NULL, NULL
      );
      IF v_post->>'ok' IS DISTINCT FROM 'true' THEN
        v_fail := v_post;
        RAISE EXCEPTION 'sale cash post failed' USING ERRCODE = 'P0001';
      END IF;
    END IF;

    PERFORM public.fn_stock_audit_write(
      'SALE_CREATE', 'sales', v_sale_id::TEXT, 'SUCCESS',
      NULL,
      jsonb_build_object(
        'sale_id', v_sale_id,
        'sale_number', v_sale_number,
        'total_final', (v_pay ->> 'total_final')::BIGINT,
        'line_count', v_line_no,
        'payment_methods', v_methods
      ),
      NULL
    );
    IF v_req_discount IS NOT NULL THEN
      PERFORM public.fn_stock_audit_write(
        'SALE_DISCOUNT_APPROVED', 'sales', v_sale_id::TEXT, 'SUCCESS',
        NULL,
        jsonb_build_object(
          'sale_id', v_sale_id,
          'approver_user_id', v_approver_discount,
          'amount', (v_req_discount ->> 'amount')::BIGINT
        ),
        NULL
      );
    END IF;
    IF v_req_below IS NOT NULL THEN
      PERFORM public.fn_stock_audit_write(
        'SALE_BELOW_COST', 'sales', v_sale_id::TEXT, 'SUCCESS',
        NULL,
        jsonb_build_object(
          'sale_id', v_sale_id,
          'approver_user_id', v_approver_below,
          'amount', (v_req_below ->> 'amount')::BIGINT,
          'product_ids', COALESCE((
            SELECT jsonb_agg((el ->> 'product_id')::UUID)
            FROM jsonb_array_elements(v_req_below #> '{subject,lines}') el
          ), '[]'::JSONB)
        ),
        NULL
      );
    END IF;
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_fail);
    RETURN v_fail;
  END;

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'sale_id', v_sale_id,
    'sale_number', v_sale_number,
    'sold_at', v_sold_at,
    'total_exact', (v_data ->> 'total_exact')::BIGINT,
    'rounding_amount', (v_pay ->> 'rounding')::BIGINT,
    'total_final', (v_pay ->> 'total_final')::BIGINT,
    'cash_received', (v_pay ->> 'cash_received')::BIGINT,
    'cash_due', (v_pay ->> 'cash_due')::BIGINT,
    'change_given', (v_pay ->> 'change')::BIGINT,
    'qris_amount', (v_pay ->> 'qris')::BIGINT,
    'transfer_amount', (v_pay ->> 'transfer')::BIGINT,
    'lines', v_result_lines,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. RPC sale_get: OWNER/ADMIN lengkap (cogs, profit, alokasi batch);
--    CASHIER hanya miliknya di sesi kas OPEN, tanpa data biaya/batch/laba.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sale_get(
  p_sale_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_get';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_sale public.sales%ROWTYPE;
  v_is_manager BOOLEAN;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sales', p_sale_id::TEXT, 'CASHIER',
    jsonb_build_object('sale_id', p_sale_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_sale_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'sales', NULL, 'MD02',
      'sale_id wajib diisi.',
      NULL, jsonb_build_object('sale_id', p_sale_id)
    );
  END IF;

  SELECT * INTO v_sale FROM public.sales WHERE id = p_sale_id;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'sales', p_sale_id::TEXT, 'MD03',
      'Penjualan tidak ditemukan.',
      NULL, jsonb_build_object('sale_id', p_sale_id)
    );
  END IF;

  v_is_manager := v_role IN ('OWNER', 'ADMIN');
  IF NOT v_is_manager THEN
    IF v_sale.cashier_user_id IS DISTINCT FROM v_actor
       OR NOT EXISTS (
         SELECT 1 FROM public.cash_sessions cs
         WHERE cs.id = v_sale.cash_session_id AND cs.status = 'OPEN'
       ) THEN
      RETURN public.fn_stock_deny(
        v_action, 'sales', p_sale_id::TEXT, 'AUTH2',
        'Kasir hanya boleh melihat penjualannya sendiri pada sesi kas yang masih terbuka.',
        NULL, jsonb_build_object('attempted_role', v_role, 'sale_id', p_sale_id)
      );
    END IF;
  END IF;

  SELECT jsonb_build_object(
    'sale_id', s.id,
    'sale_number', s.sale_number,
    'sold_at', s.sold_at,
    'status', s.status,
    'cashier_user_id', s.cashier_user_id,
    'cashier_user_name', cp.full_name,
    'cash_session_id', s.cash_session_id,
    'customer_id', s.customer_id,
    'customer_name', cu.name,
    'subtotal', s.subtotal,
    'discount_total', s.discount_total,
    'total_exact', s.total_exact,
    'rounding_amount', s.rounding_amount,
    'total_final', s.total_final,
    'cash_received', s.cash_received,
    'cash_due', s.cash_due,
    'change_given', s.change_given,
    'qris_amount', s.qris_amount,
    'transfer_amount', s.transfer_amount,
    'has_discount', s.has_discount,
    'has_below_cost', s.has_below_cost,
    'gross_profit', CASE WHEN v_is_manager THEN (
      SELECT COALESCE(SUM(si.line_net - si.cogs_amount), 0)::BIGINT
      FROM public.sale_items si WHERE si.sale_id = s.id
    ) ELSE NULL END,
    'payments', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'method', sp.method, 'amount', sp.amount
      ) ORDER BY sp.method)
      FROM public.sale_payments sp WHERE sp.sale_id = s.id
    ), '[]'::JSONB),
    'lines', COALESCE((
      SELECT jsonb_agg(
        (jsonb_build_object(
          'line_no', si.line_no,
          'product_id', si.product_id,
          'sku', si.sku,
          'product_name', si.product_name,
          'unit_id', si.unit_id,
          'quantity', si.quantity,
          'base_quantity', si.base_quantity,
          'price_source', si.price_source,
          'unit_price', si.unit_price,
          'line_subtotal', si.line_subtotal,
          'discount_amount', si.discount_amount,
          'line_net', si.line_net
        ) || CASE WHEN v_is_manager THEN jsonb_build_object(
          'cogs_amount', si.cogs_amount,
          'gross_profit', si.line_net - si.cogs_amount,
          'below_cost', si.below_cost,
          'allocations', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
              'batch_id', ba.batch_id,
              'batch_code', b.batch_code,
              'quantity', ba.quantity,
              'unit_cost', ba.unit_cost
            ) ORDER BY b.received_at, b.id)
            FROM public.sale_batch_allocations ba
            JOIN public.inventory_batches b ON b.id = ba.batch_id
            WHERE ba.sale_item_id = si.id
          ), '[]'::JSONB)
        ) ELSE '{}'::JSONB END)
        ORDER BY si.line_no
      )
      FROM public.sale_items si WHERE si.sale_id = s.id
    ), '[]'::JSONB)
  ) INTO v_data
  FROM public.sales s
  JOIN public.profiles cp ON cp.user_id = s.cashier_user_id
  LEFT JOIN public.customers cu ON cu.id = s.customer_id
  WHERE s.id = p_sale_id;

  IF NOT v_is_manager THEN
    v_data := v_data - 'gross_profit';
  END IF;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 7. RPC sale_list: OWNER/ADMIN semua dengan filter; CASHIER hanya miliknya
--    pada sesi kas OPEN saat ini (parameter filter diabaikan), tanpa biaya.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sale_list(
  p_from DATE DEFAULT NULL,
  p_to DATE DEFAULT NULL,
  p_customer_id UUID DEFAULT NULL,
  p_cashier_user_id UUID DEFAULT NULL,
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_list';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_is_manager BOOLEAN;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sales', NULL, 'CASHIER',
    jsonb_build_object('limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'sales', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  v_is_manager := v_role IN ('OWNER', 'ADMIN');

  WITH filtered AS (
    SELECT s.*
    FROM public.sales s
    WHERE CASE WHEN v_is_manager THEN
      (p_from IS NULL OR (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE >= p_from)
      AND (p_to IS NULL OR (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE <= p_to)
      AND (p_customer_id IS NULL OR s.customer_id = p_customer_id)
      AND (p_cashier_user_id IS NULL OR s.cashier_user_id = p_cashier_user_id)
    ELSE
      s.cashier_user_id = v_actor
      AND EXISTS (
        SELECT 1 FROM public.cash_sessions cs
        WHERE cs.id = s.cash_session_id AND cs.status = 'OPEN'
      )
    END
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY sold_at DESC, id DESC
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(
        (jsonb_build_object(
          'sale_id', pg.id,
          'sale_number', pg.sale_number,
          'sold_at', pg.sold_at,
          'status', pg.status,
          'cashier_user_id', pg.cashier_user_id,
          'cashier_user_name', cp.full_name,
          'cash_session_id', pg.cash_session_id,
          'customer_id', pg.customer_id,
          'customer_name', cu.name,
          'total_exact', pg.total_exact,
          'rounding_amount', pg.rounding_amount,
          'total_final', pg.total_final,
          'has_discount', pg.has_discount,
          'has_below_cost', pg.has_below_cost
        ) || CASE WHEN v_is_manager THEN jsonb_build_object(
          'cogs_amount', (
            SELECT COALESCE(SUM(si.cogs_amount), 0)::BIGINT
            FROM public.sale_items si WHERE si.sale_id = pg.id
          ),
          'gross_profit', (
            SELECT COALESCE(SUM(si.line_net - si.cogs_amount), 0)::BIGINT
            FROM public.sale_items si WHERE si.sale_id = pg.id
          )
        ) ELSE '{}'::JSONB END)
        ORDER BY pg.sold_at DESC, pg.id DESC
      )
      FROM page pg
      JOIN public.profiles cp ON cp.user_id = pg.cashier_user_id
      LEFT JOIN public.customers cu ON cu.id = pg.customer_id
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 8. ACL: trigger & penomoran internal tanpa GRANT klien; 3 RPC publik.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_sales_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_sale_next_doc_number()
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.sale_create(JSONB, UUID, JSONB, JSONB, UUID, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_create(JSONB, UUID, JSONB, JSONB, UUID, UUID, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_get(UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_list(DATE, DATE, UUID, UUID, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_list(DATE, DATE, UUID, UUID, INTEGER, INTEGER) TO authenticated;
