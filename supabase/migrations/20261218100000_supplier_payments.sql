-- ============================================================================
-- 20261218100000_supplier_payments.sql
-- Tahap 6b: pembayaran utang supplier + daftar utang (database + RPC, tanpa UI).
--
-- Migration ini TIDAK mengubah migration 6a. Tambahan skema hanya:
--   - supplier_payments.payment_group_id (mengelompokkan satu pembayaran yang
--     dialokasikan ke beberapa pembelian; baris lama tetap NULL, trigger
--     append-only tidak menghalangi DDL ALTER).
--   - Indeks payment_group_id dan indeks parsial purchases untuk utang terbuka.
-- Lima RPC baru meniru gaya 6a/5a/5c persis (authorize/deny/audit, parser,
-- idempotensi, SECURITY DEFINER `search_path = public, pg_temp`,
-- REVOKE ALL lalu GRANT EXECUTE ke authenticated). Pembaruan
-- paid_total/payment_status memakai jalur GUC internal 6a
-- (`app.purchase_pay='on'` lokal transaksi) tanpa melemahkan guard.
-- Pembayaran mengurangi utang dan kas pada tahap jurnal/kas (Tahap 7/9);
-- di sini hanya dokumen pembayaran. Tidak ada jatuh tempo yang disimpan
-- (utang teknis; lihat LAPORAN_AKHIR). Koreksi pembayaran = Tahap 8.
-- ============================================================================

ALTER TABLE public.supplier_payments
  ADD COLUMN IF NOT EXISTS payment_group_id UUID;

CREATE INDEX IF NOT EXISTS idx_supplier_payments_group
  ON public.supplier_payments (payment_group_id)
  WHERE payment_group_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_purchases_supplier_open
  ON public.purchases (supplier_id, payment_status)
  WHERE payment_status <> 'PAID';

-- ---------------------------------------------------------------------------
-- 1. RPC supplier_payment_record (ADMIN): bayar satu pembelian.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.supplier_payment_record(
  p_purchase_id UUID DEFAULT NULL,
  p_amount BIGINT DEFAULT NULL,
  p_method TEXT DEFAULT NULL,
  p_note TEXT DEFAULT NULL,
  p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'supplier_payment_record';
  v_scope CONSTANT TEXT := 'supplier_payment_record';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID;
  v_method TEXT := upper(btrim(COALESCE(p_method, '')));
  v_note TEXT := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_purchase public.purchases%ROWTYPE;
  v_remaining BIGINT;
  v_new_paid BIGINT;
  v_new_status TEXT;
  v_payment_id UUID;
  v_paid_at TIMESTAMPTZ;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'purchases', p_purchase_id::TEXT, 'ADMIN',
    jsonb_build_object('purchase_id', p_purchase_id, 'amount', p_amount, 'method', p_method)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_purchase_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'purchase_id wajib diisi.', NULL, jsonb_build_object('purchase_id', p_purchase_id)
    );
  END IF;

  IF p_amount IS NULL OR p_amount <= 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD02',
      'Jumlah bayar harus bilangan bulat Rupiah lebih dari 0.',
      NULL, jsonb_build_object('amount', p_amount)
    );
  END IF;

  IF v_method NOT IN ('CASH', 'TRANSFER') THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD02',
      'Metode pembayaran harus CASH atau TRANSFER.',
      NULL, jsonb_build_object('method', p_method)
    );
  END IF;

  IF v_note IS NOT NULL AND length(v_note) > 500 THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD02',
      'Catatan maksimal 500 karakter.',
      NULL, jsonb_build_object('note_length', length(v_note))
    );
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_request_hash := md5(jsonb_build_object(
    'purchase_id', p_purchase_id, 'amount', p_amount, 'method', v_method, 'note', v_note
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  v_actor := auth.uid();

  SELECT * INTO v_purchase FROM public.purchases WHERE id = p_purchase_id FOR UPDATE;
  IF NOT FOUND THEN
    v_denial := public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD03',
      'Pembelian tidak ditemukan.', NULL, jsonb_build_object('purchase_id', p_purchase_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_purchase.supplier_id IS NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD02',
      'Pembelian supplier sementara tidak memiliki utang.',
      to_jsonb(v_purchase), jsonb_build_object('purchase_id', p_purchase_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  v_remaining := v_purchase.total - v_purchase.paid_total;
  IF v_remaining <= 0 THEN
    v_denial := public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD02',
      'Pembelian sudah lunas.',
      to_jsonb(v_purchase),
      jsonb_build_object('purchase_id', p_purchase_id, 'remaining', v_remaining)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF p_amount > v_remaining THEN
    v_denial := public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD02',
      'Jumlah bayar melebihi sisa utang pembelian.',
      NULL,
      jsonb_build_object(
        'purchase_id', p_purchase_id, 'amount', p_amount, 'remaining', v_remaining
      )
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  INSERT INTO public.supplier_payments (purchase_id, amount, method, paid_at, note, created_by)
  VALUES (p_purchase_id, p_amount, v_method, clock_timestamp(), v_note, v_actor)
  RETURNING id, paid_at INTO v_payment_id, v_paid_at;

  v_new_paid := v_purchase.paid_total + p_amount;
  v_new_status := CASE
    WHEN v_new_paid = 0 AND v_purchase.total > 0 THEN 'UNPAID'
    WHEN v_new_paid < v_purchase.total THEN 'PARTIAL'
    ELSE 'PAID'
  END;

  PERFORM set_config('app.purchase_pay', 'on', true);
  UPDATE public.purchases
  SET paid_total = v_new_paid, payment_status = v_new_status
  WHERE id = p_purchase_id;
  PERFORM set_config('app.purchase_pay', 'off', true);

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'payment_id', v_payment_id,
    'purchase_id', p_purchase_id,
    'doc_number', v_purchase.doc_number,
    'amount', p_amount,
    'method', v_method,
    'paid_at', v_paid_at,
    'note', v_note,
    'paid_total', v_new_paid,
    'remaining', v_purchase.total - v_new_paid,
    'payment_status', v_new_status,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.fn_stock_audit_write(
    v_action, 'purchases', p_purchase_id::TEXT, 'SUCCESS',
    jsonb_build_object('paid_total', v_purchase.paid_total, 'payment_status', v_purchase.payment_status),
    jsonb_build_object('paid_total', v_new_paid, 'payment_status', v_new_status, 'payment_id', v_payment_id),
    v_note
  );

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 2. RPC supplier_payment_allocate (ADMIN): bayar utang supplier sekaligus,
--    alokasi otomatis tertua dulu, satu payment_group_id untuk semua baris.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.supplier_payment_allocate(
  p_supplier_id UUID DEFAULT NULL,
  p_amount BIGINT DEFAULT NULL,
  p_method TEXT DEFAULT NULL,
  p_note TEXT DEFAULT NULL,
  p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'supplier_payment_allocate';
  v_scope CONSTANT TEXT := 'supplier_payment_allocate';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID;
  v_method TEXT := upper(btrim(COALESCE(p_method, '')));
  v_note TEXT := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_row RECORD;
  v_total_outstanding BIGINT := 0;
  v_left BIGINT;
  v_pay BIGINT;
  v_new_paid BIGINT;
  v_new_status TEXT;
  v_payment_id UUID;
  v_group_id UUID := gen_random_uuid();
  v_allocations JSONB := '[]'::JSONB;
  v_touched INTEGER := 0;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'suppliers', p_supplier_id::TEXT, 'ADMIN',
    jsonb_build_object('supplier_id', p_supplier_id, 'amount', p_amount, 'method', p_method)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_supplier_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', NULL, 'MD02',
      'supplier_id wajib diisi.', NULL, jsonb_build_object('supplier_id', p_supplier_id)
    );
  END IF;

  IF p_amount IS NULL OR p_amount <= 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD02',
      'Jumlah bayar harus bilangan bulat Rupiah lebih dari 0.',
      NULL, jsonb_build_object('amount', p_amount)
    );
  END IF;

  IF v_method NOT IN ('CASH', 'TRANSFER') THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD02',
      'Metode pembayaran harus CASH atau TRANSFER.',
      NULL, jsonb_build_object('method', p_method)
    );
  END IF;

  IF v_note IS NOT NULL AND length(v_note) > 500 THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD02',
      'Catatan maksimal 500 karakter.',
      NULL, jsonb_build_object('note_length', length(v_note))
    );
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_request_hash := md5(jsonb_build_object(
    'supplier_id', p_supplier_id, 'amount', p_amount, 'method', v_method, 'note', v_note
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  v_actor := auth.uid();

  IF NOT EXISTS (SELECT 1 FROM public.suppliers WHERE id = p_supplier_id) THEN
    v_denial := public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD03',
      'Supplier tidak ditemukan.', NULL, jsonb_build_object('supplier_id', p_supplier_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  -- Kunci semua pembelian berutang dalam urutan tetap (tertua dulu) untuk
  -- mencegah deadlock dan menghitung total utang secara konsisten.
  PERFORM set_config('app.purchase_pay', 'on', true);

  FOR v_row IN
    SELECT id, doc_number, purchase_date, total, paid_total
    FROM public.purchases
    WHERE supplier_id = p_supplier_id AND total > paid_total
    ORDER BY purchase_date, created_at, id
    FOR UPDATE
  LOOP
    v_total_outstanding := v_total_outstanding + (v_row.total - v_row.paid_total);
  END LOOP;
  -- Catatan: loop di atas hanya menghitung; alokasi dilakukan pada loop kedua
  -- dengan urutan kunci yang sama di dalam transaksi yang sama.

  IF v_total_outstanding = 0 THEN
    PERFORM set_config('app.purchase_pay', 'off', true);
    v_denial := public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD02',
      'Supplier tidak memiliki utang.',
      NULL, jsonb_build_object('supplier_id', p_supplier_id, 'total_outstanding', 0)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF p_amount > v_total_outstanding THEN
    PERFORM set_config('app.purchase_pay', 'off', true);
    v_denial := public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD02',
      'Jumlah bayar melebihi total utang supplier.',
      NULL,
      jsonb_build_object(
        'supplier_id', p_supplier_id, 'amount', p_amount,
        'total_outstanding', v_total_outstanding
      )
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  v_left := p_amount;

  FOR v_row IN
    SELECT id, doc_number, purchase_date, total, paid_total
    FROM public.purchases
    WHERE supplier_id = p_supplier_id AND total > paid_total
    ORDER BY purchase_date, created_at, id
    FOR UPDATE
  LOOP
    EXIT WHEN v_left <= 0;

    v_pay := LEAST(v_row.total - v_row.paid_total, v_left);
    v_new_paid := v_row.paid_total + v_pay;
    v_new_status := CASE WHEN v_new_paid < v_row.total THEN 'PARTIAL' ELSE 'PAID' END;

    INSERT INTO public.supplier_payments (
      purchase_id, amount, method, paid_at, note, created_by, payment_group_id
    ) VALUES (
      v_row.id, v_pay, v_method, clock_timestamp(), v_note, v_actor, v_group_id
    ) RETURNING id INTO v_payment_id;

    UPDATE public.purchases
    SET paid_total = v_new_paid, payment_status = v_new_status
    WHERE id = v_row.id;

    v_allocations := v_allocations || jsonb_build_array(jsonb_build_object(
      'payment_id', v_payment_id,
      'purchase_id', v_row.id,
      'doc_number', v_row.doc_number,
      'purchase_date', v_row.purchase_date,
      'amount', v_pay,
      'paid_total', v_new_paid,
      'remaining', v_row.total - v_new_paid,
      'payment_status', v_new_status
    ));
    v_touched := v_touched + 1;
    v_left := v_left - v_pay;
  END LOOP;

  PERFORM set_config('app.purchase_pay', 'off', true);

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'payment_group_id', v_group_id,
    'supplier_id', p_supplier_id,
    'amount', p_amount,
    'method', v_method,
    'note', v_note,
    'allocations', v_allocations,
    'purchase_count', v_touched,
    'total_outstanding_before', v_total_outstanding,
    'remaining_total_after', v_total_outstanding - p_amount,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.fn_stock_audit_write(
    v_action, 'suppliers', p_supplier_id::TEXT, 'SUCCESS',
    NULL,
    jsonb_build_object(
      'payment_group_id', v_group_id,
      'amount', p_amount,
      'purchase_count', v_touched,
      'total_outstanding_before', v_total_outstanding
    ),
    v_note
  );

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 3. RPC supplier_payable_summary_list (OWNER/ADMIN): utang per supplier tetap.
--    `totals` adalah jumlah sisa utang SELURUH supplier (tanpa filter).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.supplier_payable_summary_list(
  p_search TEXT DEFAULT NULL,
  p_status TEXT DEFAULT 'OPEN',
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'supplier_payable_summary_list';
  v_denial JSONB;
  v_status TEXT := upper(btrim(COALESCE(p_status, 'OPEN')));
  v_search TEXT := NULLIF(btrim(p_search), '');
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'suppliers', NULL, 'MANAGER',
    jsonb_build_object('search', p_search, 'status', p_status, 'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF v_status NOT IN ('OPEN', 'ALL') THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', NULL, 'MD02',
      'Status harus OPEN atau ALL.', NULL, jsonb_build_object('status', p_status)
    );
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  IF v_search IS NOT NULL THEN
    v_search := replace(replace(replace(v_search, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_');
  END IF;

  WITH per_supplier AS (
    SELECT
      s.id AS supplier_id,
      s.name AS supplier_name,
      count(p.id) AS purchase_count,
      count(*) FILTER (WHERE p.total > p.paid_total) AS open_purchase_count,
      COALESCE(SUM(p.total), 0)::BIGINT AS total_purchase_amount,
      COALESCE(SUM(p.paid_total), 0)::BIGINT AS total_paid,
      COALESCE(SUM(p.total - p.paid_total), 0)::BIGINT AS total_outstanding,
      MIN(p.purchase_date) FILTER (WHERE p.total > p.paid_total) AS oldest_open_date
    FROM public.suppliers s
    JOIN public.purchases p ON p.supplier_id = s.id
    WHERE v_search IS NULL OR s.name ILIKE '%' || v_search || '%' ESCAPE E'\\'
    GROUP BY s.id, s.name
  ),
  filtered AS (
    SELECT * FROM per_supplier
    WHERE v_status = 'ALL' OR total_outstanding > 0
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY total_outstanding DESC, supplier_name, supplier_id
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'supplier_id', pg.supplier_id,
        'supplier_name', pg.supplier_name,
        'open_purchase_count', pg.open_purchase_count,
        'purchase_count', pg.purchase_count,
        'total_purchase_amount', pg.total_purchase_amount,
        'total_paid', pg.total_paid,
        'total_outstanding', pg.total_outstanding,
        'oldest_open_date', pg.oldest_open_date
      ) ORDER BY pg.total_outstanding DESC, pg.supplier_name, pg.supplier_id)
      FROM page pg
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'totals', (
      SELECT jsonb_build_object(
        'total_outstanding', COALESCE(SUM(total - paid_total), 0)::BIGINT,
        'open_purchase_count', count(*) FILTER (WHERE total > paid_total)
      )
      FROM public.purchases
      WHERE supplier_id IS NOT NULL
    ),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 4. RPC supplier_payable_list (OWNER/ADMIN): pembelian berutang satu supplier,
--    tertua dulu; hanya yang belum lunas.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.supplier_payable_list(
  p_supplier_id UUID DEFAULT NULL,
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'supplier_payable_list';
  v_denial JSONB;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'suppliers', p_supplier_id::TEXT, 'MANAGER',
    jsonb_build_object('supplier_id', p_supplier_id, 'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_supplier_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', NULL, 'MD02',
      'supplier_id wajib diisi.', NULL, jsonb_build_object('supplier_id', p_supplier_id)
    );
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.suppliers WHERE id = p_supplier_id) THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD03',
      'Supplier tidak ditemukan.', NULL, jsonb_build_object('supplier_id', p_supplier_id)
    );
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  WITH open_purchases AS (
    SELECT * FROM public.purchases
    WHERE supplier_id = p_supplier_id AND total > paid_total
  ),
  page AS (
    SELECT * FROM open_purchases
    ORDER BY purchase_date, created_at, id
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'purchase_id', pg.id,
        'doc_number', pg.doc_number,
        'purchase_date', pg.purchase_date,
        'supplier_invoice', pg.supplier_invoice,
        'total', pg.total,
        'paid_total', pg.paid_total,
        'remaining', pg.total - pg.paid_total,
        'payment_status', pg.payment_status
      ) ORDER BY pg.purchase_date, pg.created_at, pg.id)
      FROM page pg
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM open_purchases),
    'summary', (
      SELECT jsonb_build_object(
        'total_outstanding', COALESCE(SUM(total - paid_total), 0)::BIGINT,
        'open_purchase_count', count(*)
      )
      FROM open_purchases
    ),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 5. RPC supplier_payment_list (OWNER/ADMIN): riwayat pembayaran terbaru dulu.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.supplier_payment_list(
  p_supplier_id UUID DEFAULT NULL,
  p_purchase_id UUID DEFAULT NULL,
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'supplier_payment_list';
  v_denial JSONB;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'supplier_payments', NULL, 'MANAGER',
    jsonb_build_object('supplier_id', p_supplier_id, 'purchase_id', p_purchase_id,
      'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'supplier_payments', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  WITH filtered AS (
    SELECT sp.*
    FROM public.supplier_payments sp
    JOIN public.purchases p ON p.id = sp.purchase_id
    WHERE (p_supplier_id IS NULL OR p.supplier_id = p_supplier_id)
      AND (p_purchase_id IS NULL OR sp.purchase_id = p_purchase_id)
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY paid_at DESC, id DESC
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'payment_id', pg.id,
        'purchase_id', pg.purchase_id,
        'doc_number', pur.doc_number,
        'supplier_id', pur.supplier_id,
        'supplier_name', COALESCE(sup.name, pur.supplier_name),
        'supplier_is_temporary', pur.supplier_id IS NULL,
        'amount', pg.amount,
        'method', pg.method,
        'paid_at', pg.paid_at,
        'note', pg.note,
        'created_by', pg.created_by,
        'created_by_name', pr.full_name,
        'payment_group_id', pg.payment_group_id
      ) ORDER BY pg.paid_at DESC, pg.id DESC)
      FROM page pg
      JOIN public.purchases pur ON pur.id = pg.purchase_id
      LEFT JOIN public.suppliers sup ON sup.id = pur.supplier_id
      LEFT JOIN public.profiles pr ON pr.user_id = pg.created_by
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. ACL kelima RPC.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.supplier_payment_record(UUID, BIGINT, TEXT, TEXT, UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.supplier_payment_record(UUID, BIGINT, TEXT, TEXT, UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.supplier_payment_allocate(UUID, BIGINT, TEXT, TEXT, UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.supplier_payment_allocate(UUID, BIGINT, TEXT, TEXT, UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.supplier_payable_summary_list(TEXT, TEXT, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.supplier_payable_summary_list(TEXT, TEXT, INTEGER, INTEGER) TO authenticated;

REVOKE ALL ON FUNCTION public.supplier_payable_list(UUID, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.supplier_payable_list(UUID, INTEGER, INTEGER) TO authenticated;

REVOKE ALL ON FUNCTION public.supplier_payment_list(UUID, UUID, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.supplier_payment_list(UUID, UUID, INTEGER, INTEGER) TO authenticated;
