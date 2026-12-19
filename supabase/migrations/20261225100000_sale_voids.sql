-- ============================================================================
-- 20261225100000_sale_voids.sql
-- Tahap 8b-1: pembatalan/koreksi penjualan (database + RPC saja, TANPA UI).
--
-- Migration ini TIDAK mengubah berkas migration lama. Perubahan objek lama
-- dilakukan lewat CREATE OR REPLACE / ALTER di sini:
--   - Tabel baru sale_voids (append-only, RLS ENABLE+FORCE, SELECT langsung
--     hanya OWNER/ADMIN, tanpa GRANT tulis).
--   - fn_sales_append_only: satu-satunya UPDATE yang diizinkan kini
--     sales.status POSTED -> VOIDED ketika GUC `app.sale_void` = 'on'; semua
--     kolom lain wajib identik. UPDATE lain, DELETE, dan TRUNCATE tetap
--     ditolak 42501. Trigger yang sama tetap melindungi sale_items,
--     sale_batch_allocations, sale_payments (tanpa jalur UPDATE).
--   - fn_stock_next_doc_number menerima prefiks VOID (format VOID-YYYYMM-NNN).
--   - sale_get & sale_list (tanda tangan sama): menampilkan status, void_number,
--     voided_at, void_reason, voided_by, voided_by_name; angka penjualan asli
--     tidak berubah.
--
-- Aturan pembatalan (hanya penjualan seluruhnya; transaksi asli tetap ada
-- dengan status VOIDED):
--   - Syarat: sales.status = 'POSTED'; belum ada sale_returns untuk sale itu;
--     bila ada piutang maka receivables.paid_total = 0; tanggal kalender WIB
--     sold_at sama dengan hari ini (WIB).
--   - Pelanggaran -> SAL02 dengan error.reason salah satu:
--     ALREADY_VOIDED, HAS_RETURNS, RECEIVABLE_PAID, NOT_SAME_DAY.
--   - Alasan wajib 3..500 karakter setelah btrim -> SAL04.
--   - KASIR hanya penjualan miliknya, wajib sesi kasir aktif
--     (p_cashier_session_id + p_epoch; SES02/SES03 sebagai {ok:false}), dan
--     wajib p_approval_id tindakan VOID_CORRECTION. OWNER/ADMIN boleh
--     penjualan apa pun tanpa approval.
--   - Subjek approval deterministik:
--       subject = {"op":"SALE_VOID","sale_id":"<uuid>"}
--       amount  = sales.total_final
--       consumed_by_ref = 'sale_void:' || void_id
--     Konsumsi approval + seluruh tulisan atomik dalam savepoint; kegagalan
--     mana pun tidak membakar approval dan tidak memajukan nomor VOID.
--
-- Efek pembatalan (satu transaksi):
--   - Stok tiap sale_batch_allocations kembali ke batch ASLI di Toko lewat
--     fn_stock_apply_movement('RETURN_IN', ..., reference_type='SALE_VOID',
--     reference_id=void_id) urut tetap (product_id, batch_id, id alokasi).
--   - Kas: cash_due dikembalikan lewat
--     fn_cash_movement_post(session,'REFUND_CASH',cash_due,'SALE_VOID',
--     void_id, ...). cash_due > 0 wajib sesi kas OPEN (CSH03) dan saldo
--     cukup (CSH02); cash_due = 0 tidak menyentuh laci/tidak wajib sesi.
--   - QRIS/transfer tidak menyentuh laci dan dicatat di non_cash_refund.
--   - Piutang dibatalkan dengan returned_total := original_amount lewat GUC
--     `app.receivable_return`; status mengikuti aturan 8a (PAID bila
--     paid_total + returned_total = original_amount).
--   - sales.status POSTED -> VOIDED hanya lewat GUC `app.sale_void`='on'.
--
-- Kode dipakai ulang: MD02, MD03, AUTH1/2/3, SES02/03, IDE01, APR01-04,
-- CSH02/03. Kode baru: SAL02 (syarat pembatalan), SAL04 (alasan tidak valid).
--
-- Utang teknis (V1): koreksi sebagian/revisi transaksi belum ada; refund
-- non-tunai hanya dicatat sebagai kewajiban pengembalian (tidak ada mutasi
-- kas/akun); jurnal & notifikasi tahap 9; uji konkurensi paralel nyata belum
-- ada (verifier menguji urutan berurutan).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Tabel sale_voids.
-- ---------------------------------------------------------------------------
CREATE TABLE public.sale_voids (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  void_number TEXT NOT NULL UNIQUE
    CHECK (void_number ~ '^VOID-[0-9]{6}-[0-9]{3,}$'),
  sale_id UUID NOT NULL UNIQUE REFERENCES public.sales(id) ON DELETE RESTRICT,
  voided_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  voided_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  cashier_session_id UUID REFERENCES public.cashier_sessions(id) ON DELETE RESTRICT,
  cash_session_id UUID REFERENCES public.cash_sessions(id) ON DELETE RESTRICT,
  reason TEXT NOT NULL CHECK (length(btrim(reason)) BETWEEN 3 AND 500),
  total_final BIGINT NOT NULL CHECK (total_final >= 0),
  cash_refund BIGINT NOT NULL CHECK (cash_refund >= 0),
  non_cash_refund BIGINT NOT NULL CHECK (non_cash_refund >= 0),
  credit_cancelled BIGINT NOT NULL CHECK (credit_cancelled >= 0),
  approval_id UUID REFERENCES public.approval_grants(id) ON DELETE RESTRICT,
  CONSTRAINT chk_sale_voids_refund_balance
    CHECK (cash_refund + non_cash_refund + credit_cancelled = total_final)
);

CREATE INDEX idx_sale_voids_voided_at ON public.sale_voids (voided_at DESC);

-- ---------------------------------------------------------------------------
-- 2. Append-only guard sale_voids.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_sale_voids_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'Data pembatalan penjualan bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;

CREATE TRIGGER trg_sale_voids_append_only
  BEFORE UPDATE OR DELETE ON public.sale_voids
  FOR EACH ROW EXECUTE FUNCTION public.fn_sale_voids_append_only();
CREATE TRIGGER trg_sale_voids_no_truncate
  BEFORE TRUNCATE ON public.sale_voids
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_sale_voids_append_only();

-- ---------------------------------------------------------------------------
-- 3. RLS ENABLE+FORCE; SELECT langsung hanya OWNER/ADMIN; tanpa GRANT tulis.
-- ---------------------------------------------------------------------------
ALTER TABLE public.sale_voids ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sale_voids FORCE ROW LEVEL SECURITY;

CREATE POLICY sale_voids_select_owner_admin ON public.sale_voids
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

REVOKE ALL ON TABLE public.sale_voids
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.sale_voids TO authenticated;

-- ---------------------------------------------------------------------------
-- 4. fn_sales_append_only: satu-satunya pengecualian UPDATE status
--    POSTED -> VOIDED pada tabel sales saat GUC app.sale_void = 'on',
--    dengan seluruh kolom lain wajib identik.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_sales_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF TG_OP = 'UPDATE'
     AND TG_TABLE_NAME = 'sales'
     AND current_setting('app.sale_void', true) = 'on'
     AND OLD.status = 'POSTED'
     AND NEW.status = 'VOIDED'
     AND (to_jsonb(NEW) - 'status') IS NOT DISTINCT FROM (to_jsonb(OLD) - 'status') THEN
    RETURN NEW;
  END IF;

  RAISE EXCEPTION 'Data penjualan bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;

-- ---------------------------------------------------------------------------
-- 5. Penomoran dokumen stok: izinkan prefiks VOID (VOID-YYYYMM-NNN).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_stock_next_doc_number(p_prefix text)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_prefix TEXT := upper(btrim(COALESCE(p_prefix, '')));
  v_period TEXT := to_char(clock_timestamp() AT TIME ZONE 'Asia/Jakarta', 'YYYYMM');
  v_value INTEGER;
BEGIN
  IF v_prefix NOT IN ('TRF', 'REQ', 'RET', 'VOID') THEN
    RAISE EXCEPTION 'Prefiks nomor dokumen tidak valid: %', p_prefix
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.stock_document_counters (prefix, period, last_value)
  VALUES (v_prefix, v_period, 1)
  ON CONFLICT (prefix, period)
  DO UPDATE SET last_value = public.stock_document_counters.last_value + 1
  RETURNING last_value INTO v_value;

  RETURN v_prefix || '-' || v_period || '-' || lpad(v_value::TEXT, 3, '0');
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. Fungsi internal hitung pembatalan (satu sumber untuk preview & void).
--    Tidak menulis apa pun kecuali audit DENIED lewat fn_stock_deny untuk
--    validasi bentuk/otorisasi. Pelanggaran syarat bisnis dikembalikan
--    sebagai data.violation_reason agar caller memutuskan SAL02.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_sale_void_calculate(
  p_sale_id UUID,
  p_actor UUID,
  p_role TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_void_calculate';
  v_sale public.sales%ROWTYPE;
  v_today DATE := (clock_timestamp() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_sold_date DATE;
  v_is_manager BOOLEAN := p_role IN ('OWNER', 'ADMIN');
  v_reason TEXT := NULL;
  v_rcv_paid BIGINT := 0;
  v_non_cash BIGINT;
BEGIN
  IF p_sale_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_voids', NULL, 'MD02',
      'sale_id wajib diisi.', NULL,
      jsonb_build_object('sale_id', p_sale_id)
    );
  END IF;

  SELECT * INTO v_sale FROM public.sales WHERE id = p_sale_id;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_voids', p_sale_id::TEXT, 'MD03',
      'Penjualan tidak ditemukan.', NULL,
      jsonb_build_object('sale_id', p_sale_id)
    );
  END IF;

  IF NOT v_is_manager AND v_sale.cashier_user_id IS DISTINCT FROM p_actor THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_voids', p_sale_id::TEXT, 'AUTH2',
      'Kasir hanya boleh membatalkan penjualan miliknya sendiri.', NULL,
      jsonb_build_object('sale_id', p_sale_id, 'role', p_role)
    );
  END IF;

  v_sold_date := (v_sale.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE;

  IF v_sale.status = 'VOIDED' THEN
    v_reason := 'ALREADY_VOIDED';
  ELSIF EXISTS (
    SELECT 1 FROM public.sale_returns WHERE sale_id = p_sale_id
  ) THEN
    v_reason := 'HAS_RETURNS';
  ELSE
    SELECT COALESCE(MAX(paid_total), 0) INTO v_rcv_paid
    FROM public.receivables WHERE sale_id = p_sale_id;

    IF v_rcv_paid > 0 THEN
      v_reason := 'RECEIVABLE_PAID';
    ELSIF v_sold_date IS DISTINCT FROM v_today THEN
      v_reason := 'NOT_SAME_DAY';
    END IF;
  END IF;

  v_non_cash := v_sale.qris_amount + v_sale.transfer_amount;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'sale_id', v_sale.id,
    'sale_number', v_sale.sale_number,
    'sold_at', v_sale.sold_at,
    'status', v_sale.status,
    'total_final', v_sale.total_final,
    'cash_refund', v_sale.cash_due,
    'non_cash_refund', jsonb_build_object(
      'qris', v_sale.qris_amount,
      'transfer', v_sale.transfer_amount
    ),
    'non_cash_refund_total', v_non_cash,
    'credit_cancelled', v_sale.credit_amount,
    'subject', jsonb_build_object(
      'op', 'SALE_VOID',
      'sale_id', v_sale.id
    ),
    'violation_reason', v_reason
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 7. sale_void_preview: baca-saja; syarat bisnis gagal -> SAL02 + reason,
--    selain itu tampilkan rincian pengembalian + status kas + approval.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sale_void_preview(
  p_sale_id UUID DEFAULT NULL,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_void_preview';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_calc JSONB;
  v_data JSONB;
  v_reason TEXT;
  v_cash_refund BIGINT;
  v_open_cash UUID;
  v_cash_open BOOLEAN := false;
  v_cash_ok BOOLEAN := false;
  v_can_reason TEXT := NULL;
  v_approvals JSONB := '[]'::JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sale_voids', p_sale_id::TEXT, 'CASHIER',
    jsonb_build_object('sale_id', p_sale_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_calc := public.fn_sale_void_calculate(p_sale_id, v_actor, v_role);
  IF v_calc->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_calc;
  END IF;
  v_data := v_calc -> 'data';
  v_reason := v_data ->> 'violation_reason';

  IF v_reason IS NOT NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_voids', p_sale_id::TEXT, 'SAL02',
      'Penjualan tidak dapat dibatalkan.',
      NULL,
      jsonb_build_object('sale_id', p_sale_id, 'reason', v_reason)
    );
  END IF;

  v_cash_refund := (v_data ->> 'cash_refund')::BIGINT;

  SELECT id INTO v_open_cash
  FROM public.cash_sessions
  WHERE status = 'OPEN'
  ORDER BY opened_at, id
  LIMIT 1;
  v_cash_open := v_open_cash IS NOT NULL;

  IF v_cash_refund > 0 THEN
    IF v_cash_open THEN
      v_cash_ok := public.fn_cash_session_balance(v_open_cash) >= v_cash_refund;
      IF NOT v_cash_ok THEN
        v_can_reason := 'CSH02';
      END IF;
    ELSE
      v_cash_ok := false;
      v_can_reason := 'CSH03';
    END IF;
  ELSE
    v_cash_ok := true;
  END IF;

  IF v_role = 'CASHIER' THEN
    v_approvals := jsonb_build_array(jsonb_build_object(
      'action', 'VOID_CORRECTION',
      'subject', v_data -> 'subject',
      'amount', (v_data ->> 'total_final')::BIGINT
    ));
  END IF;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'sale_id', (v_data ->> 'sale_id')::UUID,
    'sale_number', v_data ->> 'sale_number',
    'sold_at', v_data -> 'sold_at',
    'status', v_data ->> 'status',
    'total_final', (v_data ->> 'total_final')::BIGINT,
    'cash_refund', v_cash_refund,
    'non_cash_refund', v_data -> 'non_cash_refund',
    'non_cash_refund_total', (v_data ->> 'non_cash_refund_total')::BIGINT,
    'credit_cancelled', (v_data ->> 'credit_cancelled')::BIGINT,
    'cash_session_open', v_cash_open,
    'cash_available_ok', v_cash_ok,
    'approvals_required', v_approvals,
    'can_void', v_cash_ok,
    'reason', v_can_reason
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 8. sale_void: pembatalan penjualan; idempoten; approval atomik.
--    Urutan: authorize -> idempotensi -> validasi bentuk -> kunci baris ->
--    hitung ulang server -> cek kas -> [savepoint: konsumsi approval kasir,
--    nomor VOID, tulis sale_voids, stok RETURN_IN, piutang, kas REFUND_CASH,
--    status VOIDED, audit] -> complete idempotensi.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sale_void(
  p_sale_id UUID DEFAULT NULL,
  p_reason TEXT DEFAULT NULL,
  p_approval_id UUID DEFAULT NULL,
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
  v_action CONSTANT TEXT := 'sale_void';
  v_scope CONSTANT TEXT := 'sale_void';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_is_manager BOOLEAN;
  v_reason TEXT := NULLIF(btrim(COALESCE(p_reason, '')), '');
  v_calc JSONB;
  v_data JSONB;
  v_sale public.sales%ROWTYPE;
  v_cash_session public.cash_sessions%ROWTYPE;
  v_reason_code TEXT;
  v_void_id UUID;
  v_void_number TEXT;
  v_voided_at TIMESTAMPTZ;
  v_total_final BIGINT;
  v_cash_refund BIGINT;
  v_non_cash_qris BIGINT;
  v_non_cash_transfer BIGINT;
  v_non_cash_total BIGINT;
  v_credit_cancelled BIGINT;
  v_store_id UUID;
  v_alloc RECORD;
  v_mv JSONB;
  v_post JSONB;
  v_consume JSONB;
  v_fail JSONB;
  v_approval_used UUID := NULL;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sale_voids', p_sale_id::TEXT, 'CASHIER',
    jsonb_build_object(
      'sale_id', p_sale_id,
      'has_approval', p_approval_id IS NOT NULL
    )
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_voids', p_sale_id::TEXT, 'MD02',
      'idempotency_key wajib diisi.', NULL,
      jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_is_manager := v_role IN ('OWNER', 'ADMIN');

  v_request_hash := md5(jsonb_build_object(
    'sale_id', p_sale_id,
    'reason', v_reason,
    'approval_id', p_approval_id,
    'cashier_session_id', p_cashier_session_id,
    'epoch', p_epoch
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(
    v_scope, p_idempotency_key, v_request_hash
  );
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  IF p_sale_id IS NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'sale_voids', NULL, 'MD02',
      'sale_id wajib diisi.', NULL,
      jsonb_build_object('sale_id', p_sale_id)
    );
    PERFORM public.api_idempotency_complete(
      v_scope, p_idempotency_key, 400, v_denial
    );
    RETURN v_denial;
  END IF;

  IF v_reason IS NULL OR length(v_reason) < 3 OR length(v_reason) > 500 THEN
    v_denial := public.fn_stock_deny(
      v_action, 'sale_voids', p_sale_id::TEXT, 'SAL04',
      'Alasan pembatalan wajib diisi minimal 3 karakter dan maksimal 500 karakter.',
      NULL, jsonb_build_object('sale_id', p_sale_id)
    );
    PERFORM public.api_idempotency_complete(
      v_scope, p_idempotency_key, 400, v_denial
    );
    RETURN v_denial;
  END IF;

  IF v_is_manager AND p_approval_id IS NOT NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'sale_voids', p_sale_id::TEXT, 'MD02',
      'Persetujuan tidak diperlukan untuk pembatalan oleh pemilik atau admin.',
      NULL, jsonb_build_object('approval_id', p_approval_id)
    );
    PERFORM public.api_idempotency_complete(
      v_scope, p_idempotency_key, 400, v_denial
    );
    RETURN v_denial;
  END IF;

  -- Kunci penjualan, baris, alokasi batch, dan piutang terkait.
  SELECT * INTO v_sale FROM public.sales WHERE id = p_sale_id FOR UPDATE;
  IF FOUND THEN
    PERFORM 1 FROM public.sale_items
      WHERE sale_id = p_sale_id ORDER BY id FOR UPDATE;
    PERFORM 1 FROM public.sale_batch_allocations ba
      JOIN public.sale_items si ON si.id = ba.sale_item_id
      WHERE si.sale_id = p_sale_id
      ORDER BY si.product_id, ba.batch_id, ba.id
      FOR UPDATE OF ba;
    PERFORM 1 FROM public.receivables
      WHERE sale_id = p_sale_id FOR UPDATE;
  END IF;

  -- Validasi + hitung ulang di server (sumber yang sama dengan preview).
  v_calc := public.fn_sale_void_calculate(p_sale_id, v_actor, v_role);
  IF v_calc->>'ok' IS DISTINCT FROM 'true' THEN
    PERFORM public.api_idempotency_complete(
      v_scope, p_idempotency_key, 400, v_calc
    );
    RETURN v_calc;
  END IF;
  v_data := v_calc -> 'data';
  v_reason_code := v_data ->> 'violation_reason';

  IF v_reason_code IS NOT NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'sale_voids', p_sale_id::TEXT, 'SAL02',
      'Penjualan tidak dapat dibatalkan.',
      NULL,
      jsonb_build_object('sale_id', p_sale_id, 'reason', v_reason_code)
    );
    PERFORM public.api_idempotency_complete(
      v_scope, p_idempotency_key, 400, v_denial
    );
    RETURN v_denial;
  END IF;

  v_total_final := (v_data ->> 'total_final')::BIGINT;
  v_cash_refund := (v_data ->> 'cash_refund')::BIGINT;
  v_non_cash_qris := (v_data #>> '{non_cash_refund,qris}')::BIGINT;
  v_non_cash_transfer := (v_data #>> '{non_cash_refund,transfer}')::BIGINT;
  v_non_cash_total := (v_data ->> 'non_cash_refund_total')::BIGINT;
  v_credit_cancelled := (v_data ->> 'credit_cancelled')::BIGINT;

  -- Cek kas sebelum savepoint. cash_due = 0 tidak menyentuh kas.
  IF v_cash_refund > 0 THEN
    SELECT * INTO v_cash_session FROM public.cash_sessions
    WHERE status = 'OPEN'
    ORDER BY opened_at, id
    LIMIT 1
    FOR UPDATE;
    IF NOT FOUND THEN
      v_denial := public.fn_stock_deny(
        v_action, 'sale_voids', p_sale_id::TEXT, 'CSH03',
        'Buka kas terlebih dahulu.', NULL,
        jsonb_build_object('sale_id', p_sale_id, 'cash_refund', v_cash_refund)
      );
      PERFORM public.api_idempotency_complete(
        v_scope, p_idempotency_key, 400, v_denial
      );
      RETURN v_denial;
    END IF;
    IF public.fn_cash_session_balance(v_cash_session.id) < v_cash_refund THEN
      v_denial := public.fn_stock_deny(
        v_action, 'sale_voids', p_sale_id::TEXT, 'CSH02',
        'Saldo kas laci tidak cukup.', NULL,
        jsonb_build_object('sale_id', p_sale_id, 'cash_refund', v_cash_refund)
      );
      PERFORM public.api_idempotency_complete(
        v_scope, p_idempotency_key, 400, v_denial
      );
      RETURN v_denial;
    END IF;
  END IF;

  v_void_id := gen_random_uuid();

  -- Savepoint: konsumsi approval + seluruh tulisan. Kegagalan sentinel P0001
  -- me-rollback sub-blok; approval, nomor VOID, stok, piutang, kas, status,
  -- dan audit tidak tertulis sebagian.
  BEGIN
    IF v_role = 'CASHIER' THEN
      v_consume := public.fn_approval_consume(
        p_approval_id, 'VOID_CORRECTION', v_data -> 'subject', v_total_final,
        'sale_void:' || v_void_id::TEXT
      );
      IF v_consume->>'ok' IS DISTINCT FROM 'true' THEN
        v_fail := v_consume;
        RAISE EXCEPTION 'sale void approval failed' USING ERRCODE = 'P0001';
      END IF;
      v_approval_used := p_approval_id;
    END IF;

    v_void_number := public.fn_stock_next_doc_number('VOID');
    v_voided_at := clock_timestamp();

    SELECT id INTO v_store_id FROM public.stock_locations WHERE code = 'STORE';
    IF v_store_id IS NULL THEN
      v_fail := public.fn_foundation_result_deny(
        'MD03', 'Lokasi toko tidak ditemukan.', jsonb_build_object('code', 'STORE')
      );
      RAISE EXCEPTION 'sale void store missing' USING ERRCODE = 'P0001';
    END IF;

    INSERT INTO public.sale_voids (
      id, void_number, sale_id, voided_at, voided_by,
      cashier_session_id, cash_session_id, reason,
      total_final, cash_refund, non_cash_refund, credit_cancelled,
      approval_id
    ) VALUES (
      v_void_id, v_void_number, p_sale_id, v_voided_at, v_actor,
      CASE WHEN v_role = 'CASHIER' THEN p_cashier_session_id ELSE NULL END,
      CASE WHEN v_cash_refund > 0 THEN v_cash_session.id ELSE NULL END,
      v_reason, v_total_final, v_cash_refund, v_non_cash_total,
      v_credit_cancelled, v_approval_used
    );

    -- Kembalikan stok ke batch ASLI di Toko, urut tetap (product_id, batch_id).
    FOR v_alloc IN
      SELECT si.product_id, ba.batch_id, ba.quantity
      FROM public.sale_batch_allocations ba
      JOIN public.sale_items si ON si.id = ba.sale_item_id
      WHERE si.sale_id = p_sale_id
      ORDER BY si.product_id, ba.batch_id, ba.id
    LOOP
      v_mv := public.fn_stock_apply_movement(
        v_alloc.batch_id, v_store_id, 'RETURN_IN', v_alloc.quantity,
        'SALE_VOID', v_void_id::TEXT, v_reason
      );
      IF v_mv->>'ok' IS DISTINCT FROM 'true' THEN
        v_fail := v_mv;
        RAISE EXCEPTION 'sale void stock apply failed' USING ERRCODE = 'P0001';
      END IF;
    END LOOP;

    -- Batalkan piutang: returned_total := original_amount lewat GUC 8a.
    IF v_credit_cancelled > 0 THEN
      PERFORM set_config('app.receivable_return', 'on', true);
      UPDATE public.receivables
      SET returned_total = original_amount,
          status = CASE
            WHEN paid_total + original_amount = original_amount THEN 'PAID'
            ELSE 'OPEN'
          END
      WHERE sale_id = p_sale_id;
      IF NOT FOUND THEN
        PERFORM set_config('app.receivable_return', 'off', true);
        v_fail := public.fn_foundation_result_deny(
          'MD03', 'Piutang penjualan tidak ditemukan.',
          jsonb_build_object('sale_id', p_sale_id)
        );
        RAISE EXCEPTION 'sale void receivable missing' USING ERRCODE = 'P0001';
      END IF;
      PERFORM set_config('app.receivable_return', 'off', true);
    END IF;

    -- Refund kas hanya bila cash_due > 0.
    IF v_cash_refund > 0 THEN
      v_post := public.fn_cash_movement_post(
        v_cash_session.id, 'REFUND_CASH', v_cash_refund,
        'SALE_VOID', v_void_id::TEXT, NULL, v_reason, v_approval_used
      );
      IF v_post->>'ok' IS DISTINCT FROM 'true' THEN
        v_fail := v_post;
        RAISE EXCEPTION 'sale void cash post failed' USING ERRCODE = 'P0001';
      END IF;
    END IF;

    -- Ubah status penjualan hanya lewat GUC app.sale_void = 'on'.
    PERFORM set_config('app.sale_void', 'on', true);
    UPDATE public.sales SET status = 'VOIDED' WHERE id = p_sale_id;
    IF NOT FOUND THEN
      PERFORM set_config('app.sale_void', 'off', true);
      v_fail := public.fn_foundation_result_deny(
        'MD03', 'Penjualan tidak ditemukan.',
        jsonb_build_object('sale_id', p_sale_id)
      );
      RAISE EXCEPTION 'sale void sale missing' USING ERRCODE = 'P0001';
    END IF;
    PERFORM set_config('app.sale_void', 'off', true);

    PERFORM public.fn_stock_audit_write(
      'SALE_VOID', 'sale_voids', v_void_id::TEXT, 'SUCCESS',
      NULL,
      jsonb_build_object(
        'void_id', v_void_id,
        'void_number', v_void_number,
        'sale_id', p_sale_id,
        'sale_number', v_data ->> 'sale_number',
        'total_final', v_total_final,
        'reason', v_reason,
        'cash_refund', v_cash_refund,
        'non_cash_refund', v_non_cash_total,
        'credit_cancelled', v_credit_cancelled,
        'has_approval', v_approval_used IS NOT NULL
      ),
      v_reason,
      jsonb_build_object('void_number', v_void_number)
    );
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    PERFORM public.api_idempotency_complete(
      v_scope, p_idempotency_key, 400, v_fail
    );
    RETURN v_fail;
  END;

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'void_id', v_void_id,
    'void_number', v_void_number,
    'sale_id', p_sale_id,
    'sale_number', v_data ->> 'sale_number',
    'voided_at', v_voided_at,
    'voided_by', v_actor,
    'reason', v_reason,
    'total_final', v_total_final,
    'cash_refund', v_cash_refund,
    'non_cash_refund', v_non_cash_total,
    'non_cash_refund_qris', v_non_cash_qris,
    'non_cash_refund_transfer', v_non_cash_transfer,
    'credit_cancelled', v_credit_cancelled,
    'cash_session_id', CASE WHEN v_cash_refund > 0
      THEN v_cash_session.id ELSE NULL END,
    'has_approval', v_approval_used IS NOT NULL
  ));

  PERFORM public.api_idempotency_complete(
    v_scope, p_idempotency_key, 200, v_result
  );
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 9. sale_void_get & sale_void_list: OWNER/ADMIN semua; KASIR hanya
--    penjualan miliknya dalam 7 hari. Tanpa data biaya/HPP untuk semua peran.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sale_void_get(
  p_void_id UUID DEFAULT NULL,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_void_get';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_is_manager BOOLEAN := v_role IN ('OWNER', 'ADMIN');
  v_today DATE := (clock_timestamp() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_void public.sale_voids%ROWTYPE;
  v_sale public.sales%ROWTYPE;
  v_voided_by_name TEXT;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sale_voids', p_void_id::TEXT, 'CASHIER',
    jsonb_build_object('void_id', p_void_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_void_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_voids', NULL, 'MD02',
      'void_id wajib diisi.', NULL, jsonb_build_object('void_id', p_void_id)
    );
  END IF;

  SELECT * INTO v_void FROM public.sale_voids WHERE id = p_void_id;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_voids', p_void_id::TEXT, 'MD03',
      'Pembatalan penjualan tidak ditemukan.', NULL,
      jsonb_build_object('void_id', p_void_id)
    );
  END IF;

  SELECT * INTO v_sale FROM public.sales WHERE id = v_void.sale_id;
  IF NOT v_is_manager THEN
    IF v_sale.cashier_user_id IS DISTINCT FROM v_actor
       OR (v_sale.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE < v_today - 6 THEN
      RETURN public.fn_stock_deny(
        v_action, 'sale_voids', p_void_id::TEXT, 'AUTH2',
        'Kasir hanya boleh melihat pembatalan penjualannya sendiri dalam 7 hari terakhir.',
        NULL, jsonb_build_object('void_id', p_void_id, 'role', v_role)
      );
    END IF;
  END IF;

  SELECT full_name INTO v_voided_by_name
  FROM public.profiles WHERE user_id = v_void.voided_by;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'void_id', v_void.id,
    'void_number', v_void.void_number,
    'sale_id', v_void.sale_id,
    'sale_number', v_sale.sale_number,
    'sold_at', v_sale.sold_at,
    'voided_at', v_void.voided_at,
    'voided_by', v_void.voided_by,
    'voided_by_name', v_voided_by_name,
    'reason', v_void.reason,
    'total_final', v_void.total_final,
    'cash_refund', v_void.cash_refund,
    'non_cash_refund', v_void.non_cash_refund,
    'non_cash_refund_qris', v_sale.qris_amount,
    'non_cash_refund_transfer', v_sale.transfer_amount,
    'credit_cancelled', v_void.credit_cancelled,
    'cash_session_id', v_void.cash_session_id,
    'has_approval', v_void.approval_id IS NOT NULL
  ));
END;
$$;

CREATE OR REPLACE FUNCTION public.sale_void_list(
  p_sale_id UUID DEFAULT NULL,
  p_from DATE DEFAULT NULL,
  p_to DATE DEFAULT NULL,
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_void_list';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_is_manager BOOLEAN := v_role IN ('OWNER', 'ADMIN');
  v_today DATE := (clock_timestamp() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sale_voids', NULL, 'CASHIER',
    jsonb_build_object('sale_id', p_sale_id, 'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_voids', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.', NULL,
      jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  WITH filtered AS (
    SELECT sv.*, s.sale_number, s.cashier_user_id, s.sold_at,
           pr.full_name AS voided_by_name
    FROM public.sale_voids sv
    JOIN public.sales s ON s.id = sv.sale_id
    JOIN public.profiles pr ON pr.user_id = sv.voided_by
    WHERE (p_sale_id IS NULL OR sv.sale_id = p_sale_id)
      AND (p_from IS NULL
           OR (sv.voided_at AT TIME ZONE 'Asia/Jakarta')::DATE >= p_from)
      AND (p_to IS NULL
           OR (sv.voided_at AT TIME ZONE 'Asia/Jakarta')::DATE <= p_to)
      AND (v_is_manager
           OR (s.cashier_user_id = v_actor
               AND (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE >= v_today - 6))
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY voided_at DESC, id DESC
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(j || jsonb_build_object(
        'non_cash_refund_qris', s.qris_amount,
        'non_cash_refund_transfer', s.transfer_amount
      ))
      FROM page pg
      JOIN public.sales s ON s.id = pg.sale_id
      CROSS JOIN LATERAL (
        SELECT jsonb_build_object(
          'void_id', pg.id,
          'void_number', pg.void_number,
          'sale_id', pg.sale_id,
          'sale_number', pg.sale_number,
          'voided_at', pg.voided_at,
          'voided_by', pg.voided_by,
          'voided_by_name', pg.voided_by_name,
          'reason', pg.reason,
          'total_final', pg.total_final,
          'cash_refund', pg.cash_refund,
          'non_cash_refund', pg.non_cash_refund,
          'credit_cancelled', pg.credit_cancelled,
          'cash_session_id', pg.cash_session_id,
          'has_approval', pg.approval_id IS NOT NULL
        ) AS j
      ) x
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 10. sale_get (CREATE OR REPLACE, tanda tangan sama): tambah status,
--     void_number, voided_at, void_reason, voided_by, voided_by_name.
--     Angka penjualan asli tidak diubah.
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
    'void_number', sv.void_number,
    'voided_at', sv.voided_at,
    'void_reason', sv.reason,
    'voided_by', sv.voided_by,
    'voided_by_name', vp.full_name,
    'receivable_id', r.id,
    'receivable_remaining', CASE WHEN r.id IS NULL THEN NULL
      ELSE r.original_amount - r.paid_total - r.returned_total END,
    'receivable_status', r.status,
    'return_status', CASE
      WHEN NOT EXISTS (
        SELECT 1 FROM public.sale_returns sr WHERE sr.sale_id = s.id
      ) THEN 'NONE'
      WHEN NOT EXISTS (
        SELECT 1 FROM public.sale_items si2
        WHERE si2.sale_id = s.id
          AND si2.quantity > COALESCE((
            SELECT SUM(sri.quantity) FROM public.sale_return_items sri
            WHERE sri.sale_item_id = si2.id
          ), 0)
      ) THEN 'FULL'
      ELSE 'PARTIAL'
    END,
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
          'returned_quantity', COALESCE((
            SELECT SUM(sri.quantity) FROM public.sale_return_items sri
            WHERE sri.sale_item_id = si.id
          ), 0),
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
  LEFT JOIN public.sale_voids sv ON sv.sale_id = s.id
  LEFT JOIN public.profiles vp ON vp.user_id = sv.voided_by
  WHERE s.id = p_sale_id;

  IF NOT v_is_manager THEN
    v_data := v_data - 'gross_profit';
  END IF;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 11. sale_list (CREATE OR REPLACE, tanda tangan sama): tambah status,
--     void_number, voided_at, void_reason, voided_by, voided_by_name.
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
    SELECT s.*,
           sv.id AS void_id,
           sv.void_number,
           sv.voided_at,
           sv.reason AS void_reason,
           sv.voided_by,
           vp.full_name AS voided_by_name
    FROM public.sales s
    LEFT JOIN public.sale_voids sv ON sv.sale_id = s.id
    LEFT JOIN public.profiles vp ON vp.user_id = sv.voided_by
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
          'void_number', pg.void_number,
          'voided_at', pg.voided_at,
          'void_reason', pg.void_reason,
          'voided_by', pg.voided_by,
          'voided_by_name', pg.voided_by_name,
          'receivable_remaining', (
            SELECT r.original_amount - r.paid_total - r.returned_total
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
-- 12. ACL: fungsi internal tanpa GRANT klien; RPC publik ke authenticated.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_sale_voids_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_sale_void_calculate(UUID, UUID, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_sales_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_next_doc_number(TEXT)
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.sale_void_preview(UUID, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_void_preview(UUID, UUID, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_void(UUID, TEXT, UUID, UUID, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_void(UUID, TEXT, UUID, UUID, UUID, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_void_get(UUID, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_void_get(UUID, UUID, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_void_list(
  UUID, DATE, DATE, INTEGER, INTEGER, UUID, BIGINT
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_void_list(
  UUID, DATE, DATE, INTEGER, INTEGER, UUID, BIGINT
) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_get(UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_list(DATE, DATE, UUID, UUID, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_list(DATE, DATE, UUID, UUID, INTEGER, INTEGER) TO authenticated;
