-- ============================================================================
-- 20261223100000_receivables.sql
-- Tahap 7d: penjualan kredit dan pembayaran piutang pelanggan (database + RPC,
-- TANPA UI).
--
-- Migration ini TIDAK mengubah berkas migration lama. Perubahan pada objek
-- lama dilakukan lewat CREATE OR REPLACE / ALTER di sini:
--   - sales.credit_amount + CHECK keseimbangan baru (cash_due + qris +
--     transfer + credit = total_final); baris lama otomatis 0 dan tetap sah.
--   - sale_payments.method menerima 'CREDIT' (satu baris CREDIT untuk bagian
--     kredit sehingga SUM(sale_payments) = total_final tetap berlaku).
--   - sale_preview / sale_create mendukung kunci `credit` di p_payment TANPA
--     mengubah fn_sale_calculate (7c-1): credit dijumlahkan ke sisi non-tunai
--     sebelum menghitung, lalu dipisahkan kembali di blok payment hasil.
--   - sale_get / sale_list: kasir melihat penjualan miliknya dalam 7 hari
--     terakhir (Asia/Jakarta) menggantikan aturan "sesi kas OPEN" 7c-2;
--     OWNER/ADMIN tidak berubah. Kasir tetap tanpa data biaya/laba.
--
-- Tabel baru:
--   - receivables: satu baris per penjualan kredit; saldo = original - paid.
--     paid_total/status hanya berubah lewat GUC lokal `app.receivable_pay`
--     (pola `app.purchase_pay` 6a/6b); selain itu append-only, DELETE ditolak.
--   - receivable_payments: baris pembayaran per piutang; satu pembayaran yang
--     melunasi beberapa piutang memakai payment_group_id + payment_number sama.
--     Penomoran RCP-YYYYMM-NNN lewat stock_document_counters (prefix RCP).
--
-- RPC baru:
--   - receivable_summary_list: saldo piutang per pelanggan (semua peran aktif).
--   - receivable_customer_get: saldo + daftar piutang + riwayat pembayaran.
--   - receivable_payment_record: pembayaran bertahap (CASH/TRANSFER), alokasi
--     tertua dulu dengan kunci urut tetap, persetujuan RECEIVABLE_PAYMENT untuk
--     kasir dikonsumsi di dalam savepoint bersama seluruh tulisan.
--
-- Kode baru: RCV01 tidak ada piutang terbuka; RCV02 pembayaran melebihi saldo.
-- Pembayaran piutang bukan omzet: tidak menulis sales/sale_items, tidak
-- mengubah HPP/laba; hanya receivables.paid_total dan baris pembayaran baru.
-- Gaya meniru 6a/6b/7b/7c: RLS ENABLE+FORCE, SELECT langsung hanya OWNER/ADMIN,
-- tanpa GRANT tulis, REVOKE ALL lalu GRANT EXECUTE ke authenticated hanya RPC,
-- SECURITY DEFINER `search_path = public, pg_temp`, hasil {ok:true,data} /
-- {ok:false,code,message,error}, idempotensi api_idempotency_reserve/complete.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Perubahan skema sales / sale_payments.
-- ---------------------------------------------------------------------------
ALTER TABLE public.sales
  ADD COLUMN credit_amount BIGINT NOT NULL DEFAULT 0
  CHECK (credit_amount >= 0);

-- Ganti CHECK keseimbangan lama (nama otomatis sales_check3) dengan versi
-- yang menyertakan credit_amount. Dicari dari katalog agar tidak bergantung
-- pada nama otomatis PostgreSQL.
DO $drop_balance$
DECLARE
  v_name TEXT;
BEGIN
  SELECT c.conname INTO v_name
  FROM pg_constraint c
  WHERE c.conrelid = 'public.sales'::REGCLASS
    AND c.contype = 'c'
    AND pg_get_constraintdef(c.oid) LIKE '%cash_due%qris_amount%transfer_amount%total_final%';
  IF v_name IS NOT NULL THEN
    EXECUTE format('ALTER TABLE public.sales DROP CONSTRAINT %I', v_name);
  END IF;
END;
$drop_balance$;

ALTER TABLE public.sales
  ADD CONSTRAINT chk_sales_payment_balance
  CHECK (cash_due + qris_amount + transfer_amount + credit_amount = total_final);

-- sale_payments.method: tambah CREDIT. Cari CHECK method dari katalog.
DO $drop_method$
DECLARE
  v_name TEXT;
BEGIN
  SELECT c.conname INTO v_name
  FROM pg_constraint c
  WHERE c.conrelid = 'public.sale_payments'::REGCLASS
    AND c.contype = 'c'
    AND pg_get_constraintdef(c.oid) LIKE '%method%QRIS%TRANSFER%';
  IF v_name IS NOT NULL THEN
    EXECUTE format('ALTER TABLE public.sale_payments DROP CONSTRAINT %I', v_name);
  END IF;
END;
$drop_method$;

ALTER TABLE public.sale_payments
  ADD CONSTRAINT chk_sale_payments_method
  CHECK (method IN ('CASH', 'QRIS', 'TRANSFER', 'CREDIT'));

-- ---------------------------------------------------------------------------
-- 2. Tabel receivables: satu baris per penjualan kredit.
-- ---------------------------------------------------------------------------
CREATE TABLE public.receivables (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sale_id UUID NOT NULL UNIQUE REFERENCES public.sales(id) ON DELETE RESTRICT,
  customer_id UUID NOT NULL REFERENCES public.customers(id) ON DELETE RESTRICT,
  original_amount BIGINT NOT NULL CHECK (original_amount > 0),
  paid_total BIGINT NOT NULL DEFAULT 0
    CHECK (paid_total >= 0 AND paid_total <= original_amount),
  status TEXT NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN', 'PAID')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  CONSTRAINT chk_receivables_status CHECK (
    (paid_total < original_amount AND status = 'OPEN')
    OR (paid_total = original_amount AND status = 'PAID')
  )
);

CREATE INDEX idx_receivables_customer
  ON public.receivables (customer_id, created_at, id);
CREATE INDEX idx_receivables_status ON public.receivables (status);
CREATE INDEX idx_receivables_sale ON public.receivables (sale_id);
CREATE INDEX idx_receivables_created_by ON public.receivables (created_by);

-- ---------------------------------------------------------------------------
-- 3. Tabel receivable_payments: riwayat pembayaran piutang (append-only).
-- ---------------------------------------------------------------------------
CREATE TABLE public.receivable_payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  payment_group_id UUID NOT NULL,
  payment_number TEXT NOT NULL
    CHECK (payment_number ~ '^RCP-[0-9]{6}-[0-9]{3,}$'),
  receivable_id UUID NOT NULL REFERENCES public.receivables(id) ON DELETE RESTRICT,
  customer_id UUID NOT NULL REFERENCES public.customers(id) ON DELETE RESTRICT,
  amount BIGINT NOT NULL CHECK (amount > 0),
  method TEXT NOT NULL CHECK (method IN ('CASH', 'TRANSFER')),
  paid_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  received_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  approval_id UUID REFERENCES public.approval_grants(id) ON DELETE RESTRICT,
  cash_session_id UUID REFERENCES public.cash_sessions(id) ON DELETE RESTRICT,
  note TEXT CHECK (note IS NULL OR length(note) <= 500)
);

CREATE INDEX idx_receivable_payments_group
  ON public.receivable_payments (payment_group_id);
CREATE INDEX idx_receivable_payments_receivable
  ON public.receivable_payments (receivable_id);
CREATE INDEX idx_receivable_payments_customer
  ON public.receivable_payments (customer_id, paid_at DESC);
CREATE INDEX idx_receivable_payments_cash_session
  ON public.receivable_payments (cash_session_id)
  WHERE cash_session_id IS NOT NULL;
CREATE INDEX idx_receivable_payments_approval
  ON public.receivable_payments (approval_id)
  WHERE approval_id IS NOT NULL;
CREATE INDEX idx_receivable_payments_received_by
  ON public.receivable_payments (received_by);

-- ---------------------------------------------------------------------------
-- 4. Trigger guard: receivables hanya paid_total/status lewat GUC; sisanya
--    append-only. receivable_payments sepenuhnya append-only.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_receivables_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_expected TEXT;
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'receivables bersifat append-only: DELETE tidak diizinkan'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.sale_id IS DISTINCT FROM OLD.sale_id
     OR NEW.customer_id IS DISTINCT FROM OLD.customer_id
     OR NEW.original_amount IS DISTINCT FROM OLD.original_amount
     OR NEW.created_at IS DISTINCT FROM OLD.created_at
     OR NEW.created_by IS DISTINCT FROM OLD.created_by THEN
    RAISE EXCEPTION 'Piutang bersifat append-only: kolom selain pembayaran tidak dapat diubah.'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.paid_total IS DISTINCT FROM OLD.paid_total
     OR NEW.status IS DISTINCT FROM OLD.status THEN
    IF current_setting('app.receivable_pay', true) IS DISTINCT FROM 'on' THEN
      RAISE EXCEPTION 'paid_total/status piutang hanya boleh diubah lewat fungsi pembayaran internal.'
        USING ERRCODE = '42501';
    END IF;

    IF NEW.paid_total < 0 OR NEW.paid_total > NEW.original_amount THEN
      RAISE EXCEPTION 'paid_total di luar rentang 0..original_amount'
        USING ERRCODE = '23514';
    END IF;

    v_expected := CASE
      WHEN NEW.paid_total = NEW.original_amount THEN 'PAID'
      ELSE 'OPEN'
    END;
    IF NEW.status <> v_expected THEN
      RAISE EXCEPTION 'status piutang tidak konsisten dengan paid_total/original_amount.'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;
CREATE TRIGGER trg_receivables_guard
  BEFORE UPDATE OR DELETE ON public.receivables
  FOR EACH ROW EXECUTE FUNCTION public.fn_receivables_guard();

CREATE OR REPLACE FUNCTION public.fn_receivable_payments_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'Data pembayaran piutang bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;
CREATE TRIGGER trg_receivable_payments_append_only
  BEFORE UPDATE OR DELETE ON public.receivable_payments
  FOR EACH ROW EXECUTE FUNCTION public.fn_receivable_payments_append_only();
CREATE TRIGGER trg_receivable_payments_no_truncate
  BEFORE TRUNCATE ON public.receivable_payments
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_receivable_payments_append_only();
CREATE TRIGGER trg_receivables_no_truncate
  BEFORE TRUNCATE ON public.receivables
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_receivables_guard();

-- ---------------------------------------------------------------------------
-- 5. Penomoran RCP-YYYYMM-NNN (pola PUR/SAL).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_receivable_next_doc_number()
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
  VALUES ('RCP', v_period, 1)
  ON CONFLICT (prefix, period)
  DO UPDATE SET last_value = public.stock_document_counters.last_value + 1
  RETURNING last_value INTO v_value;

  RETURN 'RCP-' || v_period || '-' || lpad(v_value::TEXT, 3, '0');
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. RLS ENABLE+FORCE; SELECT langsung hanya OWNER/ADMIN; tanpa GRANT tulis.
-- ---------------------------------------------------------------------------
ALTER TABLE public.receivables ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.receivables FORCE ROW LEVEL SECURITY;
ALTER TABLE public.receivable_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.receivable_payments FORCE ROW LEVEL SECURITY;

CREATE POLICY receivables_select_owner_admin ON public.receivables
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));
CREATE POLICY receivable_payments_select_owner_admin ON public.receivable_payments
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

REVOKE ALL ON TABLE public.receivables
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.receivable_payments
  FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE public.receivables TO authenticated;
GRANT SELECT ON TABLE public.receivable_payments TO authenticated;

-- ---------------------------------------------------------------------------
-- 7. sale_preview (CREATE OR REPLACE, tanda tangan sama): dukung `credit`.
--    fn_sale_calculate TIDAK diubah. Credit dijumlahkan ke sisi non-tunai
--    (transfer) saat menghitung, lalu dipisahkan kembali di blok payment.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sale_preview(
  p_lines JSONB DEFAULT NULL,
  p_customer_id UUID DEFAULT NULL,
  p_payment JSONB DEFAULT NULL,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_preview';
  v_denial JSONB;
  v_calc JSONB;
  v_data JSONB;
  v_payment JSONB;
  v_pay JSONB;
  v_credit BIGINT := 0;
  v_transfer BIGINT;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'products', NULL, 'CASHIER',
    jsonb_build_object(
      'line_count', CASE WHEN jsonb_typeof(p_lines) = 'array'
        THEN jsonb_array_length(p_lines) ELSE NULL END,
      'customer_id', p_customer_id,
      'has_payment', p_payment IS NOT NULL
    )
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_payment IS NOT NULL THEN
    IF jsonb_typeof(p_payment) <> 'object' THEN
      RETURN public.fn_stock_deny(
        v_action, 'products', NULL, 'MD02',
        'Pembayaran wajib berupa objek JSON.',
        NULL, jsonb_build_object('payment_type', jsonb_typeof(p_payment))
      );
    END IF;
    IF p_payment ? 'credit' THEN
      IF jsonb_typeof(p_payment -> 'credit') <> 'number'
         OR (p_payment ->> 'credit') !~ '^[0-9]{1,18}$' THEN
        RETURN public.fn_stock_deny(
          v_action, 'products', NULL, 'MD02',
          'credit harus bilangan bulat Rupiah >= 0.',
          NULL, jsonb_build_object('credit', p_payment ->> 'credit')
        );
      END IF;
      v_credit := (p_payment ->> 'credit')::BIGINT;
    END IF;
    IF v_credit > 0 AND p_customer_id IS NULL THEN
      RETURN public.fn_stock_deny(
        v_action, 'products', NULL, 'MD02',
        'Penjualan kredit hanya untuk pelanggan terdaftar.',
        NULL, jsonb_build_object('credit', v_credit)
      );
    END IF;
  END IF;

  v_payment := p_payment;
  IF v_payment IS NOT NULL THEN
    v_payment := v_payment - 'credit';
    IF v_credit > 0 THEN
      v_payment := v_payment || jsonb_build_object(
        'transfer', COALESCE((v_payment ->> 'transfer')::BIGINT, 0) + v_credit
      );
    END IF;
  END IF;

  v_calc := public.fn_sale_calculate(p_lines, p_customer_id, v_payment);
  IF v_calc->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_calc;
  END IF;

  v_data := v_calc -> 'data';
  v_data := v_data - 'internal';

  IF v_credit > 0 THEN
    v_pay := v_data -> 'payment';
    v_transfer := COALESCE((v_pay ->> 'transfer')::BIGINT, 0) - v_credit;
    v_data := v_data || jsonb_build_object(
      'payment', (v_pay - 'transfer') || jsonb_build_object(
        'transfer', v_transfer,
        'credit', v_credit
      )
    );
  END IF;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 8. sale_create (CREATE OR REPLACE, tanda tangan sama): dukung `credit`.
--    Urutan keras 7c-2 dipertahankan persis: authorize -> validasi bentuk
--    kasir -> idempotensi -> sesi kas OPEN (CSH03) -> fn_sale_calculate
--    (SAL01) -> kelengkapan approval (APR01/MD02) -> kunci stok FIFO urut
--    product_id + HPP nyata (STK02/SAL03) -> [savepoint: konsumsi approval,
--    nomor dokumen, tulis sales/items/alokasi/payments/receivables, potong
--    stok, kas SALE_CASH, audit] -> complete idempotensi.
--    Bagian kredit tidak menyentuh kas laci dan tidak dibulatkan bila tidak
--    ada uang tunai (aritmetika fn_sale_calculate apa adanya).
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
  v_payment JSONB;
  v_credit BIGINT := 0;
  v_transfer BIGINT;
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

  IF jsonb_typeof(p_payment) <> 'object' THEN
    RETURN public.fn_stock_deny(
      v_action, 'sales', NULL, 'MD02',
      'Pembayaran wajib berupa objek JSON.',
      NULL, jsonb_build_object('payment_type', jsonb_typeof(p_payment))
    );
  END IF;

  IF p_payment ? 'credit' THEN
    IF jsonb_typeof(p_payment -> 'credit') <> 'number'
       OR (p_payment ->> 'credit') !~ '^[0-9]{1,18}$' THEN
      RETURN public.fn_stock_deny(
        v_action, 'sales', NULL, 'MD02',
        'credit harus bilangan bulat Rupiah >= 0.',
        NULL, jsonb_build_object('credit', p_payment ->> 'credit')
      );
    END IF;
    v_credit := (p_payment ->> 'credit')::BIGINT;
  END IF;

  IF v_credit > 0 AND p_customer_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'sales', NULL, 'MD02',
      'Penjualan kredit hanya untuk pelanggan terdaftar.',
      NULL, jsonb_build_object('credit', v_credit)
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

  -- Hitung ulang di server: credit dijumlahkan ke sisi non-tunai.
  v_payment := p_payment - 'credit';
  IF v_credit > 0 THEN
    v_payment := v_payment || jsonb_build_object(
      'transfer', COALESCE((v_payment ->> 'transfer')::BIGINT, 0) + v_credit
    );
  END IF;

  v_calc := public.fn_sale_calculate(p_lines, p_customer_id, v_payment);
  IF v_calc->>'ok' IS DISTINCT FROM 'true' THEN
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_calc);
    RETURN v_calc;
  END IF;
  v_data := v_calc -> 'data';
  v_pay := v_data -> 'payment';
  IF v_credit > 0 THEN
    v_transfer := COALESCE((v_pay ->> 'transfer')::BIGINT, 0) - v_credit;
    v_pay := (v_pay - 'transfer') || jsonb_build_object(
      'transfer', v_transfer,
      'credit', v_credit
    );
  END IF;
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
      qris_amount, transfer_amount, credit_amount, has_discount, has_below_cost,
      discount_approval_id, below_cost_approval_id
    ) VALUES (
      v_sale_id, v_sale_number, v_sold_at, 'POSTED', v_actor,
      CASE WHEN v_role = 'CASHIER' THEN p_cashier_session_id ELSE NULL END,
      v_cash_session.id, p_customer_id,
      (v_data ->> 'subtotal')::BIGINT, (v_data ->> 'discount_total')::BIGINT,
      (v_data ->> 'total_exact')::BIGINT, (v_pay ->> 'rounding')::BIGINT,
      (v_pay ->> 'total_final')::BIGINT, (v_pay ->> 'cash_received')::BIGINT,
      (v_pay ->> 'cash_due')::BIGINT, (v_pay ->> 'change')::BIGINT,
      (v_pay ->> 'qris')::BIGINT, (v_pay ->> 'transfer')::BIGINT, v_credit,
      v_req_discount IS NOT NULL, v_req_below IS NOT NULL,
      CASE WHEN v_req_discount IS NOT NULL THEN v_discount_appr ELSE NULL END,
      CASE WHEN v_req_below IS NOT NULL THEN v_below_appr ELSE NULL END
    );

    IF v_credit > 0 THEN
      INSERT INTO public.receivables (sale_id, customer_id, original_amount, created_by)
      VALUES (v_sale_id, p_customer_id, v_credit, v_actor);
    END IF;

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
    IF v_credit > 0 THEN
      INSERT INTO public.sale_payments (sale_id, method, amount)
      VALUES (v_sale_id, 'CREDIT', v_credit);
      v_methods := v_methods || jsonb_build_array('CREDIT');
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
        'credit_amount', v_credit,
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
    'credit_amount', v_credit,
    'lines', v_result_lines,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 9. sale_get (CREATE OR REPLACE): credit_amount + sisa piutang; kasir
--    melihat penjualan miliknya dalam 7 hari terakhir (Asia/Jakarta).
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
       OR (v_sale.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE
          < (now() AT TIME ZONE 'Asia/Jakarta')::DATE - 6 THEN
      RETURN public.fn_stock_deny(
        v_action, 'sales', p_sale_id::TEXT, 'AUTH2',
        'Kasir hanya boleh melihat penjualannya sendiri dalam 7 hari terakhir.',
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
    'credit_amount', s.credit_amount,
    'receivable_id', r.id,
    'receivable_remaining', CASE WHEN r.id IS NULL THEN NULL
      ELSE r.original_amount - r.paid_total END,
    'receivable_status', r.status,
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
  LEFT JOIN public.receivables r ON r.sale_id = s.id
  WHERE s.id = p_sale_id;

  IF NOT v_is_manager THEN
    v_data := v_data - 'gross_profit';
  END IF;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 10. sale_list (CREATE OR REPLACE): credit_amount + sisa piutang; kasir
--     melihat penjualan miliknya dalam 7 hari terakhir (filter diabaikan).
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
      AND (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE
          >= (now() AT TIME ZONE 'Asia/Jakarta')::DATE - 6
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
          'credit_amount', pg.credit_amount,
          'receivable_remaining', (
            SELECT r.original_amount - r.paid_total
            FROM public.receivables r WHERE r.sale_id = pg.id
          ),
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
-- 11. RPC receivable_summary_list: saldo piutang per pelanggan.
--     totals = seluruh piutang terbuka (tanpa filter pencarian).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.receivable_summary_list(
  p_search TEXT DEFAULT NULL,
  p_only_outstanding BOOLEAN DEFAULT true,
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'receivable_summary_list';
  v_denial JSONB;
  v_search TEXT := NULLIF(btrim(p_search), '');
  v_phone_search TEXT;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'receivables', NULL, 'CASHIER',
    jsonb_build_object('search', p_search, 'only_outstanding', p_only_outstanding,
      'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'receivables', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  IF v_search IS NOT NULL THEN
    v_search := replace(replace(replace(v_search, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_');
    v_phone_search := regexp_replace(COALESCE(p_search, ''), '[[:space:]().-]', '', 'g');
    IF left(v_phone_search, 3) = '+62' THEN
      v_phone_search := '0' || substring(v_phone_search FROM 4);
    ELSIF left(v_phone_search, 2) = '62' THEN
      v_phone_search := '0' || substring(v_phone_search FROM 3);
    END IF;
  END IF;

  WITH per_customer AS (
    SELECT
      c.id AS customer_id,
      c.name AS customer_name,
      c.phone AS customer_phone,
      COALESCE(SUM(r.original_amount - r.paid_total), 0)::BIGINT AS outstanding,
      count(r.id) FILTER (WHERE r.paid_total < r.original_amount) AS open_count,
      MIN(r.created_at) FILTER (WHERE r.paid_total < r.original_amount) AS oldest_open_at
    FROM public.customers c
    LEFT JOIN public.receivables r
      ON r.customer_id = c.id AND r.paid_total < r.original_amount
    WHERE v_search IS NULL
       OR c.name ILIKE '%' || v_search || '%' ESCAPE E'\\'
       OR c.phone ILIKE '%' || v_search || '%' ESCAPE E'\\'
       OR c.phone_normalized ILIKE '%' || v_phone_search || '%' ESCAPE E'\\'
    GROUP BY c.id, c.name, c.phone
  ),
  filtered AS (
    SELECT * FROM per_customer
    WHERE COALESCE(p_only_outstanding, true) = false OR outstanding > 0
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY outstanding DESC, customer_name, customer_id
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'customer_id', pg.customer_id,
        'customer_name', pg.customer_name,
        'customer_phone', pg.customer_phone,
        'outstanding', pg.outstanding,
        'open_receivable_count', pg.open_count,
        'oldest_open_date', CASE WHEN pg.oldest_open_at IS NULL THEN NULL
          ELSE (pg.oldest_open_at AT TIME ZONE 'Asia/Jakarta')::DATE END
      ) ORDER BY pg.outstanding DESC, pg.customer_name, pg.customer_id)
      FROM page pg
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'totals', (
      SELECT jsonb_build_object(
        'total_outstanding', COALESCE(SUM(original_amount - paid_total), 0)::BIGINT,
        'open_receivable_count', count(*) FILTER (WHERE paid_total < original_amount)
      )
      FROM public.receivables
    ),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 12. RPC receivable_customer_get: saldo + daftar piutang + riwayat bayar.
--     Tanpa data biaya/laba untuk semua peran.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.receivable_customer_get(
  p_customer_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'receivable_customer_get';
  v_denial JSONB;
  v_customer public.customers%ROWTYPE;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'receivables', p_customer_id::TEXT, 'CASHIER',
    jsonb_build_object('customer_id', p_customer_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_customer_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'receivables', NULL, 'MD02',
      'customer_id wajib diisi.',
      NULL, jsonb_build_object('customer_id', p_customer_id)
    );
  END IF;

  SELECT * INTO v_customer FROM public.customers WHERE id = p_customer_id;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'MD03',
      'Pelanggan tidak ditemukan.',
      NULL, jsonb_build_object('customer_id', p_customer_id)
    );
  END IF;

  SELECT jsonb_build_object(
    'customer_id', v_customer.id,
    'customer_name', v_customer.name,
    'customer_phone', v_customer.phone,
    'customer_category', v_customer.category,
    'customer_is_active', v_customer.is_active,
    'outstanding', COALESCE((
      SELECT SUM(r.original_amount - r.paid_total)::BIGINT
      FROM public.receivables r
      WHERE r.customer_id = v_customer.id AND r.paid_total < r.original_amount
    ), 0),
    'open_receivable_count', (
      SELECT count(*) FROM public.receivables r
      WHERE r.customer_id = v_customer.id AND r.paid_total < r.original_amount
    ),
    'receivables', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'receivable_id', r.id,
        'sale_id', r.sale_id,
        'sale_number', s.sale_number,
        'sold_at', s.sold_at,
        'created_at', r.created_at,
        'original_amount', r.original_amount,
        'paid_total', r.paid_total,
        'remaining', r.original_amount - r.paid_total,
        'status', r.status
      ) ORDER BY r.created_at, r.id)
      FROM public.receivables r
      JOIN public.sales s ON s.id = r.sale_id
      WHERE r.customer_id = v_customer.id
    ), '[]'::JSONB),
    'payments', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'payment_id', rp.id,
        'payment_group_id', rp.payment_group_id,
        'payment_number', rp.payment_number,
        'receivable_id', rp.receivable_id,
        'sale_number', s.sale_number,
        'amount', rp.amount,
        'method', rp.method,
        'paid_at', rp.paid_at,
        'note', rp.note,
        'received_by_name', pr.full_name
      ) ORDER BY rp.paid_at DESC, rp.id DESC)
      FROM (
        SELECT * FROM public.receivable_payments
        WHERE customer_id = v_customer.id
        ORDER BY paid_at DESC, id DESC
        LIMIT 50
      ) rp
      JOIN public.receivables r ON r.id = rp.receivable_id
      JOIN public.sales s ON s.id = r.sale_id
      JOIN public.profiles pr ON pr.user_id = rp.received_by
    ), '[]'::JSONB)
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 13. RPC receivable_payment_record: pembayaran piutang bertahap.
--     Urutan: authorize -> validasi bentuk kasir -> idempotensi -> validasi
--     amount/method/pelanggan -> kunci piutang urut (created_at, id) + saldo
--     (RCV01/RCV02) -> CASH wajib sesi kas OPEN (CSH03) -> [savepoint: konsumsi
--     persetujuan RECEIVABLE_PAYMENT untuk kasir, nomor RCP, alokasi tertua
--     dulu, tulis pembayaran + paid_total lewat GUC, kas RECEIVABLE_CASH, audit]
--     -> complete idempotensi. Kegagalan apa pun tidak membakar persetujuan.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.receivable_payment_record(
  p_customer_id UUID DEFAULT NULL,
  p_amount BIGINT DEFAULT NULL,
  p_method TEXT DEFAULT NULL,
  p_approval_id UUID DEFAULT NULL,
  p_note TEXT DEFAULT NULL,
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
  v_action CONSTANT TEXT := 'receivable_payment_record';
  v_scope CONSTANT TEXT := 'receivable_payment_record';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_method TEXT := upper(btrim(COALESCE(p_method, '')));
  v_note TEXT := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_cash_session public.cash_sessions%ROWTYPE;
  v_row RECORD;
  v_total_outstanding BIGINT := 0;
  v_left BIGINT;
  v_pay BIGINT;
  v_new_paid BIGINT;
  v_new_status TEXT;
  v_group_id UUID := gen_random_uuid();
  v_payment_number TEXT;
  v_paid_at TIMESTAMPTZ;
  v_payment_id UUID;
  v_allocations JSONB := '[]'::JSONB;
  v_touched INTEGER := 0;
  v_subject JSONB;
  v_consume JSONB;
  v_post JSONB;
  v_fail JSONB;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'receivables', p_customer_id::TEXT, 'CASHIER',
    jsonb_build_object('customer_id', p_customer_id, 'amount', p_amount,
      'method', p_method, 'has_approval', p_approval_id IS NOT NULL)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_request_hash := md5(jsonb_build_object(
    'customer_id', p_customer_id,
    'amount', p_amount,
    'method', v_method,
    'note', v_note,
    'approval_id', p_approval_id,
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

  IF p_customer_id IS NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', NULL, 'MD02',
      'customer_id wajib diisi.', NULL, jsonb_build_object('customer_id', p_customer_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF p_amount IS NULL OR p_amount <= 0 THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'MD02',
      'Jumlah pembayaran harus bilangan bulat Rupiah lebih dari 0.',
      NULL, jsonb_build_object('amount', p_amount)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_method NOT IN ('CASH', 'TRANSFER') THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'MD02',
      'Metode pembayaran harus CASH atau TRANSFER.',
      NULL, jsonb_build_object('method', p_method)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_note IS NOT NULL AND length(v_note) > 500 THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'MD02',
      'Catatan maksimal 500 karakter.',
      NULL, jsonb_build_object('note_length', length(v_note))
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.customers WHERE id = p_customer_id) THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'MD03',
      'Pelanggan tidak ditemukan.', NULL, jsonb_build_object('customer_id', p_customer_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_role IN ('OWNER', 'ADMIN') AND p_approval_id IS NOT NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'MD02',
      'Persetujuan tidak diperlukan untuk pembayaran oleh pemilik atau admin.',
      NULL, jsonb_build_object('approval_id', p_approval_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  -- Kunci semua piutang terbuka pelanggan dalam urutan tetap (tertua dulu).
  FOR v_row IN
    SELECT id, original_amount, paid_total
    FROM public.receivables
    WHERE customer_id = p_customer_id AND paid_total < original_amount
    ORDER BY created_at, id
    FOR UPDATE
  LOOP
    v_total_outstanding := v_total_outstanding + (v_row.original_amount - v_row.paid_total);
  END LOOP;

  IF v_total_outstanding = 0 THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'RCV01',
      'Tidak ada piutang terbuka untuk pelanggan ini.',
      NULL, jsonb_build_object('customer_id', p_customer_id, 'total_outstanding', 0)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF p_amount > v_total_outstanding THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'RCV02',
      'Pembayaran melebihi saldo piutang pelanggan.',
      NULL, jsonb_build_object(
        'customer_id', p_customer_id, 'amount', p_amount,
        'total_outstanding', v_total_outstanding
      )
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  -- Tunai wajib sesi kas OPEN (CSH03) sebelum persetujuan dikonsumsi.
  IF v_method = 'CASH' THEN
    SELECT * INTO v_cash_session FROM public.cash_sessions
    WHERE status = 'OPEN'
    ORDER BY opened_at, id
    LIMIT 1
    FOR UPDATE;
    IF NOT FOUND THEN
      v_denial := public.fn_stock_deny(
        v_action, 'receivables', p_customer_id::TEXT, 'CSH03',
        'Buka kas terlebih dahulu.',
        NULL, jsonb_build_object()
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
  END IF;

  IF v_role = 'CASHIER' AND p_approval_id IS NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'APR01',
      'Persetujuan tidak ditemukan.',
      NULL, jsonb_build_object('action', 'RECEIVABLE_PAYMENT')
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  v_subject := jsonb_build_object(
    'op', 'RECEIVABLE_PAYMENT',
    'customer_id', p_customer_id,
    'method', v_method
  );

  -- ================================================================
  -- Savepoint: konsumsi persetujuan + seluruh tulisan. Kegagalan
  -- sentinel P0001 me-rollback sub-blok (persetujuan tidak terbakar).
  -- ================================================================
  BEGIN
    IF v_role = 'CASHIER' THEN
      v_consume := public.fn_approval_consume(
        p_approval_id, 'RECEIVABLE_PAYMENT', v_subject, p_amount,
        'receivable:' || v_group_id::TEXT
      );
      IF v_consume->>'ok' IS DISTINCT FROM 'true' THEN
        v_fail := v_consume;
        RAISE EXCEPTION 'receivable approval failed' USING ERRCODE = 'P0001';
      END IF;
    END IF;

    v_payment_number := public.fn_receivable_next_doc_number();
    v_paid_at := clock_timestamp();
    v_left := p_amount;

    FOR v_row IN
      SELECT id, sale_id, original_amount, paid_total
      FROM public.receivables
      WHERE customer_id = p_customer_id AND paid_total < original_amount
      ORDER BY created_at, id
      FOR UPDATE
    LOOP
      EXIT WHEN v_left <= 0;

      v_pay := LEAST(v_row.original_amount - v_row.paid_total, v_left);
      v_new_paid := v_row.paid_total + v_pay;
      v_new_status := CASE WHEN v_new_paid >= v_row.original_amount THEN 'PAID' ELSE 'OPEN' END;

      INSERT INTO public.receivable_payments (
        payment_group_id, payment_number, receivable_id, customer_id, amount,
        method, paid_at, received_by, approval_id, cash_session_id, note
      ) VALUES (
        v_group_id, v_payment_number, v_row.id, p_customer_id, v_pay,
        v_method, v_paid_at, v_actor,
        CASE WHEN v_role = 'CASHIER' THEN p_approval_id ELSE NULL END,
        CASE WHEN v_method = 'CASH' THEN v_cash_session.id ELSE NULL END,
        v_note
      ) RETURNING id INTO v_payment_id;

      PERFORM set_config('app.receivable_pay', 'on', true);
      UPDATE public.receivables
      SET paid_total = v_new_paid, status = v_new_status
      WHERE id = v_row.id;
      PERFORM set_config('app.receivable_pay', 'off', true);

      v_allocations := v_allocations || jsonb_build_array(jsonb_build_object(
        'payment_id', v_payment_id,
        'receivable_id', v_row.id,
        'sale_id', v_row.sale_id,
        'amount', v_pay,
        'paid_total', v_new_paid,
        'remaining', v_row.original_amount - v_new_paid,
        'status', v_new_status
      ));
      v_touched := v_touched + 1;
      v_left := v_left - v_pay;
    END LOOP;

    IF v_method = 'CASH' THEN
      v_post := public.fn_cash_movement_post(
        v_cash_session.id, 'RECEIVABLE_CASH', p_amount,
        'RECEIVABLE_PAYMENT', v_group_id::TEXT, NULL, v_note,
        CASE WHEN v_role = 'CASHIER' THEN p_approval_id ELSE NULL END
      );
      IF v_post->>'ok' IS DISTINCT FROM 'true' THEN
        v_fail := v_post;
        RAISE EXCEPTION 'receivable cash post failed' USING ERRCODE = 'P0001';
      END IF;
    END IF;

    PERFORM public.fn_stock_audit_write(
      'RECEIVABLE_PAYMENT', 'receivables', p_customer_id::TEXT, 'SUCCESS',
      NULL,
      jsonb_build_object(
        'payment_group_id', v_group_id,
        'payment_number', v_payment_number,
        'customer_id', p_customer_id,
        'amount', p_amount,
        'method', v_method,
        'receivable_count', v_touched,
        'total_outstanding_before', v_total_outstanding,
        'remaining_total_after', v_total_outstanding - p_amount
      ),
      v_note
    );
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_fail);
    RETURN v_fail;
  END;

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'payment_group_id', v_group_id,
    'payment_number', v_payment_number,
    'customer_id', p_customer_id,
    'amount', p_amount,
    'method', v_method,
    'paid_at', v_paid_at,
    'note', v_note,
    'allocations', v_allocations,
    'receivable_count', v_touched,
    'total_outstanding_before', v_total_outstanding,
    'remaining_total_after', v_total_outstanding - p_amount,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 14. ACL: fungsi internal tanpa GRANT klien; RPC publik ke authenticated.
--     (CREATE OR REPLACE mempertahankan ACL RPC lama; ditegaskan ulang.)
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_receivables_guard()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_receivable_payments_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_receivable_next_doc_number()
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.sale_preview(JSONB, UUID, JSONB, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_preview(JSONB, UUID, JSONB, UUID, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_create(JSONB, UUID, JSONB, JSONB, UUID, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_create(JSONB, UUID, JSONB, JSONB, UUID, UUID, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_get(UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_list(DATE, DATE, UUID, UUID, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_list(DATE, DATE, UUID, UUID, INTEGER, INTEGER) TO authenticated;

REVOKE ALL ON FUNCTION public.receivable_summary_list(TEXT, BOOLEAN, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.receivable_summary_list(TEXT, BOOLEAN, INTEGER, INTEGER) TO authenticated;

REVOKE ALL ON FUNCTION public.receivable_customer_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.receivable_customer_get(UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.receivable_payment_record(UUID, BIGINT, TEXT, UUID, TEXT, UUID, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.receivable_payment_record(UUID, BIGINT, TEXT, UUID, TEXT, UUID, UUID, BIGINT) TO authenticated;
