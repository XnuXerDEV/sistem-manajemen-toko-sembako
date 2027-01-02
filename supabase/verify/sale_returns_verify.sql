-- ============================================================================
-- supabase/verify/sale_returns_verify.sql
-- Tahap 8a: verifikasi retur penjualan pelanggan + refund (database + RPC).
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- PIN contoh adalah PIN uji sekali pakai di dalam transaksi yang di-ROLLBACK.
-- Pemeriksaan 5 hari menggeser sold_at lewat helper yang menonaktifkan trigger
-- append-only sales SEMENTARA di dalam transaksi uji (di-ROLLBACK seluruhnya).
-- Uji atomisitas persetujuan memakai trigger sementara yang sengaja gagal.
-- Hasil akhir: satu tabel pemeriksaan | hasil_diharapkan | hasil_aktual | lulus.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut INTEGER,
  pemeriksaan TEXT NOT NULL,
  hasil_diharapkan TEXT NOT NULL,
  hasil_aktual TEXT,
  lulus BOOLEAN
) ON COMMIT DROP;
CREATE TEMP TABLE _sr_fixture (
  label TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _sr_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _sr_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE, DELETE ON _sr_values TO authenticated;

CREATE OR REPLACE FUNCTION pg_temp.catat(
  p_urut INTEGER, p_nama TEXT, p_harap TEXT, p_aktual TEXT, p_lulus BOOLEAN
)
RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO _verifikasi VALUES (p_urut, p_nama, p_harap, p_aktual, p_lulus);
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.catat(
  p_urut INTEGER, p_nama TEXT, p_harap TEXT, p_aktual BOOLEAN, p_lulus BOOLEAN
) RETURNS VOID LANGUAGE sql AS $$
  SELECT pg_temp.catat(p_urut, p_nama, p_harap, p_aktual::TEXT, p_lulus);
$$;
CREATE OR REPLACE FUNCTION pg_temp.catat(
  p_urut INTEGER, p_nama TEXT, p_aktual TEXT, p_lulus TEXT
) RETURNS VOID LANGUAGE sql AS $$
  SELECT pg_temp.catat(p_urut, p_nama, COALESCE(p_aktual, ''), COALESCE(p_aktual, ''), p_lulus = 'true');
$$;
CREATE OR REPLACE FUNCTION pg_temp.catat(
  p_urut INTEGER, p_nama TEXT, p_aktual TEXT, p_lulus BOOLEAN
) RETURNS VOID LANGUAGE sql AS $$
  SELECT pg_temp.catat(p_urut, p_nama, COALESCE(p_aktual, ''), COALESCE(p_aktual, ''), p_lulus);
$$;
CREATE OR REPLACE FUNCTION pg_temp.catat_rpc(
  p_urut INTEGER, p_nama TEXT, p_harap TEXT, p_hasil JSONB, p_kode TEXT DEFAULT NULL
)
RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE
  v_lulus BOOLEAN;
BEGIN
  IF p_kode IS NULL THEN
    v_lulus := p_hasil->>'ok' = 'true';
  ELSE
    v_lulus := p_hasil->>'ok' = 'false'
      AND COALESCE(p_hasil->>'code', p_hasil->'error'->>'code') = p_kode;
  END IF;
  INSERT INTO _verifikasi VALUES (
    p_urut, p_nama, p_harap, COALESCE(p_hasil::TEXT, 'NULL'), v_lulus
  );
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.set_claims(p_user UUID, p_amr_age_seconds INTEGER DEFAULT NULL)
RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE
  v_claims JSONB := jsonb_build_object('sub', p_user);
BEGIN
  IF p_amr_age_seconds IS NOT NULL THEN
    v_claims := v_claims || jsonb_build_object(
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'password',
        'timestamp', floor(extract(epoch FROM clock_timestamp()))::BIGINT - p_amr_age_seconds
      ))
    );
  END IF;
  PERFORM set_config('request.jwt.claims', v_claims::TEXT, true);
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_line(
  p_product UUID, p_unit UUID, p_quantity TEXT,
  p_use_wholesale BOOLEAN DEFAULT false, p_discount BIGINT DEFAULT 0
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product, 'unit_id', p_unit, 'quantity', p_quantity,
    'use_wholesale', p_use_wholesale, 'discount_amount', p_discount)
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_grant(
  p_requester UUID, p_approver UUID, p_approver_pin TEXT,
  p_action TEXT, p_subject JSONB, p_amount BIGINT
)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_res JSONB;
BEGIN
  PERFORM pg_temp.set_claims(p_requester);
  v_res := public.approval_grant(p_approver, p_approver_pin, p_action, p_subject, p_amount, NULL);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture approval_grant gagal: %', v_res;
  END IF;
  RETURN v_res #>> '{data,approval_id}';
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_err(p_sql TEXT, p_expect TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  EXECUTE p_sql;
  RETURN jsonb_build_object('ok', true);
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('ok', false, 'code', SQLSTATE);
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_shift_sold_at(p_sale UUID, p_days INTEGER)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  ALTER TABLE public.sales DISABLE TRIGGER trg_sales_append_only;
  UPDATE public.sales
  SET sold_at = clock_timestamp() - make_interval(days => p_days)
  WHERE id = p_sale;
  ALTER TABLE public.sales ENABLE TRIGGER trg_sales_append_only;
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_set_sale_status(p_sale UUID, p_status TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  ALTER TABLE public.sales DISABLE TRIGGER trg_sales_append_only;
  UPDATE public.sales SET status = p_status WHERE id = p_sale;
  ALTER TABLE public.sales ENABLE TRIGGER trg_sales_append_only;
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_prod_qty(
  p_product UUID, p_location UUID, p_only_available BOOLEAN DEFAULT false
)
RETURNS NUMERIC LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(bal.quantity), 0)::NUMERIC
  FROM public.inventory_batch_balances bal
  JOIN public.inventory_batches b ON b.id = bal.batch_id
  WHERE b.product_id = p_product AND bal.location_id = p_location
    AND (NOT p_only_available OR b.status = 'AVAILABLE')
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_batch_qty(p_batch UUID, p_location UUID)
RETURNS NUMERIC LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE((SELECT quantity FROM public.inventory_batch_balances
    WHERE batch_id = p_batch AND location_id = p_location), 0)
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_cash_sum(p_session UUID)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(CASE WHEN direction = 'IN' THEN amount ELSE -amount END), 0)::BIGINT
  FROM public.cash_movements WHERE cash_session_id = p_session
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_cash_ref_count(p_kind TEXT, p_ref_type TEXT, p_ref TEXT)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.cash_movements
  WHERE kind = p_kind AND ref_type = p_ref_type AND ref_id = p_ref
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_cash_ref_sum(p_kind TEXT, p_ref_type TEXT, p_ref TEXT)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(amount), 0)::BIGINT FROM public.cash_movements
  WHERE kind = p_kind AND ref_type = p_ref_type AND ref_id = p_ref
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_ret_counter()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE((SELECT last_value FROM public.stock_document_counters
    WHERE prefix = 'RET'
      AND period = to_char(clock_timestamp() AT TIME ZONE 'Asia/Jakarta', 'YYYYMM')), 0)
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_audit_count(p_action TEXT)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.audit_logs WHERE action = p_action
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_audit_leak(p_action TEXT, p_regex TEXT)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.audit_logs
  WHERE action = p_action
    AND (COALESCE(old_values::TEXT, '') || COALESCE(new_values::TEXT, '')
      || COALESCE(reason, '') || COALESCE(metadata::TEXT, '')) ~* p_regex
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_sale_field(p_sale UUID, p_field TEXT)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT to_jsonb(s) ->> p_field FROM public.sales s WHERE s.id = p_sale
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_rcv_field(p_sale UUID, p_field TEXT)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT to_jsonb(r) ->> p_field FROM public.receivables r WHERE r.sale_id = p_sale
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_return_field(p_return UUID, p_field TEXT)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT to_jsonb(sr) ->> p_field FROM public.sale_returns sr WHERE sr.id = p_return
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_sale_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sales
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_sale_item_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sale_items
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_return_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sale_returns
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_item_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sale_return_items
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_batch_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.inventory_batches
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_appr_consumed(p_id UUID)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT consumed_at IS NOT NULL FROM public.approval_grants WHERE id = p_id
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_appr_ref(p_id UUID)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT consumed_by_ref FROM public.approval_grants WHERE id = p_id
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_close_cash_all(p_owner UUID)
RETURNS INTEGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_s RECORD;
  v_count INTEGER := 0;
BEGIN
  FOR v_s IN SELECT * FROM public.cash_sessions WHERE status IN ('OPEN', 'COUNTED') LOOP
    IF v_s.status = 'OPEN' THEN
      INSERT INTO public.cash_counts (cash_session_id, counted_amount, expected_amount, difference, counted_by)
      SELECT v_s.id, 0, 0, 0, p_owner
      WHERE NOT EXISTS (SELECT 1 FROM public.cash_counts WHERE cash_session_id = v_s.id);
      PERFORM set_config('app.cash_session_write', 'on', true);
      UPDATE public.cash_sessions
      SET status = 'COUNTED', expected_amount = 0, counted_amount = 0, difference = 0
      WHERE id = v_s.id;
      PERFORM set_config('app.cash_session_write', 'off', true);
    END IF;
    PERFORM set_config('app.cash_session_write', 'on', true);
    UPDATE public.cash_sessions
    SET status = 'CLOSED', closed_at = clock_timestamp(), closed_by = p_owner
    WHERE id = v_s.id;
    PERFORM set_config('app.cash_session_write', 'off', true);
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_rcv_return_update(p_id UUID, p_returned BIGINT, p_status TEXT)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  PERFORM set_config('app.receivable_return', 'on', true);
  UPDATE public.receivables
  SET returned_total = p_returned, status = p_status WHERE id = p_id;
  PERFORM set_config('app.receivable_return', 'off', true);
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('app.receivable_return', 'off', true);
  RETURN SQLSTATE;
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_rcv_pay_update(p_id UUID, p_paid BIGINT, p_status TEXT)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  PERFORM set_config('app.receivable_pay', 'on', true);
  UPDATE public.receivables
  SET paid_total = p_paid, status = p_status WHERE id = p_id;
  PERFORM set_config('app.receivable_pay', 'off', true);
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('app.receivable_pay', 'off', true);
  RETURN SQLSTATE;
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_expired_approval(
  p_requester UUID, p_approver UUID, p_action TEXT, p_subject JSONB, p_amount BIGINT
)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_id UUID;
BEGIN
  INSERT INTO public.approval_grants (
    action, subject_hash, amount, requester_user_id, approver_user_id,
    created_at, expires_at
  ) VALUES (
    p_action, md5(p_subject::TEXT), p_amount, p_requester, p_approver,
    clock_timestamp() - interval '10 minutes', clock_timestamp() - interval '5 minutes'
  ) RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_create_try(
  p_sale UUID, p_items JSONB, p_method TEXT, p_reason TEXT,
  p_approval UUID, p_key UUID, p_cashier_session UUID, p_epoch BIGINT
)
RETURNS TEXT LANGUAGE plpgsql AS $$
DECLARE
  v JSONB;
BEGIN
  v := public.sale_return_create(
    p_sale, p_items, p_method, p_reason, p_approval, p_key,
    p_cashier_session, p_epoch
  );
  RETURN COALESCE(v::TEXT, 'NULL');
EXCEPTION WHEN OTHERS THEN
  RETURN 'ERR:' || SQLSTATE;
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_fail_row()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'uji atomik retur sengaja gagal' USING ERRCODE = 'RV999';
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_cash_balance(p_session UUID)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT public.fn_cash_session_balance(p_session)
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_sale_item(p_sale UUID)
RETURNS UUID LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT id FROM public.sale_items WHERE sale_id = p_sale ORDER BY line_no LIMIT 1
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_item(p_item UUID, p_qty TEXT, p_cond TEXT DEFAULT 'SELLABLE', p_base TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'sale_item_id', p_item,
    'quantity', p_qty,
    'base_quantity', COALESCE(p_base, p_qty),
    'condition', p_cond)
$$;
CREATE OR REPLACE FUNCTION pg_temp.sr_ret_hash(p_product UUID, p_item UUID, p_qty TEXT, p_cond TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE AS $$
  SELECT md5(p_product::TEXT || '|' || p_item::TEXT || '|' || p_qty || '|' || p_cond)
$$;

GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.set_claims(UUID, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_line(UUID, UUID, TEXT, BOOLEAN, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_grant(UUID, UUID, TEXT, TEXT, JSONB, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_err(TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_shift_sold_at(UUID, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_set_sale_status(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_prod_qty(UUID, UUID, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_batch_qty(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_cash_sum(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_cash_ref_count(TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_cash_ref_sum(TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_ret_counter() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_audit_count(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_audit_leak(TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_sale_field(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_rcv_field(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_return_field(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_sale_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_sale_item_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_return_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_item_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_batch_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_appr_consumed(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_appr_ref(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_close_cash_all(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_rcv_return_update(UUID, BIGINT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_rcv_pay_update(UUID, BIGINT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_expired_approval(UUID, UUID, TEXT, JSONB, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_create_try(UUID, JSONB, TEXT, TEXT, UUID, UUID, UUID, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_cash_balance(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_sale_item(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_item(UUID, TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sr_ret_hash(UUID, UUID, TEXT, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- 1-6. Struktur tabel, RLS, ACL, trigger append-only.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(1, 'Struktur sale_returns: 16 kolom, PK, UNIQUE nomor, 6 FK, CHECK >=9, indeks sale_id/returned_at',
  'kolom=16 pk=1 uniq=1 fk=6 check>=9 idx_sale=1 idx_time=1',
  q.aktual, q.ok)
FROM (
  SELECT format('kolom=%s pk=%s uniq=%s fk=%s check=%s idx_sale=%s idx_time=%s',
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'sale_returns'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_returns'::REGCLASS AND contype = 'p'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_returns'::REGCLASS AND contype = 'u'
        AND pg_get_constraintdef(oid) LIKE '%(return_number)%'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_returns'::REGCLASS AND contype = 'f'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_returns'::REGCLASS AND contype = 'c'),
    (SELECT count(*) FROM pg_indexes
      WHERE schemaname = 'public' AND tablename = 'sale_returns'
        AND indexdef LIKE '%(sale_id)%'),
    (SELECT count(*) FROM pg_indexes
      WHERE schemaname = 'public' AND tablename = 'sale_returns'
        AND indexdef LIKE '%(returned_at DESC)%')) AS aktual,
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'sale_returns') = 16
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_returns'::REGCLASS AND contype = 'p') = 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_returns'::REGCLASS AND contype = 'u'
        AND pg_get_constraintdef(oid) LIKE '%(return_number)%') = 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_returns'::REGCLASS AND contype = 'f') = 6
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_returns'::REGCLASS AND contype = 'c') >= 9
    AND (SELECT count(*) FROM pg_indexes
      WHERE schemaname = 'public' AND tablename = 'sale_returns'
        AND indexdef LIKE '%(sale_id)%') = 1
    AND (SELECT count(*) FROM pg_indexes
      WHERE schemaname = 'public' AND tablename = 'sale_returns'
        AND indexdef LIKE '%(returned_at DESC)%') = 1 AS ok
) q;

SELECT pg_temp.catat(2, 'Struktur sale_return_items: 9 kolom, PK, 3 FK, UNIQUE return+item, CHECK >=5',
  'kolom=9 pk=1 fk=3 uniq=1 check>=5',
  q.aktual, q.ok)
FROM (
  SELECT format('kolom=%s pk=%s fk=%s uniq=%s check=%s',
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'sale_return_items'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_return_items'::REGCLASS AND contype = 'p'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_return_items'::REGCLASS AND contype = 'f'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_return_items'::REGCLASS AND contype = 'u'
        AND pg_get_constraintdef(oid) LIKE '%(return_id, sale_item_id)%'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_return_items'::REGCLASS AND contype = 'c')) AS aktual,
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'sale_return_items') = 9
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_return_items'::REGCLASS AND contype = 'p') = 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_return_items'::REGCLASS AND contype = 'f') = 3
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_return_items'::REGCLASS AND contype = 'u'
        AND pg_get_constraintdef(oid) LIKE '%(return_id, sale_item_id)%') = 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_return_items'::REGCLASS AND contype = 'c') >= 5 AS ok
) q;

SELECT pg_temp.catat(3, 'Struktur sale_return_allocations: 6 kolom, PK, 3 FK, CHECK >=2',
  'kolom=6 pk=1 fk=3 check>=2',
  q.aktual, q.ok)
FROM (
  SELECT format('kolom=%s pk=%s fk=%s check=%s',
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'sale_return_allocations'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_return_allocations'::REGCLASS AND contype = 'p'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_return_allocations'::REGCLASS AND contype = 'f'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_return_allocations'::REGCLASS AND contype = 'c')) AS aktual,
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'sale_return_allocations') = 6
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_return_allocations'::REGCLASS AND contype = 'p') = 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_return_allocations'::REGCLASS AND contype = 'f') = 3
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_return_allocations'::REGCLASS AND contype = 'c') >= 2 AS ok
) q;

SELECT pg_temp.catat(4, 'RLS ENABLE+FORCE 3 tabel retur; policy SELECT hanya OWNER/ADMIN; tanpa grant tulis',
  'force=3 policy_select=3 write=0 select_grant=3',
  q.aktual, q.ok)
FROM (
  SELECT format('force=%s policy_select=%s write=%s select_grant=%s',
    (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public'
        AND c.relname IN ('sale_returns', 'sale_return_items', 'sale_return_allocations')
        AND c.relrowsecurity AND c.relforcerowsecurity),
    (SELECT count(*) FROM pg_policies
      WHERE schemaname = 'public'
        AND tablename IN ('sale_returns', 'sale_return_items', 'sale_return_allocations')
        AND cmd = 'SELECT'
        AND COALESCE(qual, '') LIKE '%OWNER%' AND COALESCE(qual, '') LIKE '%ADMIN%'),
    (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('sale_returns', 'sale_return_items', 'sale_return_allocations')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE')),
    (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('sale_returns', 'sale_return_items', 'sale_return_allocations')
        AND g.grantee = 'authenticated' AND g.privilege_type = 'SELECT')) AS aktual,
    (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public'
        AND c.relname IN ('sale_returns', 'sale_return_items', 'sale_return_allocations')
        AND c.relrowsecurity AND c.relforcerowsecurity) = 3
    AND (SELECT count(*) FROM pg_policies
      WHERE schemaname = 'public'
        AND tablename IN ('sale_returns', 'sale_return_items', 'sale_return_allocations')
        AND cmd = 'SELECT'
        AND COALESCE(qual, '') LIKE '%OWNER%' AND COALESCE(qual, '') LIKE '%ADMIN%') = 3
    AND NOT EXISTS (SELECT 1 FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('sale_returns', 'sale_return_items', 'sale_return_allocations')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE'))
    AND (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('sale_returns', 'sale_return_items', 'sale_return_allocations')
        AND g.grantee = 'authenticated' AND g.privilege_type = 'SELECT') = 3 AS ok
) q;

SELECT pg_temp.catat(5, 'ACL: 5 RPC retur authenticated saja (SECURITY DEFINER, search_path); fungsi internal ditolak',
  'rpc=5 internal=4',
  q.aktual, q.ok)
FROM (
  SELECT format('rpc=%s internal=%s',
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('sale_returnable_get', 'sale_return_preview', 'sale_return_create',
          'sale_return_get', 'sale_return_list')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')),
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('fn_sale_return_calculate', 'fn_sale_returns_append_only',
          'fn_receivables_guard', 'fn_stock_next_doc_number')
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE'))) AS aktual,
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('sale_returnable_get', 'sale_return_preview', 'sale_return_create',
          'sale_return_get', 'sale_return_list')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 5
    AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('fn_sale_return_calculate', 'fn_sale_returns_append_only',
          'fn_receivables_guard', 'fn_stock_next_doc_number')
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 4 AS ok
) q;

SELECT pg_temp.catat(6, 'Trigger append-only baru: UPDATE/DELETE per baris + TRUNCATE per statement di 3 tabel (+1 trigger jurnal di sale_returns)',
  'trigger=7',
  (SELECT count(*)::TEXT FROM pg_trigger
    WHERE NOT tgisinternal
      AND tgrelid IN ('public.sale_returns'::REGCLASS,
        'public.sale_return_items'::REGCLASS,
        'public.sale_return_allocations'::REGCLASS)),
  (SELECT count(*) FROM pg_trigger
    WHERE NOT tgisinternal
      AND tgrelid IN ('public.sale_returns'::REGCLASS,
        'public.sale_return_items'::REGCLASS,
        'public.sale_return_allocations'::REGCLASS)) = 7);

-- ---------------------------------------------------------------------------
-- Fixture pengguna (pola receivables_verify): pakai profil yang sudah ada
-- untuk OWNER/ADMIN/CASHIER, buat baru hanya bila belum ada; CASHIER_B selalu
-- baru (tidak bergantung pada jumlah kasir yang ada). PIN uji dipasang di dalam
-- transaksi yang di-ROLLBACK; kredensial lama dipulihkan oleh ROLLBACK.
-- ---------------------------------------------------------------------------
DO $fixtures$
DECLARE
  v_label TEXT;
  v_uid UUID;
  v_role_id UUID;
  v_role TEXT;
BEGIN
  FOREACH v_label IN ARRAY ARRAY['OWNER', 'ADMIN', 'CASHIER'] LOOP
    v_role := v_label;
    SELECT user_id INTO v_uid FROM public.profiles
    WHERE role_code = v_role ORDER BY user_id LIMIT 1;
    IF v_uid IS NULL THEN
      v_uid := gen_random_uuid();
      INSERT INTO auth.users (id, email, created_at, updated_at)
      VALUES (v_uid, 'srv8a-' || lower(v_label) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Tahap 8a ' || v_label, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _sr_fixture VALUES (v_label, v_uid);
    v_uid := NULL;
  END LOOP;

  v_uid := gen_random_uuid();
  INSERT INTO auth.users (id, email, created_at, updated_at)
  VALUES (v_uid, 'srv8a-' || lower('CASHIER_B') || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
  SELECT id INTO v_role_id FROM public.roles WHERE code = 'CASHIER';
  INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
  VALUES (v_uid, v_role_id, 'CASHIER', 'Tahap 8a CASHIER_B', true);
  INSERT INTO _sr_fixture VALUES ('CASHIER_B', v_uid);
END;
$fixtures$;

-- Bersihkan kredensial fixture (seperti receivables_verify) sebelum PIN uji
-- dipasang, agar pengguna lama yang terkunci tetap dapat dipakai; ROLLBACK
-- mengembalikan semuanya.
UPDATE public.user_credentials
SET pin_hash = NULL, pin_failed_attempts = 0, pin_locked_until = NULL, pin_updated_at = NULL
WHERE user_id IN (SELECT user_id FROM _sr_fixture WHERE label IN ('OWNER', 'ADMIN', 'CASHIER'));

UPDATE public.cashier_session_guard SET active_session_id = NULL WHERE id = true;
UPDATE public.cashier_sessions
SET status = 'REVOKED', ended_at = clock_timestamp(), revocation_reason = 'verifier 8a'
WHERE status = 'ACTIVE';

INSERT INTO _sr_values (key, value) VALUES
  ('prefix', 'srv8a-' || replace(gen_random_uuid()::TEXT, '-', '')),
  ('phone1', '0813' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('phone2', '0813' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('phone3', '0813' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('phone4', '0813' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('loc_store', (SELECT id::TEXT FROM public.stock_locations WHERE code = 'STORE')),
  ('base_sales', pg_temp.sr_sale_count()::TEXT),
  ('base_sale_items', pg_temp.sr_sale_item_count()::TEXT),
  ('base_returns', pg_temp.sr_return_count()::TEXT),
  ('base_return_items', pg_temp.sr_item_count()::TEXT),
  ('base_batches', pg_temp.sr_batch_count()::TEXT),
  ('base_ret_counter', pg_temp.sr_ret_counter()::TEXT);

SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'), 0);
SELECT public.pin_set('402917', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'ADMIN'), 0);
SELECT public.pin_set('685230', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'CASHIER'), 0);
SELECT public.pin_set('731854', NULL);

-- Master unit, kategori, produk, HPP, harga, konversi (pola 7c/7d).
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'ADMIN'));
INSERT INTO _sr_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sr_values WHERE key = 'prefix') || '-kg', 'Kilogram 8a', true, true, NULL) AS j) q;
INSERT INTO _sr_values (key, value)
SELECT 'u_pack', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sr_values WHERE key = 'prefix') || '-pack', 'Pak 8a', true, true, NULL) AS j) q;
INSERT INTO _sr_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert((SELECT value FROM _sr_values WHERE key = 'prefix') || '-Cat', NULL, true, NULL) AS j) q;

DO $prods$
DECLARE
  r RECORD;
  v_res JSONB;
  v_pid UUID;
  v_cat UUID := (SELECT value::UUID FROM _sr_values WHERE key = 'cat');
  v_unit UUID := (SELECT value::UUID FROM _sr_values WHERE key = 'u_kg');
  v_prefix TEXT := (SELECT value FROM _sr_values WHERE key = 'prefix');
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('p_full', 'Beras Full', 10000::BIGINT),
    ('p_part', 'Gula Part', 6000::BIGINT),
    ('p_mA', 'Kopi Multi A', 10000::BIGINT),
    ('p_mB', 'Teh Multi B', 10300::BIGINT),
    ('p_unsell', 'Rusak Uji', 8000::BIGINT),
    ('p_mixed', 'Campur Kredit', 15000::BIGINT),
    ('p_fullcredit', 'Kredit Penuh', 10000::BIGINT),
    ('p_pay', 'Bayar Piutang', 10000::BIGINT),
    ('p_day', 'Batas Hari', 5000::BIGINT),
    ('p_cashier', 'Kasir Uji', 10000::BIGINT),
    ('p_atomic', 'Atomik Kas', 10000::BIGINT)
  ) AS t(label, nama, harga) LOOP
    v_res := public.master_product_create(v_prefix || ' ' || r.nama, v_cat, v_unit, v_unit, v_unit, 0, NULL);
    v_pid := (v_res #>> '{data,id}')::UUID;
    INSERT INTO _sr_values (key, value) VALUES (r.label, v_pid::TEXT);
    PERFORM public.master_cost_set(v_pid, 4000, 'fixture 8a');
    PERFORM public.master_price_set(v_pid, 'NORMAL', v_unit, NULL, r.harga, 'fixture 8a');
  END LOOP;
  PERFORM public.master_conversion_set(
    (SELECT value::UUID FROM _sr_values WHERE key = 'p_part'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'u_pack'), 2, 'fixture 8a');
  PERFORM public.master_price_set(
    (SELECT value::UUID FROM _sr_values WHERE key = 'p_part'),
    'NORMAL', (SELECT value::UUID FROM _sr_values WHERE key = 'u_pack'), NULL, 12000, 'fixture 8a');
END;
$prods$;

RESET ROLE;

-- Pelanggan uji.
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sr_values WHERE key = 'prefix') || ' CustMix',
    (SELECT value FROM _sr_values WHERE key = 'phone1'),
    (SELECT value FROM _sr_values WHERE key = 'phone1'), true,
    (SELECT user_id FROM _sr_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sr_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sr_values (key, value) SELECT 'cust_mix', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sr_values WHERE key = 'prefix') || ' CustFC',
    (SELECT value FROM _sr_values WHERE key = 'phone2'),
    (SELECT value FROM _sr_values WHERE key = 'phone2'), true,
    (SELECT user_id FROM _sr_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sr_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sr_values (key, value) SELECT 'cust_fc', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sr_values WHERE key = 'prefix') || ' CustPay',
    (SELECT value FROM _sr_values WHERE key = 'phone3'),
    (SELECT value FROM _sr_values WHERE key = 'phone3'), true,
    (SELECT user_id FROM _sr_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sr_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sr_values (key, value) SELECT 'cust_pay', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sr_values WHERE key = 'prefix') || ' CustAtomic',
    (SELECT value FROM _sr_values WHERE key = 'phone4'),
    (SELECT value FROM _sr_values WHERE key = 'phone4'), true,
    (SELECT user_id FROM _sr_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sr_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sr_values (key, value) SELECT 'cust_atomic', id::TEXT FROM ins;

-- Batch stok awal + saldo Toko.
DO $batches$
DECLARE
  r RECORD;
  v_id UUID;
  v_store UUID := (SELECT value::UUID FROM _sr_values WHERE key = 'loc_store');
  v_admin UUID := (SELECT user_id FROM _sr_fixture WHERE label = 'ADMIN');
BEGIN
  PERFORM set_config('app.stock_apply', 'on', true);
  FOR r IN SELECT * FROM (VALUES
    ('bf1', (SELECT value::UUID FROM _sr_values WHERE key = 'p_full'), 4000::BIGINT, 2.000::NUMERIC, 10, DATE '2030-01-15'),
    ('bf2', (SELECT value::UUID FROM _sr_values WHERE key = 'p_full'), 4500::BIGINT, 5.000::NUMERIC, 5, DATE '2031-06-30'),
    ('bp1', (SELECT value::UUID FROM _sr_values WHERE key = 'p_part'), 4000::BIGINT, 20.000::NUMERIC, 3, DATE '2032-02-02'),
    ('bma', (SELECT value::UUID FROM _sr_values WHERE key = 'p_mA'), 2000::BIGINT, 10.000::NUMERIC, 4, DATE '2033-03-03'),
    ('bmb', (SELECT value::UUID FROM _sr_values WHERE key = 'p_mB'), 2000::BIGINT, 10.000::NUMERIC, 4, DATE '2033-03-03'),
    ('bun', (SELECT value::UUID FROM _sr_values WHERE key = 'p_unsell'), 4000::BIGINT, 10.000::NUMERIC, 3, DATE '2034-04-04'),
    ('bmix', (SELECT value::UUID FROM _sr_values WHERE key = 'p_mixed'), 4000::BIGINT, 10.000::NUMERIC, 3, DATE '2035-05-05'),
    ('bfc', (SELECT value::UUID FROM _sr_values WHERE key = 'p_fullcredit'), 4000::BIGINT, 10.000::NUMERIC, 3, DATE '2035-05-05'),
    ('bpay', (SELECT value::UUID FROM _sr_values WHERE key = 'p_pay'), 4000::BIGINT, 10.000::NUMERIC, 3, DATE '2035-05-05'),
    ('bday', (SELECT value::UUID FROM _sr_values WHERE key = 'p_day'), 2000::BIGINT, 10.000::NUMERIC, 3, DATE '2035-05-05'),
    ('bcas', (SELECT value::UUID FROM _sr_values WHERE key = 'p_cashier'), 4000::BIGINT, 10.000::NUMERIC, 3, DATE '2035-05-05'),
    ('batm', (SELECT value::UUID FROM _sr_values WHERE key = 'p_atomic'), 4000::BIGINT, 10.000::NUMERIC, 3, DATE '2035-05-05')
  ) AS t(key, product_id, cost, qty, age_days, exp_date) LOOP
    INSERT INTO public.inventory_batches (
      batch_code, product_id, source, unit_cost, quantity_received,
      received_at, expires_at, status, created_by, updated_by
    ) VALUES (
      'B-0001', r.product_id, 'OPENING', r.cost, r.qty,
      clock_timestamp() - make_interval(days => r.age_days), r.exp_date,
      'AVAILABLE', v_admin, v_admin
    ) RETURNING id INTO v_id;
    INSERT INTO _sr_values (key, value) VALUES (r.key, v_id::TEXT);
    INSERT INTO public.inventory_batch_balances (batch_id, location_id, quantity)
    VALUES (v_id, v_store, r.qty);
  END LOOP;
  PERFORM set_config('app.stock_apply', 'off', true);
END;
$batches$;

-- Tutup semua sesi kas lama (DB berisi), buka sesi kas uji + sesi kasir.
SELECT pg_temp.sr_close_cash_all((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));

SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value)
SELECT 'r_cash_open', public.cash_session_open('402917', 5000000, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'k_cash_session', value::JSONB #>> '{data,cash_session_id}'
FROM _sr_values WHERE key = 'r_cash_open';

SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'CASHIER'));
INSERT INTO _sr_values (key, value)
SELECT 'r_cs_a1', public.cashier_session_open(
  'srv8a-dev-a1-' || substr(gen_random_uuid()::TEXT, 1, 8), 'Verify 8a A1', 'ua', 'sql')::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'k_cashier_session', value::JSONB #>> '{data,session_id}'
FROM _sr_values WHERE key = 'r_cs_a1';
INSERT INTO _sr_values (key, value)
SELECT 'k_epoch', value::JSONB #>> '{data,epoch}'
FROM _sr_values WHERE key = 'r_cs_a1';

-- ---------------------------------------------------------------------------
-- Penjualan fixture. Semua dibuat lewat sale_create (kecuali S_OWNER oleh
-- OWNER untuk menguji batas kepemilikan kasir).
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
-- p_full: 3.03 kg x 10000 = 30300 -> final 30500 (rounding 200), FIFO 2 dari bf1 + 1.03 bf2.
INSERT INTO _sr_values (key, value)
SELECT 'r_s_full', public.sale_create(
  jsonb_build_array(pg_temp.sr_line((SELECT value::UUID FROM _sr_values WHERE key = 'p_full'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'u_kg'), '3.03')),
  NULL, '{"cash_received":40000}'::JSONB, NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;

-- Approval diskon untuk S_PART (5 pack x 12000 = 60000, diskon 5000).
INSERT INTO _sr_values (key, value)
SELECT 'appr_part_disc', pg_temp.sr_grant(
  (SELECT user_id FROM _sr_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'), '402917', 'DISCOUNT',
  jsonb_build_object('op', 'SALE_DISCOUNT', 'customer_id', NULL,
    'lines', jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _sr_values WHERE key = 'p_part'),
      'unit_id', (SELECT value::UUID FROM _sr_values WHERE key = 'u_pack'),
      'quantity', '5.000', 'discount_amount', 5000))),
  5000);

SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'CASHIER'));
INSERT INTO _sr_values (key, value)
SELECT 'r_s_part', public.sale_create(
  jsonb_build_array(pg_temp.sr_line((SELECT value::UUID FROM _sr_values WHERE key = 'p_part'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'u_pack'), '5', false, 5000)),
  NULL, '{"cash_received":70000}'::JSONB,
  jsonb_build_object('discount_approval_id', (SELECT value::UUID FROM _sr_values WHERE key = 'appr_part_disc')),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'r_s_uns', public.sale_create(
  jsonb_build_array(pg_temp.sr_line((SELECT value::UUID FROM _sr_values WHERE key = 'p_unsell'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'u_kg'), '2')),
  NULL, '{"cash_received":20000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'r_s_mix', public.sale_create(
  jsonb_build_array(pg_temp.sr_line((SELECT value::UUID FROM _sr_values WHERE key = 'p_mixed'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'u_kg'), '4')),
  (SELECT value::UUID FROM _sr_values WHERE key = 'cust_mix'),
  '{"credit":20000,"cash_received":50000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'r_s_fc', public.sale_create(
  jsonb_build_array(pg_temp.sr_line((SELECT value::UUID FROM _sr_values WHERE key = 'p_fullcredit'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'u_kg'), '3')),
  (SELECT value::UUID FROM _sr_values WHERE key = 'cust_fc'),
  '{"credit":30000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'r_s_pay', public.sale_create(
  jsonb_build_array(pg_temp.sr_line((SELECT value::UUID FROM _sr_values WHERE key = 'p_pay'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'u_kg'), '3')),
  (SELECT value::UUID FROM _sr_values WHERE key = 'cust_pay'),
  '{"credit":30000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'r_s_transfer', public.sale_create(
  jsonb_build_array(pg_temp.sr_line((SELECT value::UUID FROM _sr_values WHERE key = 'p_pay'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'u_kg'), '2')),
  NULL, '{"cash_received":20000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'r_s_day', public.sale_create(
  jsonb_build_array(pg_temp.sr_line((SELECT value::UUID FROM _sr_values WHERE key = 'p_day'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'u_kg'), '2')),
  NULL, '{"cash_received":10000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'r_s_void', public.sale_create(
  jsonb_build_array(pg_temp.sr_line((SELECT value::UUID FROM _sr_values WHERE key = 'p_day'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'u_kg'), '1')),
  NULL, '{"cash_received":5000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'r_s_cashier', public.sale_create(
  jsonb_build_array(pg_temp.sr_line((SELECT value::UUID FROM _sr_values WHERE key = 'p_cashier'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'u_kg'), '2')),
  NULL, '{"cash_received":20000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'r_s_atomic', public.sale_create(
  jsonb_build_array(pg_temp.sr_line((SELECT value::UUID FROM _sr_values WHERE key = 'p_atomic'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'u_kg'), '2')),
  NULL, '{"cash_received":20000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'r_s_laci', public.sale_create(
  jsonb_build_array(pg_temp.sr_line((SELECT value::UUID FROM _sr_values WHERE key = 'p_pay'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'u_kg'), '2')),
  NULL, '{"cash_received":20000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;

-- S_OWNER dibuat OWNER: bukan milik kasir.
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value)
SELECT 'r_s_owner', public.sale_create(
  jsonb_build_array(pg_temp.sr_line((SELECT value::UUID FROM _sr_values WHERE key = 'p_atomic'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'u_kg'), '1')),
  NULL, '{"cash_received":10000}'::JSONB, NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;

UPDATE _sr_values SET value = value::JSONB #>> '{data,sale_id}'
WHERE key IN ('r_s_full','r_s_part','r_s_uns','r_s_mix','r_s_fc','r_s_pay',
  'r_s_transfer','r_s_day','r_s_void','r_s_cashier','r_s_atomic','r_s_laci','r_s_owner');
-- Ganti nama kunci r_s_* menjadi s_* berisi UUID.
INSERT INTO _sr_values (key, value)
SELECT substr(key, 3), value FROM _sr_values WHERE key LIKE 'r_s_%';
DELETE FROM _sr_values WHERE key LIKE 'r_s_%';

-- Ubah master harga & HPP p_part setelah penjualan: retur wajib pakai harga asli.
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'ADMIN'));
SELECT public.master_cost_set((SELECT value::UUID FROM _sr_values WHERE key = 'p_part'), 9000, 'uji ubah setelah jual');
SELECT public.master_price_set((SELECT value::UUID FROM _sr_values WHERE key = 'p_part'),
  'NORMAL', (SELECT value::UUID FROM _sr_values WHERE key = 'u_pack'), NULL, 20000, 'uji ubah setelah jual');

INSERT INTO _sr_values (key, value)
SELECT 'base_audit_sale_return', pg_temp.sr_audit_count('SALE_RETURN')::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'cash_before_returns', pg_temp.sr_cash_balance(
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cash_session'))::TEXT;

-- 7. Sanity fixture: 13 penjualan sukses, total uang & stok awal sesuai.
SELECT pg_temp.catat(7, 'Fixture 8a: 13 sale_create sukses; harga p_part asli tetap, master berubah',
  'ok=13; r_full=30500 r_part=55000; p_part price=20000 diskon 5000',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s r_full=%s r_part=%s harga=%s',
    (SELECT count(*) FROM _sr_values WHERE key IN ('s_full','s_part','s_uns','s_mix','s_fc','s_pay',
      's_transfer','s_day','s_void','s_cashier','s_atomic','s_laci','s_owner')
      AND value ~ '^[0-9a-f-]{36}$'),
    pg_temp.sr_sale_field((SELECT value::UUID FROM _sr_values WHERE key = 's_full'), 'total_final'),
    pg_temp.sr_sale_field((SELECT value::UUID FROM _sr_values WHERE key = 's_part'), 'total_final'),
    (SELECT price FROM public.product_prices
      WHERE product_id = (SELECT value::UUID FROM _sr_values WHERE key = 'p_part')
        AND price_type = 'NORMAL'
        AND unit_id = (SELECT value::UUID FROM _sr_values WHERE key = 'u_pack')
        AND is_active = true LIMIT 1)) AS aktual,
    (SELECT count(*) FROM _sr_values WHERE key IN ('s_full','s_part','s_uns','s_mix','s_fc','s_pay',
      's_transfer','s_day','s_void','s_cashier','s_atomic','s_laci','s_owner')
      AND value ~ '^[0-9a-f-]{36}$') = 13
    AND pg_temp.sr_sale_field((SELECT value::UUID FROM _sr_values WHERE key = 's_full'), 'total_final') = '30500'
    AND pg_temp.sr_sale_field((SELECT value::UUID FROM _sr_values WHERE key = 's_part'), 'total_final') = '55000'
    AND pg_temp.sr_sale_field((SELECT value::UUID FROM _sr_values WHERE key = 's_part'), 'total_exact') = '55000' AS ok
) q;

-- Simpan id baris penjualan tiap sale.
INSERT INTO _sr_values (key, value)
SELECT 'it_' || substr(key, 3), pg_temp.sr_sale_item(value::UUID)::TEXT
FROM _sr_values
WHERE key IN ('s_full','s_part','s_uns','s_mix','s_fc','s_pay',
  's_transfer','s_day','s_void','s_cashier','s_atomic','s_laci','s_owner');

-- ---------------------------------------------------------------------------
-- 8-12. S_FULL: preview baca-saja, retur parsial kumulatif, replay/IDE01,
-- retur penutup termasuk pembulatan asli, batch baru = alokasi asli.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value) VALUES
  ('batch_before_pv', pg_temp.sr_batch_count()::TEXT),
  ('mv_before_pv', (SELECT count(*)::TEXT FROM public.stock_movements)),
  ('cash_before_pv', pg_temp.sr_cash_balance((SELECT value::UUID FROM _sr_values WHERE key = 'k_cash_session'))::TEXT);
INSERT INTO _sr_values (key, value)
SELECT 'pv_full1', public.sale_return_preview(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_full'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_full'), '1')),
  'CASH', NULL, NULL)::TEXT;

SELECT pg_temp.catat(8, 'Preview parsial S_FULL baca-saja: refund 10000, tanpa pembulatan, tanpa tulisan',
  'ok refund=10000 rounding=0 cash=10000 full=false; counts tetap',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s refund=%s rounding=%s cash=%s full=%s ret_tetap=%s batch_tetap=%s mv_tetap=%s counter_tetap=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'pv_full1'),
    (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'pv_full1'),
    (SELECT value::JSONB #>> '{data,rounding_refunded}' FROM _sr_values WHERE key = 'pv_full1'),
    (SELECT value::JSONB #>> '{data,payout_amount}' FROM _sr_values WHERE key = 'pv_full1'),
    (SELECT value::JSONB #>> '{data,is_full_return}' FROM _sr_values WHERE key = 'pv_full1'),
    (SELECT count(*) FROM public.sale_returns) = (SELECT value::INT FROM _sr_values WHERE key = 'base_returns'),
    pg_temp.sr_batch_count() = (SELECT value::INT FROM _sr_values WHERE key = 'batch_before_pv'),
    (SELECT count(*) FROM public.stock_movements) = (SELECT value::INT FROM _sr_values WHERE key = 'mv_before_pv'),
    pg_temp.sr_ret_counter() = (SELECT value::INT FROM _sr_values WHERE key = 'base_ret_counter')) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'pv_full1') = 'true'
    AND (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'pv_full1')::BIGINT = 10000
    AND (SELECT value::JSONB #>> '{data,rounding_refunded}' FROM _sr_values WHERE key = 'pv_full1')::BIGINT = 0
    AND (SELECT value::JSONB #>> '{data,payout_amount}' FROM _sr_values WHERE key = 'pv_full1')::BIGINT = 10000
    AND (SELECT value::JSONB #>> '{data,is_full_return}' FROM _sr_values WHERE key = 'pv_full1') = 'false'
    AND (SELECT count(*) FROM public.sale_returns) = (SELECT value::INT FROM _sr_values WHERE key = 'base_returns')
    AND pg_temp.sr_batch_count() = (SELECT value::INT FROM _sr_values WHERE key = 'batch_before_pv')
    AND (SELECT count(*) FROM public.stock_movements) = (SELECT value::INT FROM _sr_values WHERE key = 'mv_before_pv')
    AND pg_temp.sr_ret_counter() = (SELECT value::INT FROM _sr_values WHERE key = 'base_ret_counter') AS ok
) q;
-- ---------------------------------------------------------------------------
-- 9. Retur parsial S_FULL CASH: refund 10000, batch RETURN AVAILABLE HPP &
--    kedaluwarsa asli, laci turun, movement RETURN_IN 1.
-- ---------------------------------------------------------------------------
INSERT INTO _sr_values (key, value) VALUES ('key_full1', gen_random_uuid()::TEXT);
INSERT INTO _sr_values (key, value)
SELECT 'r_full1', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_full'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_full'), '1')),
  'CASH', 'uji retur 8a', NULL,
  (SELECT value::UUID FROM _sr_values WHERE key = 'key_full1'), NULL, NULL)::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'ret_full1', value::JSONB #>> '{data,return_id}' FROM _sr_values WHERE key = 'r_full1';

INSERT INTO _sr_values (key, value) VALUES
  ('ret_count_after_full1', pg_temp.sr_return_count()::TEXT),
  ('item_count_after_full1', pg_temp.sr_item_count()::TEXT),
  ('batch_count_after_full1', pg_temp.sr_batch_count()::TEXT);

SELECT pg_temp.catat(9, 'Retur parsial S_FULL CASH: refund 10000, batch RETURN AVAILABLE HPP & kedaluwarsa asli, laci turun',
  'ok refund=10000 payout=10000 rounding=0 full=false; stok=4.97; batch asli=1; kas turun 10000; mv_in=1',
  format('ok=%s refund=%s payout=%s rounding=%s full=%s stok=%s batch=%s kas_delta=%s mv_in=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_full1'),
    (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_full1'),
    (SELECT value::JSONB #>> '{data,payout_amount}' FROM _sr_values WHERE key = 'r_full1'),
    (SELECT value::JSONB #>> '{data,rounding_refunded}' FROM _sr_values WHERE key = 'r_full1'),
    (SELECT value::JSONB #>> '{data,is_full_return}' FROM _sr_values WHERE key = 'r_full1'),
    pg_temp.sr_prod_qty((SELECT value::UUID FROM _sr_values WHERE key = 'p_full'),
      (SELECT value::UUID FROM _sr_values WHERE key = 'loc_store'), true),
    (SELECT count(*) FROM public.sale_return_allocations sra
      JOIN public.sale_return_items sri ON sri.id = sra.return_item_id
      JOIN public.sale_returns sr ON sr.id = sri.return_id
      WHERE sr.sale_id = (SELECT value::UUID FROM _sr_values WHERE key = 's_full')),
    (SELECT pg_temp.sr_cash_balance((SELECT value::UUID FROM _sr_values WHERE key = 'k_cash_session'))
       - (SELECT value::INT FROM _sr_values WHERE key = 'cash_before_returns')),
    (SELECT count(*) FROM public.stock_movements
      WHERE reference_type = 'SALE_RETURN'
        AND reference_id = (SELECT value FROM _sr_values WHERE key = 'ret_full1')
        AND movement_type = 'RETURN_IN')),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_full1') = 'true'
  AND (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_full1')::BIGINT = 10000
  AND (SELECT value::JSONB #>> '{data,payout_amount}' FROM _sr_values WHERE key = 'r_full1')::BIGINT = 10000
  AND (SELECT value::JSONB #>> '{data,rounding_refunded}' FROM _sr_values WHERE key = 'r_full1')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,is_full_return}' FROM _sr_values WHERE key = 'r_full1') = 'false'
  AND (SELECT value::JSONB #>> '{data,return_number}' FROM _sr_values WHERE key = 'r_full1') ~ '^RET-[0-9]{6}-[0-9]{3,}$'
  AND pg_temp.sr_prod_qty((SELECT value::UUID FROM _sr_values WHERE key = 'p_full'),
      (SELECT value::UUID FROM _sr_values WHERE key = 'loc_store'), true) = 4.970
  AND EXISTS (
    SELECT 1 FROM public.sale_return_allocations sra
    JOIN public.sale_return_items sri ON sri.id = sra.return_item_id
    JOIN public.sale_returns sr ON sr.id = sri.return_id
    JOIN public.inventory_batches nb ON nb.id = sra.new_batch_id
    JOIN public.sale_batch_allocations ba ON ba.id = sra.sale_batch_allocation_id
    JOIN public.inventory_batches ob ON ob.id = ba.batch_id
    WHERE sr.id = (SELECT value::UUID FROM _sr_values WHERE key = 'ret_full1')
      AND sra.quantity = 1.000
      AND nb.source = 'RETURN' AND nb.status = 'AVAILABLE'
      AND nb.source_ref = sr.return_number
      AND nb.unit_cost = ob.unit_cost AND ob.unit_cost = 4000
      AND nb.expires_at = ob.expires_at AND nb.expires_at = DATE '2030-01-15'
      AND nb.quantity_received = 1.000
      AND nb.created_by = (SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'))
  AND pg_temp.sr_cash_balance((SELECT value::UUID FROM _sr_values WHERE key = 'k_cash_session'))
      - (SELECT value::BIGINT FROM _sr_values WHERE key = 'cash_before_returns') = -10000
  AND pg_temp.sr_cash_ref_count('REFUND_CASH', 'SALE_RETURN',
      (SELECT value FROM _sr_values WHERE key = 'ret_full1')) = 1
  AND pg_temp.sr_cash_ref_sum('REFUND_CASH', 'SALE_RETURN',
      (SELECT value FROM _sr_values WHERE key = 'ret_full1')) = 10000
  AND (SELECT count(*) FROM public.stock_movements
      WHERE reference_type = 'SALE_RETURN'
        AND reference_id = (SELECT value FROM _sr_values WHERE key = 'ret_full1')
        AND movement_type = 'RETURN_IN') = 1
  AND (SELECT value::INT FROM _sr_values WHERE key = 'ret_count_after_full1') = (SELECT COUNT(*)::INT FROM public.sale_returns)
  AND pg_temp.sr_sale_field((SELECT value::UUID FROM _sr_values WHERE key = 's_full'), 'status') = 'POSTED');

-- Idempotensi: kunci sama payload sama -> hasil identik, tanpa baris/stok ganda.
INSERT INTO _sr_values (key, value)
SELECT 'r_full1_replay', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_full'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_full'), '1')),
  'CASH', 'uji retur 8a', NULL,
  (SELECT value::UUID FROM _sr_values WHERE key = 'key_full1'), NULL, NULL)::TEXT;
SELECT pg_temp.catat(10, 'Idempotensi: kunci sama payload sama -> hasil identik, tanpa baris/stok ganda',
  'hasil sama persis; ret/item/batch/kas tetap',
  format('identik=%s ret=%s item=%s batch=%s',
    (SELECT value::JSONB FROM _sr_values WHERE key = 'r_full1_replay')
      = (SELECT value::JSONB FROM _sr_values WHERE key = 'r_full1'),
    pg_temp.sr_return_count(), pg_temp.sr_item_count(), pg_temp.sr_batch_count()),
  (SELECT value::JSONB FROM _sr_values WHERE key = 'r_full1_replay')
      = (SELECT value::JSONB FROM _sr_values WHERE key = 'r_full1')
  AND pg_temp.sr_return_count() = (SELECT value::INT FROM _sr_values WHERE key = 'ret_count_after_full1')
  AND pg_temp.sr_item_count() = (SELECT value::INT FROM _sr_values WHERE key = 'item_count_after_full1')
  AND pg_temp.sr_batch_count() = (SELECT value::INT FROM _sr_values WHERE key = 'batch_count_after_full1'));

-- Idempotensi: kunci sama payload beda -> IDE01; tanpa efek.
INSERT INTO _sr_values (key, value)
SELECT 'r_full1_ide', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_full'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_full'), '2')),
  'CASH', 'uji retur 8a', NULL,
  (SELECT value::UUID FROM _sr_values WHERE key = 'key_full1'), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(11, 'Idempotensi: kunci sama payload beda -> IDE01; tanpa efek',
  '{ok:false, IDE01}', (SELECT value::JSONB FROM _sr_values WHERE key = 'r_full1_ide'), 'IDE01');

-- Retur penutup S_FULL: refund 20500 (20300+rounding 200), FULL, batch total 3.03 HPP asli, stok pulih.
INSERT INTO _sr_values (key, value) VALUES ('key_full2', gen_random_uuid()::TEXT);
INSERT INTO _sr_values (key, value)
SELECT 'r_full2', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_full'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_full'), '2.03')),
  'CASH', 'uji retur 8a', NULL,
  (SELECT value::UUID FROM _sr_values WHERE key = 'key_full2'), NULL, NULL)::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'ret_full2', value::JSONB #>> '{data,return_id}' FROM _sr_values WHERE key = 'r_full2';

SELECT pg_temp.catat(12, 'Retur penutup S_FULL: refund 20500 (20300+rounding 200), FULL, batch total 3.03 HPP asli, stok pulih, kas total turun 30500',
  'ok; ret1+ret2 refund=30500; rounding=200; full=true; stok=7.000; batch=3; kas_delta=-30500; RETURN_IN=3',
  format('ok=%s refund=%s rounding=%s full=%s stok=%s batch=%s kas_delta=%s ret_in=%s status=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_full2'),
    (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_full2'),
    (SELECT value::JSONB #>> '{data,rounding_refunded}' FROM _sr_values WHERE key = 'r_full2'),
    (SELECT value::JSONB #>> '{data,is_full_return}' FROM _sr_values WHERE key = 'r_full2'),
    pg_temp.sr_prod_qty((SELECT value::UUID FROM _sr_values WHERE key = 'p_full'),
      (SELECT value::UUID FROM _sr_values WHERE key = 'loc_store'), true),
    (SELECT count(*) FROM public.sale_return_allocations sra
      JOIN public.sale_return_items sri ON sri.id = sra.return_item_id
      JOIN public.sale_returns sr ON sr.id = sri.return_id
      WHERE sr.sale_id = (SELECT value::UUID FROM _sr_values WHERE key = 's_full')),
    (SELECT pg_temp.sr_cash_balance((SELECT value::UUID FROM _sr_values WHERE key = 'k_cash_session'))
       - (SELECT value::INT FROM _sr_values WHERE key = 'cash_before_returns')),
    (SELECT count(*) FROM public.stock_movements
      WHERE reference_type = 'SALE_RETURN'
        AND reference_id IN (SELECT value FROM _sr_values WHERE key IN ('ret_full1','ret_full2'))
        AND movement_type = 'RETURN_IN'),
    (public.sale_get((SELECT value::UUID FROM _sr_values WHERE key = 's_full'))::JSONB #>> '{data,status}')),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_full2') = 'true'
  AND (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_full2')::BIGINT = 20500
  AND (SELECT value::JSONB #>> '{data,rounding_refunded}' FROM _sr_values WHERE key = 'r_full2')::BIGINT = 200
  AND (SELECT value::JSONB #>> '{data,is_full_return}' FROM _sr_values WHERE key = 'r_full2') = 'true'
  AND pg_temp.sr_sale_field((SELECT value::UUID FROM _sr_values WHERE key = 's_full'), 'total_final') = '30500'
  AND (SELECT COALESCE(SUM((value::JSONB #>> '{data,refund_total}')::BIGINT), 0)
       FROM _sr_values WHERE key IN ('r_full1','r_full2')) = 30500
  AND pg_temp.sr_prod_qty((SELECT value::UUID FROM _sr_values WHERE key = 'p_full'),
      (SELECT value::UUID FROM _sr_values WHERE key = 'loc_store'), true) = 7.000
  AND (SELECT count(*) FROM public.sale_return_allocations sra
      JOIN public.sale_return_items sri ON sri.id = sra.return_item_id
      JOIN public.sale_returns sr ON sr.id = sri.return_id
      JOIN public.inventory_batches nb ON nb.id = sra.new_batch_id
      JOIN public.sale_batch_allocations ba ON ba.id = sra.sale_batch_allocation_id
      JOIN public.inventory_batches ob ON ob.id = ba.batch_id
      WHERE sr.sale_id = (SELECT value::UUID FROM _sr_values WHERE key = 's_full')
        AND nb.source = 'RETURN' AND nb.status = 'AVAILABLE'
        AND nb.unit_cost = ob.unit_cost AND nb.expires_at = ob.expires_at
        AND nb.quantity_received = sra.quantity) = 3
  AND (SELECT COALESCE(SUM(sra.quantity), 0) FROM public.sale_return_allocations sra
      JOIN public.sale_return_items sri ON sri.id = sra.return_item_id
      JOIN public.sale_returns sr ON sr.id = sri.return_id
      WHERE sr.sale_id = (SELECT value::UUID FROM _sr_values WHERE key = 's_full')) = 3.030
  AND (SELECT count(DISTINCT nb.id) FROM public.sale_return_allocations sra
      JOIN public.sale_return_items sri ON sri.id = sra.return_item_id
      JOIN public.sale_returns sr ON sr.id = sri.return_id
      JOIN public.inventory_batches nb ON nb.id = sra.new_batch_id
      WHERE sr.sale_id = (SELECT value::UUID FROM _sr_values WHERE key = 's_full') AND nb.status = 'AVAILABLE') = 3
  AND pg_temp.sr_cash_balance((SELECT value::UUID FROM _sr_values WHERE key = 'k_cash_session'))
      - (SELECT value::BIGINT FROM _sr_values WHERE key = 'cash_before_returns') = -30500
  AND (SELECT count(*) FROM public.stock_movements
      WHERE reference_type = 'SALE_RETURN'
        AND reference_id IN (SELECT value FROM _sr_values WHERE key IN ('ret_full1','ret_full2'))
        AND movement_type = 'RETURN_IN') = 3
  AND (public.sale_get((SELECT value::UUID FROM _sr_values WHERE key = 's_full'))::JSONB #>> '{data,status}') = 'POSTED'
  AND (public.sale_get((SELECT value::UUID FROM _sr_values WHERE key = 's_full'))::JSONB #>> '{data,return_status}') = 'FULL'
  AND (public.sale_get((SELECT value::UUID FROM _sr_values WHERE key = 's_full'))::JSONB #>> '{data,lines,0,returned_quantity}') = '3.030');
-- ---------------------------------------------------------------------------
-- 13. Append-only + GUC guard returned_total.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value)
SELECT 'sr13_upd', pg_temp.sr_err(
  'UPDATE public.sale_returns SET reason = ''coba ubah'' WHERE id = ' ||
    quote_literal((SELECT value FROM _sr_values WHERE key = 'ret_full1'))::TEXT,
  '42501');
SELECT pg_temp.catat(13, 'Append-only: UPDATE sale_returns ditolak (42501)',
  (SELECT value::JSONB ->> 'code' FROM _sr_values WHERE key = 'sr13_upd'), 'true')
FROM (SELECT (SELECT value::JSONB ->> 'code' FROM _sr_values WHERE key = 'sr13_upd') = '42501' AS ok) q;

-- Guard returned_total: tanpa GUC ditolak; dengan GUC diizinkan. paid (receivable_pay) tetap hidup.
INSERT INTO _sr_values (key, value)
SELECT 'rcv_mix', id::TEXT FROM public.receivables
WHERE sale_id = (SELECT value::UUID FROM _sr_values WHERE key = 's_mix') LIMIT 1;
INSERT INTO _sr_values (key, value)
SELECT 'rcv_returned_before', returned_total::TEXT FROM public.receivables
WHERE id = (SELECT value::UUID FROM _sr_values WHERE key = 'rcv_mix');
INSERT INTO _sr_values (key, value)
SELECT 'sr13_rcv_noguc', pg_temp.sr_err(
  'UPDATE public.receivables SET returned_total = returned_total + 1000 WHERE id = ' ||
    quote_literal((SELECT value FROM _sr_values WHERE key = 'rcv_mix'))::TEXT,
  '23514');
SELECT pg_temp.catat(13, 'Guard returned_total tanpa GUC ditolak (23514)',
  (SELECT value::JSONB ->> 'code' FROM _sr_values WHERE key = 'sr13_rcv_noguc'), 'true')
FROM (SELECT (SELECT value::JSONB ->> 'code' FROM _sr_values WHERE key = 'sr13_rcv_noguc') = '23514' AS ok) q;

RESET ROLE;
SET LOCAL app.receivable_return = 'on';
UPDATE public.receivables SET returned_total = returned_total + 1000
WHERE id = (SELECT value::UUID FROM _sr_values WHERE key = 'rcv_mix');
INSERT INTO _sr_values (key, value)
SELECT 'rcv_returned_after', returned_total::TEXT FROM public.receivables
WHERE id = (SELECT value::UUID FROM _sr_values WHERE key = 'rcv_mix');
RESET app.receivable_return;
SET LOCAL ROLE authenticated;
SELECT pg_temp.catat(13, 'Guard returned_total dengan GUC on diizinkan; nilai bertambah 1000',
  'returned_total_after=' || (SELECT value::BIGINT FROM _sr_values WHERE key = 'rcv_returned_after'), 'true')
FROM (SELECT (SELECT value::BIGINT FROM _sr_values WHERE key = 'rcv_returned_after')
       - (SELECT value::BIGINT FROM _sr_values WHERE key = 'rcv_returned_before') = 1000 AS ok) q;

-- receivable_pay (paid_total) tetap jalan: tanpa GUC pay ditolak; dengan GUC on diizinkan.
INSERT INTO _sr_values (key, value)
SELECT 'sr13_pay_noguc', pg_temp.sr_err(
  'UPDATE public.receivables SET paid_total = paid_total + 1000 WHERE id = ' ||
    quote_literal((SELECT value FROM _sr_values WHERE key = 'rcv_mix'))::TEXT,
  '23514');
SELECT pg_temp.catat(13, 'Guard paid_total (receivable_pay) tanpa GUC ditolak (23514)',
  (SELECT value::JSONB ->> 'code' FROM _sr_values WHERE key = 'sr13_pay_noguc'), 'true')
FROM (SELECT (SELECT value::JSONB ->> 'code' FROM _sr_values WHERE key = 'sr13_pay_noguc') = '23514' AS ok) q;

RESET ROLE;
SET LOCAL app.receivable_pay = 'on';
INSERT INTO _sr_values (key, value)
SELECT 'rcv_paid_before', paid_total::TEXT FROM public.receivables
WHERE id = (SELECT value::UUID FROM _sr_values WHERE key = 'rcv_mix');
UPDATE public.receivables SET paid_total = paid_total + 1000
WHERE id = (SELECT value::UUID FROM _sr_values WHERE key = 'rcv_mix');
RESET app.receivable_pay;
INSERT INTO _sr_values (key, value)
SELECT 'rcv_paid_after', paid_total::TEXT FROM public.receivables
WHERE id = (SELECT value::UUID FROM _sr_values WHERE key = 'rcv_mix');
SET LOCAL ROLE authenticated;
SELECT pg_temp.catat(13, 'Guard paid_total (receivable_pay) dengan GUC on diizinkan; nilai bertambah 1000',
  format('paid_delta=%s', (SELECT value::BIGINT FROM _sr_values WHERE key = 'rcv_paid_after')
    - (SELECT value::BIGINT FROM _sr_values WHERE key = 'rcv_paid_before')),
  ((SELECT value::BIGINT FROM _sr_values WHERE key = 'rcv_paid_after')
    - (SELECT value::BIGINT FROM _sr_values WHERE key = 'rcv_paid_before') = 1000)::TEXT);

-- Kembalikan receivable ke keadaan asli (transaksi akan di-ROLLBACK, tapi
-- restore untuk konsistensi dalam sesi yang sama).
RESET ROLE;
SET LOCAL app.receivable_return = 'on';
SET LOCAL app.receivable_pay = 'on';
UPDATE public.receivables SET returned_total = (SELECT value::BIGINT FROM _sr_values WHERE key = 'rcv_returned_before')
WHERE id = (SELECT value::UUID FROM _sr_values WHERE key = 'rcv_mix');
UPDATE public.receivables SET paid_total = (SELECT value::BIGINT FROM _sr_values WHERE key = 'rcv_paid_before')
WHERE id = (SELECT value::UUID FROM _sr_values WHERE key = 'rcv_mix');
SET LOCAL ROLE authenticated;

-- ---------------------------------------------------------------------------
-- 14. sale_returnable_get: per baris eligible, sisa retur, batas tanggal, reason_code.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'CASHIER'));
INSERT INTO _sr_values (key, value)
SELECT 'rg_full', public.sale_returnable_get(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_cashier'),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(14, 'sale_returnable_get S_CASHIER: 1 baris, returnable 2.000, eligible true, tanpa HPP',
  format('items=%s eligible=%s returnable=%s unit_price=%s',
    (SELECT value::JSONB #>> '{data,items,0,sale_item_id}' FROM _sr_values WHERE key = 'rg_full'),
    (SELECT value::JSONB #>> '{data,items,0,eligible}' FROM _sr_values WHERE key = 'rg_full'),
    (SELECT value::JSONB #>> '{data,items,0,returnable_quantity}' FROM _sr_values WHERE key = 'rg_full'),
    (SELECT value::JSONB #>> '{data,items,0,unit_price_effective}' FROM _sr_values WHERE key = 'rg_full')),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'rg_full') = 'true'
  AND (SELECT jsonb_array_length(value::JSONB -> 'data' -> 'items') FROM _sr_values WHERE key = 'rg_full') = 1
  AND (SELECT value::JSONB #>> '{data,items,0,eligible}' FROM _sr_values WHERE key = 'rg_full') = 'true'
  AND (SELECT value::JSONB #>> '{data,items,0,returnable_quantity}' FROM _sr_values WHERE key = 'rg_full') = '2.000'
  AND (SELECT value::JSONB #>> '{data,items,0,unit_price_effective}' FROM _sr_values WHERE key = 'rg_full')::NUMERIC = 10000
  AND (SELECT value::JSONB #>> '{data,items,0,loss_amount}' FROM _sr_values WHERE key = 'rg_full') IS NULL);

-- Kasir melihat penjualan bukan miliknya (S_OWNER) -> AUTH2.
INSERT INTO _sr_values (key, value)
SELECT 'rg_owner', public.sale_returnable_get(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_owner'),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(14, 'Kasir lihat penjualan OWNER -> AUTH2',
  '{ok:false, AUTH2}', (SELECT value::JSONB FROM _sr_values WHERE key = 'rg_owner'), 'AUTH2');

-- Tanpa sesi kasir -> MD02.
INSERT INTO _sr_values (key, value)
SELECT 'rg_nosession', public.sale_returnable_get(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_full'), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(14, 'sale_returnable_get tanpa sesi kasir -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sr_values WHERE key = 'rg_nosession'), 'MD02');

-- OWNER boleh lihat semua (termasuk S_OWNER) tanpa sesi kasir.
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value)
SELECT 'rg_owner_as_owner', public.sale_returnable_get(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_owner'), NULL, NULL)::TEXT;
SELECT pg_temp.catat(14, 'OWNER lihat S_OWNER tanpa sesi kasir sukses, eligible true',
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'rg_owner_as_owner'), 'true')
FROM (SELECT (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'rg_owner_as_owner') = 'true'
  AND (SELECT value::JSONB #>> '{data,items,0,eligible}' FROM _sr_values WHERE key = 'rg_owner_as_owner') = 'true' AS ok) q;

-- ---------------------------------------------------------------------------
-- 15. Harga asli dipakai walau harga produk berubah; diskon baris diperhitungkan.
--     p_part: harga diubah 12000->20000/pack setelah jual. Retur 1 pack harus
--     refund 11000 (= line_net 55000 / 5 pack), bukan berdasarkan harga 20000.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value)
SELECT 'r_part1', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_part'),
  jsonb_build_array(pg_temp.sr_item(
    (SELECT value::UUID FROM _sr_values WHERE key = 'it_part'), '1', 'SELLABLE', '2')),
  'CASH', 'uji harga asli + diskon', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'ret_part1', value::JSONB #>> '{data,return_id}' FROM _sr_values WHERE key = 'r_part1';
SELECT pg_temp.catat(15, 'Retur p_part 1 pack: refund 11000 (harga asli 12000, diskon terakumulasi), payout 11000',
  format('refund=%s payout=%s full=%s number=%s',
    (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_part1'),
    (SELECT value::JSONB #>> '{data,payout_amount}' FROM _sr_values WHERE key = 'r_part1'),
    (SELECT value::JSONB #>> '{data,is_full_return}' FROM _sr_values WHERE key = 'r_part1'),
    (SELECT value::JSONB #>> '{data,return_number}' FROM _sr_values WHERE key = 'r_part1')),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_part1') = 'true'
  AND (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_part1')::BIGINT = 11000
  AND (SELECT value::JSONB #>> '{data,payout_amount}' FROM _sr_values WHERE key = 'r_part1')::BIGINT = 11000
  AND (SELECT value::JSONB #>> '{data,credit_reduction}' FROM _sr_values WHERE key = 'r_part1')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,is_full_return}' FROM _sr_values WHERE key = 'r_part1') = 'false'
  AND (SELECT value::JSONB #>> '{data,return_number}' FROM _sr_values WHERE key = 'r_part1') ~ '^RET-[0-9]{6}-[0-9]{3,}$'
  AND (SELECT value::JSONB #>> '{data,items,0,refund_amount}' FROM _sr_values WHERE key = 'r_part1')::BIGINT = 11000
  AND pg_temp.sr_prod_qty((SELECT value::UUID FROM _sr_values WHERE key = 'p_part'),
      (SELECT value::UUID FROM _sr_values WHERE key = 'loc_store'), true) = 12.000);

-- ---------------------------------------------------------------------------
-- 16. Batas hari WIB: hari ke-5 lolos, hari ke-6 -> RET01. p_day dijual hari ini.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
SELECT pg_temp.sr_shift_sold_at((SELECT value::UUID FROM _sr_values WHERE key = 's_day'), 5);
INSERT INTO _sr_values (key, value)
SELECT 'r_day1', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_day'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_day'), '1')),
  'CASH', 'uji batas hari ke-5', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(16, 'Hari ke-5 lolos: retur p_day 1 kg refund 5000',
  format('refund=%s ok=%s', (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_day1'),
    (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_day1')),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_day1') = 'true'
  AND (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_day1')::BIGINT = 5000);

SELECT pg_temp.sr_shift_sold_at((SELECT value::UUID FROM _sr_values WHERE key = 's_day'), 6);
INSERT INTO _sr_values (key, value)
SELECT 'r_day6', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_day'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_day'), '1')),
  'CASH', 'uji batas hari ke-6', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(16, 'Hari ke-6 -> RET01; tanpa efek stok/kas',
  '{ok:false, RET01}', (SELECT value::JSONB FROM _sr_values WHERE key = 'r_day6'), 'RET01');
INSERT INTO _sr_values (key, value)
SELECT 'stock_day_after', pg_temp.sr_prod_qty((SELECT value::UUID FROM _sr_values WHERE key = 'p_day'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'loc_store'), true)::TEXT;
SELECT pg_temp.catat(16, 'Stok p_day tak berubah setelah percobaan hari ke-6 (tetap 9 kg)',
  (SELECT value FROM _sr_values WHERE key = 'stock_day_after'), 'true')
FROM (SELECT (SELECT value::NUMERIC FROM _sr_values WHERE key = 'stock_day_after') = 9 AS ok) q;
-- ---------------------------------------------------------------------------
-- 17. UNSELLABLE: stok tersedia tidak bertambah, batch DAMAGED, loss terisi,
--     refund tetap (hanya OWNER/ADMIN). p_unsell 2 kg x 8000 = 16000, HPP 4000 -> loss 8000.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value)
SELECT 'stock_uns_before', pg_temp.sr_prod_qty((SELECT value::UUID FROM _sr_values WHERE key = 'p_unsell'),
    (SELECT value::UUID FROM _sr_values WHERE key = 'loc_store'), true)::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'r_uns', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_uns'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_uns'), '2', 'UNSELLABLE', '2')),
  'CASH', 'uji retur tidak laku', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'ret_uns', value::JSONB #>> '{data,return_id}' FROM _sr_values WHERE key = 'r_uns';
SELECT pg_temp.catat(17, 'UNSELLABLE OWNER: refund 16000, loss 8000, stok tersedia tetap 8 kg, batch DAMAGED',
  format('refund=%s loss=%s stock=%s',
    (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_uns'),
    (SELECT value::JSONB #>> '{data,loss_amount}' FROM _sr_values WHERE key = 'r_uns'),
    pg_temp.sr_prod_qty((SELECT value::UUID FROM _sr_values WHERE key = 'p_unsell'),
      (SELECT value::UUID FROM _sr_values WHERE key = 'loc_store'), true)),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_uns') = 'true'
  AND (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_uns')::BIGINT = 16000
  AND (SELECT value::JSONB #>> '{data,loss_amount}' FROM _sr_values WHERE key = 'r_uns')::BIGINT = 8000
  AND (SELECT value::JSONB #>> '{data,payout_amount}' FROM _sr_values WHERE key = 'r_uns')::BIGINT = 16000
  AND (SELECT value::JSONB #>> '{data,items,0,loss_amount}' FROM _sr_values WHERE key = 'r_uns')::BIGINT = 8000
  AND (SELECT value::JSONB #>> '{data,items,0,condition}' FROM _sr_values WHERE key = 'r_uns') = 'UNSELLABLE'
  AND pg_temp.sr_prod_qty((SELECT value::UUID FROM _sr_values WHERE key = 'p_unsell'),
      (SELECT value::UUID FROM _sr_values WHERE key = 'loc_store'), true)
    = (SELECT value::NUMERIC FROM _sr_values WHERE key = 'stock_uns_before')
  AND EXISTS (
    SELECT 1 FROM public.sale_return_allocations sra
    JOIN public.sale_return_items sri ON sri.id = sra.return_item_id
    JOIN public.sale_returns sr ON sr.id = sri.return_id
    JOIN public.inventory_batches nb ON nb.id = sra.new_batch_id
    WHERE sr.id = (SELECT value::UUID FROM _sr_values WHERE key = 'ret_uns')
      AND nb.status = 'DAMAGED'));

-- Kasir tidak boleh retur UNSELLABLE (loss/batch hanya OWNER/ADMIN).
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'CASHIER'));
INSERT INTO _sr_values (key, value)
SELECT 'r_uns_cashier', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_uns'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_uns'), '1', 'UNSELLABLE', '1')),
  'CASH', 'uji kasir unsellable', NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(17, 'Kasir retur UNSELLABLE ditolak',
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_uns_cashier'),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_uns_cashier') = 'false');

-- ---------------------------------------------------------------------------
-- 18. Kredit/piutang: credit_reduction dulu, sisa cash_out; status PAID; RCV02.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value)
SELECT 'r_mix1', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_mix'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_mix'), '1')),
  'CASH', 'uji kredit sebagian', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(18, 's_mix retur 1 kg: refund 15000, credit_reduction 15000, payout 0, sisa 4000',
  format('refund=%s cred=%s payout=%s returned=%s remaining=%s',
    (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_mix1'),
    (SELECT value::JSONB #>> '{data,credit_reduction}' FROM _sr_values WHERE key = 'r_mix1'),
    (SELECT value::JSONB #>> '{data,payout_amount}' FROM _sr_values WHERE key = 'r_mix1'),
    pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'returned_total'),
    format('%s',
      (pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'original_amount')::BIGINT
       - pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'paid_total')::BIGINT
       - pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'returned_total')::BIGINT))),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_mix1') = 'true'
  AND (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_mix1')::BIGINT = 15000
  AND (SELECT value::JSONB #>> '{data,credit_reduction}' FROM _sr_values WHERE key = 'r_mix1')::BIGINT = 15000
  AND (SELECT value::JSONB #>> '{data,payout_amount}' FROM _sr_values WHERE key = 'r_mix1')::BIGINT = 0
  AND pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'returned_total')::BIGINT = 15000
  AND (pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'original_amount')::BIGINT
       - pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'paid_total')::BIGINT
       - pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'returned_total')::BIGINT) = 4000
  AND pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'status') = 'OPEN');

INSERT INTO _sr_values (key, value)
SELECT 'r_mix2', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_mix'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_mix'), '1')),
  'CASH', 'uji kredit habis', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(18, 's_mix retur 1 kg lagi: refund 15000, credit_reduction 4000, payout 11000, PAID',
  format('refund=%s cred=%s payout=%s status=%s remaining=%s',
    (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_mix2'),
    (SELECT value::JSONB #>> '{data,credit_reduction}' FROM _sr_values WHERE key = 'r_mix2'),
    (SELECT value::JSONB #>> '{data,payout_amount}' FROM _sr_values WHERE key = 'r_mix2'),
    pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'status'),
    format('%s',
      (pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'original_amount')::BIGINT
       - pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'paid_total')::BIGINT
       - pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'returned_total')::BIGINT))),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_mix2') = 'true'
  AND (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_mix2')::BIGINT = 15000
  AND (SELECT value::JSONB #>> '{data,credit_reduction}' FROM _sr_values WHERE key = 'r_mix2')::BIGINT = 4000
  AND (SELECT value::JSONB #>> '{data,payout_amount}' FROM _sr_values WHERE key = 'r_mix2')::BIGINT = 11000
  AND pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'returned_total')::BIGINT = 19000
  AND pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'status') = 'PAID'
  AND (pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'original_amount')::BIGINT
       - pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'paid_total')::BIGINT
       - pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_mix'), 'returned_total')::BIGINT) = 0);

INSERT INTO _sr_values (key, value)
SELECT 'r_fc1', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_fc'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_fc'), '3')),
  'CASH', 'uji kredit penuh', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(18, 's_fc retur penuh: refund 30000, credit_reduction 30000, payout 0, PAID',
  format('refund=%s cred=%s payout=%s status=%s',
    (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_fc1'),
    (SELECT value::JSONB #>> '{data,credit_reduction}' FROM _sr_values WHERE key = 'r_fc1'),
    (SELECT value::JSONB #>> '{data,payout_amount}' FROM _sr_values WHERE key = 'r_fc1'),
    pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_fc'), 'status')),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_fc1') = 'true'
  AND (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_fc1')::BIGINT = 30000
  AND (SELECT value::JSONB #>> '{data,credit_reduction}' FROM _sr_values WHERE key = 'r_fc1')::BIGINT = 30000
  AND (SELECT value::JSONB #>> '{data,payout_amount}' FROM _sr_values WHERE key = 'r_fc1')::BIGINT = 0
  AND pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_fc'), 'status') = 'PAID'
  AND pg_temp.sr_rcv_field((SELECT value::UUID FROM _sr_values WHERE key = 's_fc'), 'returned_total')::BIGINT = 30000);

-- RCV02: pembayaran melebihi sisa setelah retur.
INSERT INTO _sr_values (key, value)
SELECT 'rcv_pay_rcv02', pg_temp.sr_err(
  'SELECT public.receivable_payment_record(' ||
    quote_literal((SELECT id FROM public.receivables
      WHERE sale_id = (SELECT value::UUID FROM _sr_values WHERE key = 's_fc') LIMIT 1))::TEXT || ', ' ||
    quote_literal((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'))::TEXT || ', 1000, ''TEST'')',
  'RCV02');
SELECT pg_temp.catat(18, 'RCV02: pembayaran melebihi sisa piutang setelah retur ditolak',
  (SELECT value::JSONB ->> 'code' FROM _sr_values WHERE key = 'rcv_pay_rcv02'), 'true')
FROM (SELECT (SELECT value::JSONB ->> 'code' FROM _sr_values WHERE key = 'rcv_pay_rcv02') = 'RCV02' AS ok) q;
-- ---------------------------------------------------------------------------
-- 19. TRANSFER tak sentuh laci; CASH tanpa sesi OPEN CSH03; CSH02 tanpa efek.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value)
SELECT 'cash_before_t', pg_temp.sr_cash_balance((SELECT value::UUID FROM _sr_values WHERE key = 'k_cash_session'))::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'r_transfer', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_transfer'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_transfer'), '2')),
  'TRANSFER', 'uji transfer tanpa kas', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(19, 'TRANSFER retur penuh: refund 20000, payout 20000, session NULL, saldo tak berubah',
  format('refund=%s payout=%s session=%s saldo=%s',
    (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_transfer'),
    (SELECT value::JSONB #>> '{data,payout_amount}' FROM _sr_values WHERE key = 'r_transfer'),
    (SELECT value::JSONB #>> '{data,cash_session_id}' FROM _sr_values WHERE key = 'r_transfer'),
    pg_temp.sr_cash_balance((SELECT value::UUID FROM _sr_values WHERE key = 'k_cash_session'))),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_transfer') = 'true'
  AND (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_transfer')::BIGINT = 20000
  AND (SELECT value::JSONB #>> '{data,payout_amount}' FROM _sr_values WHERE key = 'r_transfer')::BIGINT = 20000
  AND (SELECT value::JSONB #>> '{data,cash_session_id}' FROM _sr_values WHERE key = 'r_transfer') IS NULL
  AND pg_temp.sr_cash_balance((SELECT value::UUID FROM _sr_values WHERE key = 'k_cash_session'))
    = (SELECT value::BIGINT FROM _sr_values WHERE key = 'cash_before_t')
  AND NOT EXISTS (
    SELECT 1 FROM public.cash_movements
    WHERE ref_type = 'SALE_RETURN' AND ref_id = (SELECT value::JSONB #>> '{data,return_id}' FROM _sr_values WHERE key = 'r_transfer')));

-- Tutup sesi kas -> CASH retur ditolak CSH03, tidak ada efek.
SELECT pg_temp.sr_close_cash_all((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value)
SELECT 'r_csh03', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_cashier'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_cashier'), '1')),
  'CASH', 'uji CSH03', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(19, 'CASH tanpa sesi OPEN -> CSH03; tanpa efek',
  '{ok:false, CSH03}', (SELECT value::JSONB FROM _sr_values WHERE key = 'r_csh03'), 'CSH03');

-- Buka sesi kas kecil (1000) -> CASH retur cash_out melebihi saldo -> CSH02; tidak ada efek.
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value)
SELECT 'r_cash_small', public.cash_session_open('402917', 1000, gen_random_uuid(), NULL, NULL)::TEXT;
-- Verifikasi sesi kas benar-benar terbuka (cari sesi OPEN)
INSERT INTO _sr_values (key, value)
SELECT 'k_cash_small_open', (
  SELECT id::TEXT FROM public.cash_sessions
  WHERE status = 'OPEN'
  ORDER BY opened_at DESC, id
  LIMIT 1);
INSERT INTO _sr_values (key, value)
SELECT 'k_cash_small', value::JSONB #>> '{data,cash_session_id}' FROM _sr_values WHERE key = 'r_cash_small';
INSERT INTO _sr_values (key, value)
SELECT 'ret_count_before_csh02', pg_temp.sr_return_count()::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'r_csh02', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_cashier'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_cashier'), '1')),
  'CASH', 'uji CSH02', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(19, 'CASH saldo kurang -> CSH02; return/item/kas tak bertambah',
  '{ok:false, CSH02}', (SELECT value::JSONB FROM _sr_values WHERE key = 'r_csh02'), 'CSH02');
INSERT INTO _sr_values (key, value)
SELECT 'ret_count_after_csh02', pg_temp.sr_return_count()::TEXT;
SELECT pg_temp.catat(19, 'CSH02 tanpa efek: jumlah retur sama',
  (SELECT value::INT FROM _sr_values WHERE key = 'ret_count_after_csh02')::TEXT, 'true')
FROM (SELECT (SELECT value::INT FROM _sr_values WHERE key = 'ret_count_after_csh02')
       = (SELECT value::INT FROM _sr_values WHERE key = 'ret_count_before_csh02') AS ok) q;

-- Tutup sesi kas kecil, buka kembali sesi utama OWNER (saldo terkendali).
SELECT pg_temp.sr_close_cash_all((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value)
SELECT 'r_cash_reopen', public.cash_session_open('402917', 5000000, gen_random_uuid(), NULL, NULL)::TEXT;
UPDATE _sr_values SET value = (SELECT value::JSONB #>> '{data,cash_session_id}' FROM _sr_values WHERE key = 'r_cash_reopen') WHERE key = 'k_cash_session';

-- ---------------------------------------------------------------------------
-- 21. OWNER/ADMIN tanpa approval sukses; validasi RET04 (alasan/metode/kondisi);
--     VOIDED -> RET03.
-- ---------------------------------------------------------------------------
-- Sesi kas utama OWNER dari r_cash_reopen tetap OPEN untuk refund CASH.
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value)
SELECT 'r_owner_noappr', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_atomic'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_atomic'), '1')),
  'CASH', 'uji owner tanpa approval', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(21, 'OWNER retur tanpa approval sukses: refund 10000',
  format('refund=%s ok=%s', (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_owner_noappr'),
    (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_owner_noappr')),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_owner_noappr') = 'true'
  AND (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_owner_noappr')::BIGINT = 10000);

SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'ADMIN'));
INSERT INTO _sr_values (key, value)
SELECT 'r_admin_noappr', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_atomic'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_atomic'), '1')),
  'CASH', 'uji admin tanpa approval', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(21, 'ADMIN retur tanpa approval sukses',
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_admin_noappr'), 'true')
FROM (SELECT (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_admin_noappr') = 'true' AS ok) q;

-- Alasan < 3 karakter -> RET04.
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value)
SELECT 'r_alasan', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_atomic'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_atomic'), '1')),
  'CASH', 'ab', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(21, 'Alasan <3 karakter -> RET04',
  '{ok:false, RET04}', (SELECT value::JSONB FROM _sr_values WHERE key = 'r_alasan'), 'RET04');

-- Metode salah -> RET04.
INSERT INTO _sr_values (key, value)
SELECT 'r_metode', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_atomic'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_atomic'), '1')),
  'CEK', 'uji metode salah', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(21, 'Metode tidak valid -> RET04',
  '{ok:false, RET04}', (SELECT value::JSONB FROM _sr_values WHERE key = 'r_metode'), 'RET04');

-- Kondisi salah -> RET04.
INSERT INTO _sr_values (key, value)
SELECT 'r_kondisi', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_atomic'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_atomic'), '1', 'RUSAK')),
  'CASH', 'uji kondisi salah', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(21, 'Kondisi tidak valid -> RET04',
  '{ok:false, RET04}', (SELECT value::JSONB FROM _sr_values WHERE key = 'r_kondisi'), 'RET04');

-- VOIDED -> RET03.
SELECT pg_temp.sr_set_sale_status((SELECT value::UUID FROM _sr_values WHERE key = 's_void'), 'VOIDED');
INSERT INTO _sr_values (key, value)
SELECT 'r_void', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_void'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_void'), '1')),
  'CASH', 'uji voided', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(21, 'Penjualan VOIDED -> RET03',
  '{ok:false, RET03}', (SELECT value::JSONB FROM _sr_values WHERE key = 'r_void'), 'RET03');

-- ---------------------------------------------------------------------------
-- 22. Preview konsisten dengan create & tidak menulis (p_part, sisa 4 kg).
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value) VALUES
  ('batch_before_pv2', pg_temp.sr_batch_count()::TEXT),
  ('mv_before_pv2', (SELECT count(*)::TEXT FROM public.stock_movements)),
  ('ret_before_pv2', pg_temp.sr_return_count()::TEXT);
INSERT INTO _sr_values (key, value)
SELECT 'pv_part1', public.sale_return_preview(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_part'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_part'), '1', 'SELLABLE', '2')),
  'CASH', NULL, NULL)::TEXT;
SELECT pg_temp.catat(22, 'Preview p_part 1 pack: refund 11000, read-only (counts tak berubah)',
  format('refund=%s ok=%s ret_tetap=%s batch_tetap=%s mv_tetap=%s',
    (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'pv_part1'),
    (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'pv_part1'),
    (SELECT count(*) FROM public.sale_returns) = (SELECT value::INT FROM _sr_values WHERE key = 'ret_before_pv2'),
    pg_temp.sr_batch_count() = (SELECT value::INT FROM _sr_values WHERE key = 'batch_before_pv2'),
    (SELECT count(*) FROM public.stock_movements) = (SELECT value::INT FROM _sr_values WHERE key = 'mv_before_pv2')),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'pv_part1') = 'true'
  AND (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'pv_part1')::BIGINT = 11000
  AND (SELECT count(*) FROM public.sale_returns) = (SELECT value::INT FROM _sr_values WHERE key = 'ret_before_pv2')
  AND pg_temp.sr_batch_count() = (SELECT value::INT FROM _sr_values WHERE key = 'batch_before_pv2')
  AND (SELECT count(*) FROM public.stock_movements) = (SELECT value::INT FROM _sr_values WHERE key = 'mv_before_pv2'));

INSERT INTO _sr_values (key, value) VALUES ('key_part2', gen_random_uuid()::TEXT);
-- Sesi kas OPEN dari r_cash_reopen tetap tersedia untuk refund CASH.
INSERT INTO _sr_values (key, value)
SELECT 'r_part2', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_part'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_part'), '1', 'SELLABLE', '2')),
  'CASH', 'uji preview==create', NULL,
  (SELECT value::UUID FROM _sr_values WHERE key = 'key_part2'), NULL, NULL)::TEXT;
SELECT pg_temp.catat(22, 'Create p_part 1 pack identik preview: refund 11000',
  format('refund=%s preview_refund=%s',
    (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_part2'),
    (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'pv_part1')),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_part2') = 'true'
  AND (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_part2')
    = (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'pv_part1'));

-- ---------------------------------------------------------------------------
-- 23. Dua create berurutan baris sama -> sisa habis, kedua RET02.
-- ---------------------------------------------------------------------------
-- Sesi kas OPEN dari r_cash_reopen tetap tersedia untuk refund CASH.
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value)
SELECT 'r_mix3', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_mix'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_mix'), '2')),
  'CASH', 'uji sisa habis', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(23, 's_mix retur 2 kg (habiskan sisa): refund 30000, ok',
  format('refund=%s ok=%s', (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_mix3'),
    (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_mix3')),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'r_mix3') = 'true'
  AND (SELECT value::JSONB #>> '{data,refund_total}' FROM _sr_values WHERE key = 'r_mix3')::BIGINT = 30000
  AND (SELECT value::JSONB #>> '{data,is_full_return}' FROM _sr_values WHERE key = 'r_mix3') = 'true');

-- Sesi kas OPEN tetap ada untuk validasi RET02 (tidak perlu sesi baru).
INSERT INTO _sr_values (key, value)
SELECT 'r_mix4', public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_mix'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_mix'), '1')),
  'CASH', 'uji RET02 sisa habis', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(23, 's_mix sisa 0 -> RET02',
  '{ok:false, RET02}', (SELECT value::JSONB FROM _sr_values WHERE key = 'r_mix4'), 'RET02');

-- ---------------------------------------------------------------------------
-- 24. Audit SALE_RETURN tanpa PIN/HPP.
-- ---------------------------------------------------------------------------
INSERT INTO _sr_values (key, value)
SELECT 'audit_after', pg_temp.sr_audit_count('SALE_RETURN')::TEXT;
SELECT pg_temp.catat(24, 'Audit SALE RETURN bertambah dari baseline',
  format('base=%s after=%s', (SELECT value FROM _sr_values WHERE key = 'base_audit_sale_return'),
    (SELECT value FROM _sr_values WHERE key = 'audit_after')),
  (SELECT value::INT FROM _sr_values WHERE key = 'audit_after')
    > (SELECT value::INT FROM _sr_values WHERE key = 'base_audit_sale_return'));
SELECT pg_temp.catat(24, 'Audit SALE_RETURN tidak bocorkan HPP/PIN',
  h.leak_count::TEXT, h.leak_count = 0)
FROM (SELECT count(*) AS leak_count FROM public.audit_logs
   WHERE action = 'SALE_RETURN'
     AND (new_values ? 'cogs_amount' OR new_values ? 'pin'
          OR old_values ? 'cogs_amount' OR old_values ? 'pin')) h;

-- ---------------------------------------------------------------------------
-- 25. sale_return_get / sale_return_list: manager vs kasir.
--     Aturan tahap 4: kasir melihat retur SEMUA penjual dalam 7 hari
--     (acuan sold_at), tetap tanpa loss_amount/alokasi/HPP.
--     OWNER membuat return atas s_cashier terlebih dahulu agar kasir punya
--     return yang boleh dilihat, plus return atas S_OWNER (penjual lain).
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
INSERT INTO _sr_values (key, value)
SELECT 'ret_cashier_own', (public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_cashier'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_cashier'), '1')),
  'TRANSFER', 'return milik kasir untuk tes 25', NULL, gen_random_uuid(),
  NULL, NULL)::JSONB #>> '{data,return_id}')::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'ret_owner_by_owner', (public.sale_return_create(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_owner'),
  jsonb_build_array(pg_temp.sr_item((SELECT value::UUID FROM _sr_values WHERE key = 'it_owner'), '1')),
  'TRANSFER', 'return penjual OWNER untuk tes 25', NULL, gen_random_uuid(),
  NULL, NULL)::JSONB #>> '{data,return_id}')::TEXT;

INSERT INTO _sr_values (key, value)
SELECT 'get_mgr', public.sale_return_get(
  (SELECT value::UUID FROM _sr_values WHERE key = 'ret_cashier_own'), NULL, NULL)::TEXT;
SELECT pg_temp.catat(25, 'Manager get return: data.items berisi loss_amount + alokasi',
  format('ok=%s items=%s data_loss=%s item_loss=%s alloc=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'get_mgr'),
    jsonb_array_length((SELECT value::JSONB -> 'data' -> 'items' FROM _sr_values WHERE key = 'get_mgr')),
    (SELECT (value::JSONB -> 'data') ? 'loss_amount' FROM _sr_values WHERE key = 'get_mgr'),
    (SELECT (value::JSONB #> '{data,items,0}') ? 'loss_amount' FROM _sr_values WHERE key = 'get_mgr'),
    jsonb_array_length((SELECT value::JSONB -> 'data' -> 'items' -> 0 -> 'allocations' FROM _sr_values WHERE key = 'get_mgr'))),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'get_mgr') = 'true'
  AND (SELECT jsonb_array_length(value::JSONB -> 'data' -> 'items') FROM _sr_values WHERE key = 'get_mgr') = 1
  AND (SELECT (value::JSONB -> 'data') ? 'loss_amount' FROM _sr_values WHERE key = 'get_mgr')
  AND (SELECT (value::JSONB #> '{data,items,0}') ? 'loss_amount' FROM _sr_values WHERE key = 'get_mgr')
  AND (SELECT (value::JSONB #> '{data,items,0}') ? 'allocations' FROM _sr_values WHERE key = 'get_mgr')
  AND (SELECT value::JSONB #>> '{data,items,0,loss_amount}' FROM _sr_values WHERE key = 'get_mgr')::BIGINT = 0
  AND COALESCE(jsonb_array_length((SELECT value::JSONB -> 'data' -> 'items' -> 0 -> 'allocations' FROM _sr_values WHERE key = 'get_mgr')), 0) = 1);

SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'CASHIER'));
INSERT INTO _sr_values (key, value)
SELECT 'get_cashier', public.sale_return_get(
  (SELECT value::UUID FROM _sr_values WHERE key = 'ret_cashier_own'),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(25, 'Kasir get return sendiri: ok, data.items ada, tanpa loss/alokasi/unit_cost',
  format('ok=%s items=%s loss_key=%s item_cost_keys=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'get_cashier'),
    jsonb_array_length((SELECT value::JSONB -> 'data' -> 'items' FROM _sr_values WHERE key = 'get_cashier')),
    (SELECT (value::JSONB -> 'data') ? 'loss_amount' FROM _sr_values WHERE key = 'get_cashier'),
    (SELECT count(*) FROM jsonb_object_keys(
      (SELECT value::JSONB #> '{data,items,0}' FROM _sr_values WHERE key = 'get_cashier')) k
      WHERE k IN ('loss_amount','allocations','unit_cost'))),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'get_cashier') = 'true'
  AND (SELECT jsonb_array_length(value::JSONB -> 'data' -> 'items') FROM _sr_values WHERE key = 'get_cashier') = 1
  AND NOT ((SELECT value::JSONB -> 'data' FROM _sr_values WHERE key = 'get_cashier') ? 'loss_amount')
  AND (SELECT count(*) FROM jsonb_object_keys(
      (SELECT value::JSONB #> '{data,items,0}' FROM _sr_values WHERE key = 'get_cashier')) k
      WHERE k IN ('loss_amount','allocations','unit_cost')) = 0);

INSERT INTO _sr_values (key, value)
SELECT 'list_cashier', public.sale_return_list(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_cashier'), NULL, NULL, 50, 0,
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(25, 'Kasir list s_cashier: 1 retur, tanpa loss_amount',
  format('ok=%s rows=%s loss_key=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'list_cashier'),
    jsonb_array_length((SELECT value::JSONB -> 'data' -> 'items' FROM _sr_values WHERE key = 'list_cashier')),
    (SELECT count(*) FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _sr_values WHERE key = 'list_cashier')) e
      WHERE e ? 'loss_amount')),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'list_cashier') = 'true'
  AND jsonb_array_length((SELECT value::JSONB -> 'data' -> 'items' FROM _sr_values WHERE key = 'list_cashier')) = 1
  AND (SELECT count(*) FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _sr_values WHERE key = 'list_cashier')) e
      WHERE e ? 'loss_amount') = 0);

-- Aturan tahap 4: kasir boleh get/list retur atas penjualan penjual lain
-- (S_OWNER milik OWNER) dalam 7 hari, tetap tanpa kunci biaya.
INSERT INTO _sr_values (key, value)
SELECT 'get_cashier_other', public.sale_return_get(
  (SELECT value::UUID FROM _sr_values WHERE key = 'ret_owner_by_owner'),
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sr_values (key, value)
SELECT 'list_cashier_other', public.sale_return_list(
  (SELECT value::UUID FROM _sr_values WHERE key = 's_owner'), NULL, NULL, 50, 0,
  (SELECT value::UUID FROM _sr_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sr_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(25, 'Kasir get/list retur penjual lain (S_OWNER milik OWNER): ok, tanpa loss/alokasi',
  format('get=%s sale_cocok=%s get_cost=%s list=%s rows=%s list_cost=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'get_cashier_other'),
    (SELECT value::JSONB #>> '{data,sale_id}' FROM _sr_values WHERE key = 'get_cashier_other')
      = (SELECT value FROM _sr_values WHERE key = 's_owner'),
    (SELECT value::JSONB #>> '{data,items,0,loss_amount}' FROM _sr_values WHERE key = 'get_cashier_other'),
    (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'list_cashier_other'),
    jsonb_array_length((SELECT value::JSONB -> 'data' -> 'items' FROM _sr_values WHERE key = 'list_cashier_other')),
    (SELECT count(*) FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _sr_values WHERE key = 'list_cashier_other')) e
      WHERE e ? 'loss_amount')),
  (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'get_cashier_other') = 'true'
  AND (SELECT value::JSONB #>> '{data,sale_id}' FROM _sr_values WHERE key = 'get_cashier_other')
      = (SELECT value FROM _sr_values WHERE key = 's_owner')
  AND NOT ((SELECT value::JSONB -> 'data' FROM _sr_values WHERE key = 'get_cashier_other') ? 'loss_amount')
  AND NOT ((SELECT value::JSONB #> '{data,items,0}' FROM _sr_values WHERE key = 'get_cashier_other')
      ?| ARRAY['loss_amount','allocations','unit_cost'])
  AND (SELECT value::JSONB ->> 'ok' FROM _sr_values WHERE key = 'list_cashier_other') = 'true'
  AND jsonb_array_length((SELECT value::JSONB -> 'data' -> 'items' FROM _sr_values WHERE key = 'list_cashier_other')) = 1
  AND (SELECT count(*) FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _sr_values WHERE key = 'list_cashier_other')) e
      WHERE e ? 'loss_amount') = 0);

-- ---------------------------------------------------------------------------
-- 26. Baseline data lama tidak rusak + RINGKASAN + penutup.
-- ---------------------------------------------------------------------------
-- RLS blokir SELECT untuk non-OWNER; paksa OWNER agar bisa melihat tabel utama.
SELECT pg_temp.set_claims((SELECT user_id FROM _sr_fixture WHERE label = 'OWNER'));
SELECT pg_temp.catat(26, 'Baseline data lama utuh: penjualan +13, item +13, retur +15, batch bertambah',
  format('sales=%s(+%s) items=%s(+%s) returns=%s(+%s) ret_items=%s(+%s) batches=%s(+%s)',
    (SELECT count(*) FROM public.sales),
    (SELECT count(*)::INT FROM public.sales) - (SELECT value::INT FROM _sr_values WHERE key = 'base_sales'),
    (SELECT count(*) FROM public.sale_items),
    (SELECT count(*)::INT FROM public.sale_items) - (SELECT value::INT FROM _sr_values WHERE key = 'base_sale_items'),
    (SELECT count(*) FROM public.sale_returns),
    (SELECT count(*)::INT FROM public.sale_returns) - (SELECT value::INT FROM _sr_values WHERE key = 'base_returns'),
    (SELECT count(*) FROM public.sale_return_items),
    (SELECT count(*)::INT FROM public.sale_return_items) - (SELECT value::INT FROM _sr_values WHERE key = 'base_return_items'),
    (SELECT count(*) FROM public.inventory_batches),
    (SELECT count(*)::INT FROM public.inventory_batches) - (SELECT value::INT FROM _sr_values WHERE key = 'base_batches')),
  (SELECT count(*) FROM public.sales)
      = (SELECT value::INT FROM _sr_values WHERE key = 'base_sales') + 13
  AND (SELECT count(*) FROM public.sale_items)
      = (SELECT value::INT FROM _sr_values WHERE key = 'base_sale_items') + 13
  AND (SELECT count(*) FROM public.sale_returns)
      = (SELECT value::INT FROM _sr_values WHERE key = 'base_returns') + 15
  AND (SELECT count(*) FROM public.sale_return_items)
      = (SELECT value::INT FROM _sr_values WHERE key = 'base_return_items') + 15
  AND (SELECT count(*) FROM public.inventory_batches)
      >= (SELECT value::INT FROM _sr_values WHERE key = 'base_batches') + 12);

-- RINGKASAN akhir (seluruhnya di dalam transaksi yang akan di-ROLLBACK).
INSERT INTO pg_temp._verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT 199, 'RINGKASAN', '0 gagal',
  format('%s lulus, %s gagal, %s total',
    count(*) FILTER (WHERE lulus),
    count(*) FILTER (WHERE lulus IS DISTINCT FROM TRUE),
    count(*)),
  count(*) FILTER (WHERE lulus IS DISTINCT FROM TRUE) = 0 AND count(*) > 0
FROM pg_temp._verifikasi
WHERE urut < 199;

-- Tampilkan semua hasil verifikasi.
SELECT urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus
FROM pg_temp._verifikasi ORDER BY urut;

RESET ROLE;
ROLLBACK;

