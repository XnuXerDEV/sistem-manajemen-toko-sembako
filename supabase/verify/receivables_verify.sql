-- ============================================================================
-- supabase/verify/receivables_verify.sql
-- Tahap 7d: verifikasi penjualan kredit dan pembayaran piutang pelanggan.
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- PIN contoh adalah PIN uji sekali pakai di dalam transaksi yang di-ROLLBACK.
-- Pemeriksaan 7 hari menggeser sold_at lewat helper yang menonaktifkan trigger
-- append-only sales SEMENTARA di dalam transaksi uji (di-ROLLBACK seluruhnya).
-- Uji atomisitas persetujuan memakai trigger sementara yang sengaja gagal.
-- Hasil akhir: satu tabel pemeriksaan | hasil_diharapkan | hasil_aktual | lulus.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut INTEGER PRIMARY KEY,
  pemeriksaan TEXT NOT NULL,
  hasil_diharapkan TEXT NOT NULL,
  hasil_aktual TEXT,
  lulus BOOLEAN
) ON COMMIT DROP;
CREATE TEMP TABLE _rv_fixture (
  label TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _rv_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _rv_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE ON _rv_values TO authenticated;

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
CREATE OR REPLACE FUNCTION pg_temp.rv_line(
  p_product UUID, p_unit UUID, p_quantity TEXT,
  p_use_wholesale BOOLEAN DEFAULT false, p_discount BIGINT DEFAULT 0
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product, 'unit_id', p_unit, 'quantity', p_quantity,
    'use_wholesale', p_use_wholesale, 'discount_amount', p_discount)
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_grant(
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
CREATE OR REPLACE FUNCTION pg_temp.rv_err(p_sql TEXT)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  EXECUTE p_sql;
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE;
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_pay_update(p_id UUID, p_paid BIGINT, p_status TEXT)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  PERFORM set_config('app.receivable_pay', 'on', true);
  UPDATE public.receivables SET paid_total = p_paid, status = p_status WHERE id = p_id;
  PERFORM set_config('app.receivable_pay', 'off', true);
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE;
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_shift_sold_at(p_sale UUID, p_days INTEGER)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  ALTER TABLE public.sales DISABLE TRIGGER trg_sales_append_only;
  UPDATE public.sales
  SET sold_at = clock_timestamp() - (p_days || ' days')::INTERVAL
  WHERE id = p_sale;
  ALTER TABLE public.sales ENABLE TRIGGER trg_sales_append_only;
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_sale_field(p_sale UUID, p_field TEXT)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT to_jsonb(s) ->> p_field FROM public.sales s WHERE s.id = p_sale
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_rcv_field(p_sale UUID, p_field TEXT)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT to_jsonb(r) ->> p_field FROM public.receivables r WHERE r.sale_id = p_sale
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_rcv_count(p_sale UUID)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.receivables WHERE sale_id = p_sale
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_payment_methods(p_sale UUID)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(string_agg(method || ':' || amount, ',' ORDER BY method), '')
  FROM public.sale_payments WHERE sale_id = p_sale
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_payments_sum(p_sale UUID)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(amount), 0)::BIGINT FROM public.sale_payments WHERE sale_id = p_sale
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_payment_count(p_customer UUID)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.receivable_payments WHERE customer_id = p_customer
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_paid_by_rows(p_receivable UUID)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(amount), 0)::BIGINT
  FROM public.receivable_payments WHERE receivable_id = p_receivable
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_group_rows(p_group UUID)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.receivable_payments WHERE payment_group_id = p_group
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_group_numbers(p_group UUID)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(string_agg(DISTINCT payment_number, ','), '')
  FROM public.receivable_payments WHERE payment_group_id = p_group
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_open_count(p_customer UUID)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.receivables
  WHERE customer_id = p_customer AND paid_total < original_amount
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_outstanding(p_customer UUID)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(original_amount - paid_total), 0)::BIGINT
  FROM public.receivables
  WHERE customer_id = p_customer AND paid_total < original_amount
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_cash_sum(p_session UUID)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(CASE WHEN direction = 'IN' THEN amount ELSE -amount END), 0)::BIGINT
  FROM public.cash_movements WHERE cash_session_id = p_session
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_cash_kind_count(p_kind TEXT, p_ref TEXT)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.cash_movements
  WHERE kind = p_kind AND ref_type = 'RECEIVABLE_PAYMENT' AND ref_id = p_ref
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_cash_kind_sum(p_kind TEXT, p_ref TEXT)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(amount), 0)::BIGINT FROM public.cash_movements
  WHERE kind = p_kind AND ref_type = 'RECEIVABLE_PAYMENT' AND ref_id = p_ref
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_rcp_counter()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE((SELECT last_value FROM public.stock_document_counters
    WHERE prefix = 'RCP'
      AND period = to_char(clock_timestamp() AT TIME ZONE 'Asia/Jakarta', 'YYYYMM')), 0)
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_audit_count(p_action TEXT)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.audit_logs WHERE action = p_action
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_audit_leak(p_sample TEXT)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.audit_logs
  WHERE (COALESCE(old_values::TEXT, '') || COALESCE(new_values::TEXT, '')
      || COALESCE(reason, '') || COALESCE(metadata::TEXT, '')) LIKE '%' || p_sample || '%'
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_sales_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sales
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_profit_sum()
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(si.line_net - si.cogs_amount), 0)::BIGINT FROM public.sale_items si
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_appr_consumed(p_id UUID)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT consumed_at IS NOT NULL FROM public.approval_grants WHERE id = p_id
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_appr_ref(p_id UUID)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT consumed_by_ref FROM public.approval_grants WHERE id = p_id
$$;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.set_claims(UUID, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_line(UUID, UUID, TEXT, BOOLEAN, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_grant(UUID, UUID, TEXT, TEXT, JSONB, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_err(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_pay_update(UUID, BIGINT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_shift_sold_at(UUID, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_sale_field(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_rcv_field(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_rcv_count(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_payment_methods(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_payments_sum(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_payment_count(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_paid_by_rows(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_group_rows(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_group_numbers(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_open_count(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_outstanding(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_cash_sum(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_cash_kind_count(TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_cash_kind_sum(TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_rcp_counter() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_audit_count(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_audit_leak(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_sales_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_profit_sum() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_appr_consumed(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_appr_ref(UUID) TO authenticated;

-- ---------------------------------------------------------------------------
-- 1-2. Struktur tabel baru.
-- ---------------------------------------------------------------------------
-- Diperbarui pada 8a: receivables bertambah kolom returned_total (9 kolom).
SELECT pg_temp.catat(1, 'Struktur receivables: 9 kolom, PK, unique sale_id, 3 FK, CHECK, indeks',
  'kolom=9 notnull=9 pk=1 uniq_sale=1 fk=3 check>=5 idx_customer=1 idx_status=1',
  q.aktual, q.ok)
FROM (
  SELECT format('kolom=%s notnull=%s pk=%s uniq_sale=%s fk=%s check=%s idx_customer=%s idx_status=%s',
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'receivables'),
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'receivables' AND is_nullable = 'NO'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivables'::REGCLASS AND contype = 'p'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivables'::REGCLASS AND contype = 'u'
        AND pg_get_constraintdef(oid) LIKE '%(sale_id)%'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivables'::REGCLASS AND contype = 'f'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivables'::REGCLASS AND contype = 'c'),
    (SELECT count(*) FROM pg_indexes
      WHERE schemaname = 'public' AND tablename = 'receivables'
        AND indexdef LIKE '%(customer_id, created_at, id)%'),
    (SELECT count(*) FROM pg_indexes
      WHERE schemaname = 'public' AND tablename = 'receivables'
        AND indexdef LIKE '%(status)%')) AS aktual,
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'receivables') = 9
    AND (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'receivables' AND is_nullable = 'NO') = 9
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivables'::REGCLASS AND contype = 'p') = 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivables'::REGCLASS AND contype = 'u'
        AND pg_get_constraintdef(oid) LIKE '%(sale_id)%') = 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivables'::REGCLASS AND contype = 'f') = 3
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivables'::REGCLASS AND contype = 'c') >= 5
    AND (SELECT count(*) FROM pg_indexes
      WHERE schemaname = 'public' AND tablename = 'receivables'
        AND indexdef LIKE '%(customer_id, created_at, id)%') = 1
    AND (SELECT count(*) FROM pg_indexes
      WHERE schemaname = 'public' AND tablename = 'receivables'
        AND indexdef LIKE '%(status)%') >= 1 AS ok
) q;

SELECT pg_temp.catat(2, 'Struktur receivable_payments: 12 kolom, 5 FK, CHECK amount/method/nomor/note',
  'kolom=12 fk=5 amount>0 method=2 nomor=1 note=1',
  q.aktual, q.ok)
FROM (
  SELECT format('kolom=%s fk=%s amount>0=%s method=%s nomor=%s note=%s',
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'receivable_payments'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivable_payments'::REGCLASS AND contype = 'f'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivable_payments'::REGCLASS AND contype = 'c'
        AND pg_get_constraintdef(oid) LIKE '%amount > 0%'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivable_payments'::REGCLASS AND contype = 'c'
        AND pg_get_constraintdef(oid) LIKE '%CASH%TRANSFER%' AND pg_get_constraintdef(oid) NOT LIKE '%CREDIT%'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivable_payments'::REGCLASS AND contype = 'c'
        AND pg_get_constraintdef(oid) LIKE '%RCP-%'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivable_payments'::REGCLASS AND contype = 'c'
        AND pg_get_constraintdef(oid) LIKE '%length(note)%')) AS aktual,
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'receivable_payments') = 12
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivable_payments'::REGCLASS AND contype = 'f') = 5
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivable_payments'::REGCLASS AND contype = 'c'
        AND pg_get_constraintdef(oid) LIKE '%amount > 0%') >= 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivable_payments'::REGCLASS AND contype = 'c'
        AND pg_get_constraintdef(oid) LIKE '%CASH%TRANSFER%' AND pg_get_constraintdef(oid) NOT LIKE '%CREDIT%') = 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivable_payments'::REGCLASS AND contype = 'c'
        AND pg_get_constraintdef(oid) LIKE '%RCP-%') = 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.receivable_payments'::REGCLASS AND contype = 'c'
        AND pg_get_constraintdef(oid) LIKE '%length(note)%') >= 1 AS ok
) q;

-- ---------------------------------------------------------------------------
-- 3-4. Perubahan sales/sale_payments dan baris lama tetap sah.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(3, 'sales.credit_amount BIGINT NOT NULL DEFAULT 0 CHECK >=0; CHECK keseimbangan memuat credit; baris lama sah',
  'bigint/tidak null/default 0/check ada; balance=0 qris+transfer+credit; pelanggaran=0; kredit_lama=0',
  q.aktual, q.ok)
FROM (
  SELECT format('tipe=%s notnull=%s default=%s check=%s balance=%s pelanggaran=%s kredit_lama=%s',
    (SELECT data_type FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'sales' AND column_name = 'credit_amount'),
    (SELECT is_nullable FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'sales' AND column_name = 'credit_amount'),
    (SELECT column_default FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'sales' AND column_name = 'credit_amount'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sales'::REGCLASS AND contype = 'c'
        AND pg_get_constraintdef(oid) LIKE '%credit_amount >= 0%'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sales'::REGCLASS AND contype = 'c'
        AND pg_get_constraintdef(oid) LIKE '%cash_due%qris_amount%transfer_amount%credit_amount%total_final%'),
    (SELECT count(*) FROM public.sales
      WHERE cash_due + qris_amount + transfer_amount + credit_amount <> total_final),
    (SELECT count(*) FROM public.sales WHERE credit_amount <> 0)) AS aktual,
    (SELECT data_type FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'sales' AND column_name = 'credit_amount') = 'bigint'
    AND (SELECT is_nullable FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'sales' AND column_name = 'credit_amount') = 'NO'
    AND (SELECT column_default FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'sales' AND column_name = 'credit_amount') = '0'
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sales'::REGCLASS AND contype = 'c'
        AND pg_get_constraintdef(oid) LIKE '%credit_amount >= 0%') >= 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sales'::REGCLASS AND contype = 'c'
        AND pg_get_constraintdef(oid) LIKE '%cash_due%qris_amount%transfer_amount%credit_amount%total_final%') = 1
    AND (SELECT count(*) FROM public.sales
      WHERE cash_due + qris_amount + transfer_amount + credit_amount <> total_final) = 0
    AND (SELECT count(*) FROM public.sales WHERE credit_amount <> 0) = 0 AS ok
) q;

SELECT pg_temp.catat(4, 'sale_payments menerima CREDIT; SUM(payments)=total_final semua baris lama',
  'method memuat CREDIT; pelanggaran=0',
  q.aktual, q.ok)
FROM (
  SELECT format('credit=%s pelanggaran=%s',
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_payments'::REGCLASS AND contype = 'c'
        AND pg_get_constraintdef(oid) LIKE '%CREDIT%'),
    (SELECT count(*) FROM public.sales s
      WHERE (SELECT COALESCE(SUM(amount), 0) FROM public.sale_payments sp WHERE sp.sale_id = s.id)
            <> s.total_final)) AS aktual,
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_payments'::REGCLASS AND contype = 'c'
        AND pg_get_constraintdef(oid) LIKE '%CREDIT%') = 1
    AND (SELECT count(*) FROM public.sales s
      WHERE (SELECT COALESCE(SUM(amount), 0) FROM public.sale_payments sp WHERE sp.sale_id = s.id)
            <> s.total_final) = 0 AS ok
) q;

-- ---------------------------------------------------------------------------
-- 5-6. RLS, ACL, tanpa hak tulis.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(5, 'RLS ENABLE+FORCE kedua tabel; SELECT hanya OWNER/ADMIN; tanpa grant tulis',
  'force=2 policy_select=2 write=0',
  q.aktual, q.ok)
FROM (
  SELECT format('force=%s policy_select=%s write=%s',
    (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public'
        AND c.relname IN ('receivables', 'receivable_payments')
        AND c.relrowsecurity AND c.relforcerowsecurity),
    (SELECT count(*) FROM pg_policies
      WHERE schemaname = 'public'
        AND tablename IN ('receivables', 'receivable_payments')
        AND cmd = 'SELECT'
        AND (COALESCE(qual, '') LIKE '%OWNER%' AND COALESCE(qual, '') LIKE '%ADMIN%')),
    (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('receivables', 'receivable_payments')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE'))) AS aktual,
    (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public'
        AND c.relname IN ('receivables', 'receivable_payments')
        AND c.relrowsecurity AND c.relforcerowsecurity) = 2
    AND (SELECT count(*) FROM pg_policies
      WHERE schemaname = 'public'
        AND tablename IN ('receivables', 'receivable_payments')
        AND cmd = 'SELECT'
        AND (COALESCE(qual, '') LIKE '%OWNER%' AND COALESCE(qual, '') LIKE '%ADMIN%')) = 2
    AND NOT EXISTS (SELECT 1 FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('receivables', 'receivable_payments')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE')) AS ok
) q;

SELECT pg_temp.catat(6, 'ACL: 3 RPC piutang + 4 RPC penjualan authenticated saja; fungsi internal ditolak',
  'rpc=7 internal=3',
  q.aktual, q.ok)
FROM (
  SELECT format('rpc=%s internal=%s',
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('receivable_summary_list', 'receivable_customer_get',
          'receivable_payment_record', 'sale_create', 'sale_preview', 'sale_get', 'sale_list')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')),
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('fn_receivable_next_doc_number', 'fn_receivables_guard',
          'fn_receivable_payments_append_only')
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE'))) AS aktual,
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('receivable_summary_list', 'receivable_customer_get',
          'receivable_payment_record', 'sale_create', 'sale_preview', 'sale_get', 'sale_list')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 7
    AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('fn_receivable_next_doc_number', 'fn_receivables_guard',
          'fn_receivable_payments_append_only')
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 3 AS ok
) q;

-- ---------------------------------------------------------------------------
-- Fixture pengguna + PIN (pola 7a-7c2) dan sesi kasir.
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
      VALUES (v_uid, 'rv7d-' || lower(v_label) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Tahap 7d ' || v_label, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _rv_fixture VALUES (v_label, v_uid);
    v_uid := NULL;
  END LOOP;

  v_uid := gen_random_uuid();
  INSERT INTO auth.users (id, email, created_at, updated_at)
  VALUES (v_uid, 'rv7d-bad-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
  SELECT id INTO v_role_id FROM public.roles WHERE code = 'CASHIER';
  INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
  VALUES (v_uid, v_role_id, 'CASHIER', 'Tahap 7d CASHIER_BAD', false);
  INSERT INTO _rv_fixture VALUES ('CASHIER_BAD', v_uid);
END;
$fixtures$;

UPDATE public.user_credentials
SET pin_hash = NULL, pin_failed_attempts = 0, pin_locked_until = NULL, pin_updated_at = NULL
WHERE user_id IN (SELECT user_id FROM _rv_fixture WHERE label IN ('OWNER', 'ADMIN', 'CASHIER'));

INSERT INTO _rv_values (key, value) VALUES
  ('prefix', 'rv7d-' || replace(gen_random_uuid()::TEXT, '-', '')),
  ('phone_a', '0813' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('phone_b', '0813' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('phone_c', '0813' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('phone_d', '0813' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('base_sales', pg_temp.rv_sales_count()::TEXT),
  ('base_profit', pg_temp.rv_profit_sum()::TEXT),
  ('base_audit_receivable', pg_temp.rv_audit_count('RECEIVABLE_PAYMENT')::TEXT);

UPDATE public.cashier_session_guard SET active_session_id = NULL WHERE id = true;
UPDATE public.cashier_sessions
SET status = 'REVOKED', ended_at = clock_timestamp(), revocation_reason = 'verifier 7d'
WHERE status = 'ACTIVE';

SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'), 0);
INSERT INTO _rv_values (key, value)
SELECT 'pin_cashier', j::TEXT FROM (SELECT public.pin_set('731854', NULL) AS j) q;
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'), 0);
INSERT INTO _rv_values (key, value)
SELECT 'pin_owner', j::TEXT FROM (SELECT public.pin_set('402917', NULL) AS j) q;
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN'), 0);
INSERT INTO _rv_values (key, value)
SELECT 'pin_admin', j::TEXT FROM (SELECT public.pin_set('685230', NULL) AS j) q;
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
DO $cashier_fixture$
DECLARE
  v_open JSONB;
BEGIN
  v_open := public.cashier_session_open(
    'rv7d-device-' || substr(gen_random_uuid()::TEXT, 1, 8), 'Verify 7d', 'ua', 'sql');
  IF v_open->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture sesi kasir gagal: %', v_open;
  END IF;
  INSERT INTO _rv_values (key, value) VALUES
    ('k_cashier_session', v_open #>> '{data,session_id}'),
    ('k_epoch', v_open #>> '{data,epoch}');
END;
$cashier_fixture$;

-- Unit, kategori, produk, harga, HPP (pola 7c-2).
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN'));
INSERT INTO _rv_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _rv_values WHERE key = 'prefix') || '-kg', 'Kilogram 7d', true, true, NULL) AS j) q;
INSERT INTO _rv_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert((SELECT value FROM _rv_values WHERE key = 'prefix') || '-Cat', NULL, true, NULL) AS j) q;
INSERT INTO _rv_values (key, value)
SELECT 'p1', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _rv_values WHERE key = 'prefix') || ' Beras',
  (SELECT value::UUID FROM _rv_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), 0, NULL) AS j) q;
INSERT INTO _rv_values (key, value)
SELECT 'p2', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _rv_values WHERE key = 'prefix') || ' Telur',
  (SELECT value::UUID FROM _rv_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), 0, NULL) AS j) q;
DO $costs$
BEGIN
  PERFORM public.master_cost_set((SELECT value::UUID FROM _rv_values WHERE key = 'p1'), 5000, 'fixture 7d');
  PERFORM public.master_cost_set((SELECT value::UUID FROM _rv_values WHERE key = 'p2'), 2000, 'fixture 7d');
END;
$costs$;
DO $prices$
BEGIN
  PERFORM public.master_price_set((SELECT value::UUID FROM _rv_values WHERE key = 'p1'), 'NORMAL',
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), NULL, 10000, 'fixture 7d');
  PERFORM public.master_price_set((SELECT value::UUID FROM _rv_values WHERE key = 'p2'), 'NORMAL',
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), NULL, 3000, 'fixture 7d');
END;
$prices$;

RESET ROLE;
-- Tutup sesi kas lama di DB berisi agar fixture kas bersih (pola 7b).
DO $normalize_cash$
DECLARE
  v_s RECORD;
  v_owner UUID := (SELECT user_id FROM _rv_fixture WHERE label = 'OWNER');
BEGIN
  FOR v_s IN SELECT * FROM public.cash_sessions WHERE status IN ('OPEN', 'COUNTED') LOOP
    IF v_s.status = 'OPEN' THEN
      INSERT INTO public.cash_counts (cash_session_id, counted_amount, expected_amount, difference, counted_by)
      SELECT v_s.id, 0, 0, 0, v_owner
      WHERE NOT EXISTS (SELECT 1 FROM public.cash_counts WHERE cash_session_id = v_s.id);
      PERFORM set_config('app.cash_session_write', 'on', true);
      UPDATE public.cash_sessions
      SET status = 'COUNTED', expected_amount = 0, counted_amount = 0, difference = 0
      WHERE id = v_s.id;
      PERFORM set_config('app.cash_session_write', 'off', true);
    END IF;
    PERFORM set_config('app.cash_session_write', 'on', true);
    UPDATE public.cash_sessions
    SET status = 'CLOSED', closed_at = clock_timestamp(), closed_by = v_owner
    WHERE id = v_s.id;
    PERFORM set_config('app.cash_session_write', 'off', true);
  END LOOP;
END;
$normalize_cash$;

INSERT INTO _rv_values (key, value) VALUES
  ('loc_store', (SELECT id::TEXT FROM public.stock_locations WHERE code = 'STORE')),
  ('loc_warehouse', (SELECT id::TEXT FROM public.stock_locations WHERE code = 'WAREHOUSE'));

WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-7D0001', (SELECT value::UUID FROM _rv_values WHERE key = 'p1'), 'OPENING', 9000, 200,
    clock_timestamp() - interval '3 days', 'AVAILABLE',
    (SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _rv_values (key, value) SELECT 'b1', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-7D0002', (SELECT value::UUID FROM _rv_values WHERE key = 'p2'), 'OPENING', 1000, 200,
    clock_timestamp() - interval '2 days', 'AVAILABLE',
    (SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _rv_values (key, value) SELECT 'b2', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-7D0003', (SELECT value::UUID FROM _rv_values WHERE key = 'p1'), 'OPENING', 6000, 100,
    clock_timestamp() - interval '1 day', 'AVAILABLE',
    (SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _rv_values (key, value) SELECT 'b3', id::TEXT FROM ins;

SELECT set_config('app.stock_apply', 'on', true);
INSERT INTO public.inventory_batch_balances (batch_id, location_id, quantity) VALUES
  ((SELECT value::UUID FROM _rv_values WHERE key = 'b1'), (SELECT value::UUID FROM _rv_values WHERE key = 'loc_store'), 200),
  ((SELECT value::UUID FROM _rv_values WHERE key = 'b2'), (SELECT value::UUID FROM _rv_values WHERE key = 'loc_store'), 200),
  ((SELECT value::UUID FROM _rv_values WHERE key = 'b3'), (SELECT value::UUID FROM _rv_values WHERE key = 'loc_store'), 100);
SELECT set_config('app.stock_apply', 'off', true);

WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _rv_values WHERE key = 'prefix') || ' CustA',
    (SELECT value FROM _rv_values WHERE key = 'phone_a'),
    (SELECT value FROM _rv_values WHERE key = 'phone_a'), true,
    (SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _rv_values (key, value) SELECT 'cust_a', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _rv_values WHERE key = 'prefix') || ' CustB',
    (SELECT value FROM _rv_values WHERE key = 'phone_b'),
    (SELECT value FROM _rv_values WHERE key = 'phone_b'), true,
    (SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _rv_values (key, value) SELECT 'cust_b', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _rv_values WHERE key = 'prefix') || ' CustOff',
    (SELECT value FROM _rv_values WHERE key = 'phone_c'),
    (SELECT value FROM _rv_values WHERE key = 'phone_c'), false,
    (SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _rv_values (key, value) SELECT 'cust_off', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _rv_values WHERE key = 'prefix') || ' CustOld',
    (SELECT value FROM _rv_values WHERE key = 'phone_d'),
    (SELECT value FROM _rv_values WHERE key = 'phone_d'), true,
    (SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _rv_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _rv_values (key, value) SELECT 'cust_old', id::TEXT FROM ins;

-- Sesi kas OPEN (OWNER) untuk checkout dan pembayaran tunai.
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_cash_open', public.cash_session_open('402917', 0, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'k_cash_session', value::JSONB #>> '{data,cash_session_id}'
FROM _rv_values WHERE key = 'r_cash_open';

RESET ROLE;

CREATE OR REPLACE FUNCTION pg_temp.rv_sal_counter()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE((SELECT last_value FROM public.stock_document_counters
    WHERE prefix = 'SAL'
      AND period = to_char(clock_timestamp() AT TIME ZONE 'Asia/Jakarta', 'YYYYMM')), 0)
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_batch_qty(p_batch UUID, p_location UUID)
RETURNS NUMERIC LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE((SELECT quantity FROM public.inventory_batch_balances
    WHERE batch_id = p_batch AND location_id = p_location), 0)
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_sale_cash_sum(p_sale UUID)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(amount), 0)::BIGINT FROM public.cash_movements
  WHERE kind = 'SALE_CASH' AND ref_type = 'SALE' AND ref_id = p_sale::TEXT
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_sale_cash_count(p_sale UUID)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.cash_movements
  WHERE kind = 'SALE_CASH' AND ref_type = 'SALE' AND ref_id = p_sale::TEXT
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_audit_new(p_action TEXT, p_entity TEXT)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(new_values::TEXT, '')
  FROM public.audit_logs
  WHERE action = p_action AND entity_id = p_entity
  ORDER BY created_at DESC, sequence_no DESC LIMIT 1
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_list_has(p_list JSONB, p_sale UUID)
RETURNS BOOLEAN LANGUAGE sql IMMUTABLE AS $$
  SELECT COALESCE(p_list #> '{data,items}', '[]'::JSONB)
    @> jsonb_build_array(jsonb_build_object('sale_id', p_sale))
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_group_cash_nosession(p_group UUID, p_session UUID)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.receivable_payments
  WHERE payment_group_id = p_group AND method = 'CASH'
    AND cash_session_id = p_session AND approval_id IS NULL
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_group_number_count(p_group UUID)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(DISTINCT payment_number)::INT FROM public.receivable_payments
  WHERE payment_group_id = p_group
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_group_filtered(
  p_group UUID, p_method TEXT DEFAULT NULL, p_session UUID DEFAULT NULL,
  p_approval UUID DEFAULT NULL
)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.receivable_payments
  WHERE payment_group_id = p_group
    AND (p_method IS NULL OR method = p_method)
    AND (p_session IS NULL OR cash_session_id = p_session)
    AND (p_approval IS NULL OR approval_id = p_approval)
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_group_transfer_nosession(p_group UUID)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.receivable_payments
  WHERE payment_group_id = p_group AND method = 'TRANSFER' AND cash_session_id IS NULL
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_cash_approval_count(p_ref TEXT, p_approval UUID)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.cash_movements
  WHERE kind = 'RECEIVABLE_CASH' AND ref_type = 'RECEIVABLE_PAYMENT'
    AND ref_id = p_ref AND approval_id = p_approval
$$;
GRANT EXECUTE ON FUNCTION pg_temp.rv_group_cash_nosession(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_group_number_count(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_group_filtered(UUID, TEXT, UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_group_transfer_nosession(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_cash_approval_count(TEXT, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_sal_counter() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_batch_qty(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_sale_cash_sum(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_sale_cash_count(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_audit_new(TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_list_has(JSONB, UUID) TO authenticated;

-- ---------------------------------------------------------------------------
-- 10-13. Preview kredit: penuh, sebagian dengan pembulatan, pelanggan wajib.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_prev_full', public.sale_preview(
  jsonb_build_array(pg_temp.rv_line(
    (SELECT value::UUID FROM _rv_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), '2')),
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'),
  '{"credit":20000}'::JSONB,
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(10, 'Preview kredit penuh 20000: non-tunai, tanpa pembulatan, can_checkout',
  'credit=20000 transfer=0 cash_due=0 rounding=0 final=20000 valid; can_checkout',
  q.aktual, q.ok)
FROM (
  SELECT format('credit=%s transfer=%s cash_due=%s rounding=%s final=%s valid=%s can=%s',
    r.payment ->> 'credit', r.payment ->> 'transfer', r.payment ->> 'cash_due',
    r.payment ->> 'rounding', r.payment ->> 'total_final',
    r.payment ->> 'payment_valid', r.can_checkout) AS aktual,
    (r.payment ->> 'credit')::BIGINT = 20000
    AND (r.payment ->> 'transfer')::BIGINT = 0
    AND (r.payment ->> 'cash_due')::BIGINT = 0
    AND (r.payment ->> 'rounding')::BIGINT = 0
    AND (r.payment ->> 'total_final')::BIGINT = 20000
    AND (r.payment ->> 'payment_valid')::BOOLEAN
    AND (r.can_checkout)::BOOLEAN AS ok
  FROM (SELECT (SELECT value::JSONB #> '{data}' FROM _rv_values WHERE key = 'r_prev_full') AS d) x,
       LATERAL (SELECT (x.d -> 'payment') AS payment, x.d -> 'can_checkout' AS can_checkout) r
) q;

INSERT INTO _rv_values (key, value)
SELECT 'r_prev_part', public.sale_preview(
  jsonb_build_array(pg_temp.rv_line(
    (SELECT value::UUID FROM _rv_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), '1.03')),
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'),
  '{"credit":5000,"cash_received":5500}'::JSONB,
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(11, 'Preview kredit sebagian + tunai: pembulatan 200 dihitung dari total (kredit ikut)',
  'exact=10300 credit=5000 cash_due=5500 rounding=200 final=10500 transfer=0 non_cash=5000',
  q.aktual, q.ok)
FROM (
  SELECT format('exact=%s credit=%s cash_due=%s rounding=%s final=%s transfer=%s non_cash=%s',
    r.exact, r.payment ->> 'credit', r.payment ->> 'cash_due', r.payment ->> 'rounding',
    r.payment ->> 'total_final', r.payment ->> 'transfer', r.payment ->> 'non_cash') AS aktual,
    (r.exact)::BIGINT = 10300
    AND (r.payment ->> 'credit')::BIGINT = 5000
    AND (r.payment ->> 'cash_due')::BIGINT = 5500
    AND (r.payment ->> 'rounding')::BIGINT = 200
    AND (r.payment ->> 'total_final')::BIGINT = 10500
    AND (r.payment ->> 'transfer')::BIGINT = 0
    AND (r.payment ->> 'non_cash')::BIGINT = 5000
    AND (r.payment ->> 'payment_valid')::BOOLEAN AS ok
  FROM (SELECT (SELECT value::JSONB #> '{data}' FROM _rv_values WHERE key = 'r_prev_part') AS d) x,
       LATERAL (SELECT (x.d ->> 'total_exact') AS exact, (x.d -> 'payment') AS payment) r
) q;

INSERT INTO _rv_values (key, value)
SELECT 'r_prev_no_cust', public.sale_preview(
  jsonb_build_array(pg_temp.rv_line(
    (SELECT value::UUID FROM _rv_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), '1')),
  NULL, '{"credit":1000}'::JSONB,
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(12, 'Preview kredit tanpa pelanggan -> MD02 pesan penjualan kredit pelanggan terdaftar',
  'MD02 + pesan khusus',
  (SELECT value FROM _rv_values WHERE key = 'r_prev_no_cust'),
  (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_prev_no_cust') = 'MD02'
  AND (SELECT value::JSONB ->> 'message' FROM _rv_values WHERE key = 'r_prev_no_cust')
      = 'Penjualan kredit hanya untuk pelanggan terdaftar.');

INSERT INTO _rv_values (key, value)
SELECT 'r_prev_inactive', public.sale_preview(
  jsonb_build_array(pg_temp.rv_line(
    (SELECT value::UUID FROM _rv_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), '1')),
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_off'),
  '{"credit":1000}'::JSONB,
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(13, 'Preview kredit pelanggan nonaktif -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _rv_values WHERE key = 'r_prev_inactive'), 'MD02');

-- ---------------------------------------------------------------------------
-- 14-15. sale_create kredit penuh dan sebagian.
-- ---------------------------------------------------------------------------
INSERT INTO _rv_values (key, value)
SELECT 'r_sale_full', public.sale_create(
  jsonb_build_array(pg_temp.rv_line(
    (SELECT value::UUID FROM _rv_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), '2')),
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'),
  '{"credit":20000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'sale_full', value::JSONB #>> '{data,sale_id}'
FROM _rv_values WHERE key = 'r_sale_full';
SELECT pg_temp.catat(14, 'Create kredit penuh: receivable OPEN, CREDIT 20000, tanpa kas, stok turun 2, audit tanpa biaya',
  'ok; credit=20000 final=20000 cash_due=0 rounding=0; rcv=20000/0/OPEN; pay=CREDIT:20000 sum=20000; kas=0; stok=198; audit memuat credit_amount tanpa unit_cost',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s credit=%s final=%s cash_due=%s rounding=%s rcv=%s/%s/%s pay=%s sum=%s kas=%s stok=%s audit=%s',
    f.full ->> 'ok', f.full #>> '{data,credit_amount}', f.full #>> '{data,total_final}',
    f.full #>> '{data,cash_due}', f.full #>> '{data,rounding_amount}',
    pg_temp.rv_rcv_field(f.sale, 'original_amount'), pg_temp.rv_rcv_field(f.sale, 'paid_total'),
    pg_temp.rv_rcv_field(f.sale, 'status'),
    pg_temp.rv_payment_methods(f.sale), pg_temp.rv_payments_sum(f.sale),
    pg_temp.rv_sale_cash_count(f.sale),
    pg_temp.rv_batch_qty((SELECT value::UUID FROM _rv_values WHERE key = 'b1'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'loc_store')),
    CASE WHEN pg_temp.rv_audit_new('SALE_CREATE', f.sale::TEXT) LIKE '%"credit_amount": 20000%'
      AND pg_temp.rv_audit_new('SALE_CREATE', f.sale::TEXT) NOT LIKE '%unit_cost%'
      THEN 'baik' ELSE 'buruk' END) AS aktual,
    (f.full ->> 'ok') = 'true'
    AND (f.full #>> '{data,credit_amount}')::BIGINT = 20000
    AND (f.full #>> '{data,total_final}')::BIGINT = 20000
    AND (f.full #>> '{data,cash_due}')::BIGINT = 0
    AND (f.full #>> '{data,rounding_amount}')::BIGINT = 0
    AND pg_temp.rv_rcv_count(f.sale) = 1
    AND pg_temp.rv_rcv_field(f.sale, 'original_amount')::BIGINT = 20000
    AND pg_temp.rv_rcv_field(f.sale, 'paid_total')::BIGINT = 0
    AND pg_temp.rv_rcv_field(f.sale, 'status') = 'OPEN'
    AND pg_temp.rv_rcv_field(f.sale, 'created_by')::UUID
        = (SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER')
    AND pg_temp.rv_payment_methods(f.sale) = 'CREDIT:20000'
    AND pg_temp.rv_payments_sum(f.sale) = 20000
    AND pg_temp.rv_sale_cash_count(f.sale) = 0
    AND pg_temp.rv_batch_qty((SELECT value::UUID FROM _rv_values WHERE key = 'b1'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'loc_store')) = 198
    AND pg_temp.rv_audit_new('SALE_CREATE', f.sale::TEXT) LIKE '%"credit_amount": 20000%'
    AND pg_temp.rv_audit_new('SALE_CREATE', f.sale::TEXT) NOT LIKE '%unit_cost%' AS ok
  FROM (SELECT (SELECT value::JSONB FROM _rv_values WHERE key = 'r_sale_full') AS full,
               (SELECT value::UUID FROM _rv_values WHERE key = 'sale_full') AS sale) f
) q;

INSERT INTO _rv_values (key, value)
SELECT 'r_sale_part', public.sale_create(
  jsonb_build_array(pg_temp.rv_line(
    (SELECT value::UUID FROM _rv_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), '1.03')),
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'),
  '{"credit":5000,"cash_received":5500}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'sale_part', value::JSONB #>> '{data,sale_id}'
FROM _rv_values WHERE key = 'r_sale_part';
SELECT pg_temp.catat(15, 'Create kredit sebagian: credit=5000, tunai 5500, rounding 200, receivable 5000, kas hanya tunai',
  'ok; credit=5000 final=10500 cash_due=5500 rounding=200; rcv=5000/0/OPEN; pay=CASH:5500,CREDIT:5000 sum=10500; kas SALE_CASH=5500',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s credit=%s final=%s cash_due=%s rounding=%s rcv=%s/%s/%s pay=%s sum=%s kas=%s',
    f.full ->> 'ok', f.full #>> '{data,credit_amount}', f.full #>> '{data,total_final}',
    f.full #>> '{data,cash_due}', f.full #>> '{data,rounding_amount}',
    pg_temp.rv_rcv_field(f.sale, 'original_amount'), pg_temp.rv_rcv_field(f.sale, 'paid_total'),
    pg_temp.rv_rcv_field(f.sale, 'status'),
    pg_temp.rv_payment_methods(f.sale), pg_temp.rv_payments_sum(f.sale),
    pg_temp.rv_sale_cash_sum(f.sale)) AS aktual,
    (f.full ->> 'ok') = 'true'
    AND (f.full #>> '{data,credit_amount}')::BIGINT = 5000
    AND (f.full #>> '{data,total_final}')::BIGINT = 10500
    AND (f.full #>> '{data,cash_due}')::BIGINT = 5500
    AND (f.full #>> '{data,rounding_amount}')::BIGINT = 200
    AND pg_temp.rv_rcv_count(f.sale) = 1
    AND pg_temp.rv_rcv_field(f.sale, 'original_amount')::BIGINT = 5000
    AND pg_temp.rv_rcv_field(f.sale, 'paid_total')::BIGINT = 0
    AND pg_temp.rv_payment_methods(f.sale) = 'CASH:5500,CREDIT:5000'
    AND pg_temp.rv_payments_sum(f.sale) = 10500
    AND pg_temp.rv_sale_cash_sum(f.sale) = 5500 AS ok
  FROM (SELECT (SELECT value::JSONB FROM _rv_values WHERE key = 'r_sale_part') AS full,
               (SELECT value::UUID FROM _rv_values WHERE key = 'sale_part') AS sale) f
) q;

-- ---------------------------------------------------------------------------
-- 16-17. Kredit wajib pelanggan terdaftar dan aktif.
-- ---------------------------------------------------------------------------
INSERT INTO _rv_values (key, value) SELECT 'sal_before_nocust', pg_temp.rv_sal_counter()::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'r_no_cust', public.sale_create(
  jsonb_build_array(pg_temp.rv_line(
    (SELECT value::UUID FROM _rv_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), '1')),
  NULL, '{"credit":1000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(16, 'Create kredit tanpa pelanggan -> MD02 pesan khusus; tanpa tulisan, nomor SAL tidak maju',
  'MD02 pesan khusus; sales+counter tetap',
  q.aktual, q.ok)
FROM (
  SELECT format('code=%s msg=%s sales_tetap=%s counter_tetap=%s',
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_no_cust'),
    (SELECT value::JSONB ->> 'message' FROM _rv_values WHERE key = 'r_no_cust'),
    pg_temp.rv_sales_count() = (SELECT value::INT FROM _rv_values WHERE key = 'base_sales') + 2,
    pg_temp.rv_sal_counter() = (SELECT value::INT FROM _rv_values WHERE key = 'sal_before_nocust')) AS aktual,
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_no_cust') = 'MD02'
    AND (SELECT value::JSONB ->> 'message' FROM _rv_values WHERE key = 'r_no_cust')
        = 'Penjualan kredit hanya untuk pelanggan terdaftar.'
    AND pg_temp.rv_sales_count() = (SELECT value::INT FROM _rv_values WHERE key = 'base_sales') + 2
    AND pg_temp.rv_sal_counter() = (SELECT value::INT FROM _rv_values WHERE key = 'sal_before_nocust') AS ok
) q;

INSERT INTO _rv_values (key, value)
SELECT 'r_inactive', public.sale_create(
  jsonb_build_array(pg_temp.rv_line(
    (SELECT value::UUID FROM _rv_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), '1')),
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_off'),
  '{"credit":1000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(17, 'Create kredit pelanggan nonaktif -> MD02; tanpa tulisan',
  'MD02; sales tetap 2 di atas baseline',
  (SELECT value FROM _rv_values WHERE key = 'r_inactive'),
  (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_inactive') = 'MD02'
  AND pg_temp.rv_sales_count() = (SELECT value::INT FROM _rv_values WHERE key = 'base_sales') + 2);

-- ---------------------------------------------------------------------------
-- 18-21. Kredit melebihi total (SAL01), nominal tidak sah, kredit 0.
-- ---------------------------------------------------------------------------
INSERT INTO _rv_values (key, value) SELECT 'sal_before_over', pg_temp.rv_sal_counter()::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'r_over', public.sale_create(
  jsonb_build_array(pg_temp.rv_line(
    (SELECT value::UUID FROM _rv_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), '0.1')),
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'),
  '{"credit":100000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(18, 'Kredit melebihi total -> SAL01; tanpa receivable, nomor SAL tidak maju',
  'SAL01; receivable=0; counter tetap',
  q.aktual, q.ok)
FROM (
  SELECT format('code=%s receivable=%s counter_tetap=%s',
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_over'),
    (SELECT count(*) FROM public.receivables r
      JOIN public.sales s ON s.id = r.sale_id
      WHERE s.total_exact = 1000 AND s.customer_id = (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a')
        AND r.created_at > clock_timestamp() - interval '1 minute'),
    pg_temp.rv_sal_counter() = (SELECT value::INT FROM _rv_values WHERE key = 'sal_before_over')) AS aktual,
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_over') = 'SAL01'
    AND pg_temp.rv_sal_counter() = (SELECT value::INT FROM _rv_values WHERE key = 'sal_before_over') AS ok
) q;

INSERT INTO _rv_values (key, value)
SELECT 'r_neg', public.sale_create(
  jsonb_build_array(pg_temp.rv_line(
    (SELECT value::UUID FROM _rv_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), '1')),
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'),
  '{"credit":-5}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(19, 'Kredit negatif -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _rv_values WHERE key = 'r_neg'), 'MD02');

INSERT INTO _rv_values (key, value)
SELECT 'r_frac', public.sale_create(
  jsonb_build_array(pg_temp.rv_line(
    (SELECT value::UUID FROM _rv_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), '1')),
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'),
  '{"credit":10.5}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(20, 'Kredit pecahan 10.5 -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _rv_values WHERE key = 'r_frac'), 'MD02');

INSERT INTO _rv_values (key, value)
SELECT 'r_cash_only', public.sale_create(
  jsonb_build_array(pg_temp.rv_line(
    (SELECT value::UUID FROM _rv_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), '0.1')),
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'),
  '{"cash_received":1000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'sale_cash_only', value::JSONB #>> '{data,sale_id}' FROM _rv_values WHERE key = 'r_cash_only';
SELECT pg_temp.catat(21, 'Penjualan tunai tanpa kredit: credit_amount 0, tanpa receivable',
  'ok; credit=0; receivable=0; pay=CASH:1000',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s credit=%s receivable=%s pay=%s',
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_cash_only'),
    pg_temp.rv_sale_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_cash_only'), 'credit_amount'),
    pg_temp.rv_rcv_count((SELECT value::UUID FROM _rv_values WHERE key = 'sale_cash_only')),
    pg_temp.rv_payment_methods((SELECT value::UUID FROM _rv_values WHERE key = 'sale_cash_only'))) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_cash_only') = 'true'
    AND pg_temp.rv_sale_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_cash_only'), 'credit_amount') = '0'
    AND pg_temp.rv_rcv_count((SELECT value::UUID FROM _rv_values WHERE key = 'sale_cash_only')) = 0
    AND pg_temp.rv_payment_methods((SELECT value::UUID FROM _rv_values WHERE key = 'sale_cash_only')) = 'CASH:1000' AS ok
) q;

-- ---------------------------------------------------------------------------
-- 22-23. Append-only receivables dan guard GUC paid_total/status.
-- ---------------------------------------------------------------------------
INSERT INTO _rv_values (key, value)
SELECT 'rcv_full', pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'), 'id');
SELECT pg_temp.catat(22, 'receivables append-only: UPDATE kolom identitas dan DELETE ditolak 42501',
  'update=42501 delete=42501',
  q.aktual, q.ok)
FROM (
  SELECT format('update=%s delete=%s',
    pg_temp.rv_err(format('UPDATE public.receivables SET original_amount = original_amount + 1 WHERE id = %L',
      (SELECT value::UUID FROM _rv_values WHERE key = 'rcv_full'))),
    pg_temp.rv_err(format('DELETE FROM public.receivables WHERE id = %L',
      (SELECT value::UUID FROM _rv_values WHERE key = 'rcv_full')))) AS aktual,
    pg_temp.rv_err(format('UPDATE public.receivables SET original_amount = original_amount + 1 WHERE id = %L',
      (SELECT value::UUID FROM _rv_values WHERE key = 'rcv_full'))) = '42501'
    AND pg_temp.rv_err(format('DELETE FROM public.receivables WHERE id = %L',
      (SELECT value::UUID FROM _rv_values WHERE key = 'rcv_full'))) = '42501' AS ok
) q;

SELECT pg_temp.catat(23, 'Guard GUC: paid_total tanpa GUC ditolak; status tak konsisten ditolak; konsisten diterima',
  'tanpa_guc=42501 tidak_konsisten=23514 konsisten=OK lalu dipulihkan',
  q.aktual, q.ok)
FROM (
  SELECT format('tanpa_guc=%s tidak_konsisten=%s konsisten=%s pulih=%s',
    pg_temp.rv_err(format('UPDATE public.receivables SET paid_total = 1 WHERE id = %L',
      (SELECT value::UUID FROM _rv_values WHERE key = 'rcv_full'))),
    pg_temp.rv_pay_update((SELECT value::UUID FROM _rv_values WHERE key = 'rcv_full'), 500, 'PAID'),
    pg_temp.rv_pay_update((SELECT value::UUID FROM _rv_values WHERE key = 'rcv_full'), 20000, 'PAID'),
    pg_temp.rv_pay_update((SELECT value::UUID FROM _rv_values WHERE key = 'rcv_full'), 0, 'OPEN')) AS aktual,
    pg_temp.rv_err(format('UPDATE public.receivables SET paid_total = 1 WHERE id = %L',
      (SELECT value::UUID FROM _rv_values WHERE key = 'rcv_full'))) = '42501'
    AND pg_temp.rv_pay_update((SELECT value::UUID FROM _rv_values WHERE key = 'rcv_full'), 500, 'PAID') = '23514'
    AND pg_temp.rv_pay_update((SELECT value::UUID FROM _rv_values WHERE key = 'rcv_full'), 20000, 'PAID') = 'OK'
    AND pg_temp.rv_pay_update((SELECT value::UUID FROM _rv_values WHERE key = 'rcv_full'), 0, 'OPEN') = 'OK'
    AND pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'), 'paid_total') = '0'
    AND pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'), 'status') = 'OPEN' AS ok
) q;

RESET ROLE;

CREATE OR REPLACE FUNCTION pg_temp.rv_close_cash_all(p_owner UUID)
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
CREATE OR REPLACE FUNCTION pg_temp.rv_open_cash(p_owner UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_id UUID;
BEGIN
  INSERT INTO public.cash_sessions (status, opened_by) VALUES ('OPEN', p_owner)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_expired_approval(
  p_requester UUID, p_approver UUID, p_subject JSONB, p_amount BIGINT
)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_id UUID;
BEGIN
  INSERT INTO public.approval_grants (
    action, subject_hash, amount, requester_user_id, approver_user_id,
    created_at, expires_at
  ) VALUES (
    'RECEIVABLE_PAYMENT', md5(p_subject::TEXT), p_amount, p_requester, p_approver,
    clock_timestamp() - interval '10 minutes', clock_timestamp() - interval '5 minutes'
  ) RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_atomic_try(
  p_customer UUID, p_amount BIGINT, p_approval UUID, p_key UUID
)
RETURNS TEXT LANGUAGE plpgsql AS $$
DECLARE
  v JSONB;
BEGIN
  v := public.receivable_payment_record(
    p_customer, p_amount, 'CASH', p_approval, 'uji atomik', p_key,
    (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
    (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'));
  RETURN COALESCE(v::TEXT, 'NULL');
EXCEPTION WHEN OTHERS THEN
  RETURN 'ERR:' || SQLSTATE;
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.rv_fail_row()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'uji atomik sengaja gagal' USING ERRCODE = 'RV999';
END;
$$;
GRANT EXECUTE ON FUNCTION pg_temp.rv_close_cash_all(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_open_cash(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_expired_approval(UUID, UUID, JSONB, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.rv_atomic_try(UUID, BIGINT, UUID, UUID) TO authenticated;

SET LOCAL ROLE authenticated;

-- ---------------------------------------------------------------------------
-- 25-26. sale_get/sale_list OWNER memuat credit_amount dan sisa piutang.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_get_owner', public.sale_get((SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'))::TEXT;
SELECT pg_temp.catat(25, 'sale_get OWNER memuat credit_amount 20000, sisa piutang, status piutang',
  'credit=20000 remaining=20000 OPEN; payments CREDIT',
  q.aktual, q.ok)
FROM (
  SELECT format('credit=%s remaining=%s status=%s payments=%s',
    (SELECT value::JSONB #>> '{data,credit_amount}' FROM _rv_values WHERE key = 'r_get_owner'),
    (SELECT value::JSONB #>> '{data,receivable_remaining}' FROM _rv_values WHERE key = 'r_get_owner'),
    (SELECT value::JSONB #>> '{data,receivable_status}' FROM _rv_values WHERE key = 'r_get_owner'),
    (SELECT value::JSONB -> 'data' -> 'payments' FROM _rv_values WHERE key = 'r_get_owner')::TEXT) AS aktual,
    (SELECT value::JSONB #>> '{data,credit_amount}' FROM _rv_values WHERE key = 'r_get_owner')::BIGINT = 20000
    AND (SELECT value::JSONB #>> '{data,receivable_remaining}' FROM _rv_values WHERE key = 'r_get_owner')::BIGINT = 20000
    AND (SELECT value::JSONB #>> '{data,receivable_status}' FROM _rv_values WHERE key = 'r_get_owner') = 'OPEN'
    AND (SELECT value::JSONB -> 'data' -> 'payments' FROM _rv_values WHERE key = 'r_get_owner')
        @> '[{"method":"CREDIT","amount":20000}]'::JSONB AS ok
) q;

INSERT INTO _rv_values (key, value)
SELECT 'r_list_owner', public.sale_list(NULL, NULL, NULL, NULL, 200, 0)::TEXT;
SELECT pg_temp.catat(26, 'sale_list OWNER memuat credit_amount dan receivable_remaining per baris',
  'baris sale_full memuat credit 20000, remaining 20000',
  q.aktual, q.ok)
FROM (
  SELECT (SELECT value::JSONB -> 'data' -> 'items' FROM _rv_values WHERE key = 'r_list_owner')::TEXT AS aktual,
    (SELECT value::JSONB -> 'data' -> 'items' FROM _rv_values WHERE key = 'r_list_owner')
      @> jsonb_build_array(jsonb_build_object(
        'sale_id', (SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'),
        'credit_amount', 20000, 'receivable_remaining', 20000)) AS ok
) q;

-- ---------------------------------------------------------------------------
-- 27-29. Aturan kasir: milik sendiri, 7 hari terakhir, tanpa data biaya.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_get_cashier', public.sale_get((SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'))::TEXT;
SELECT pg_temp.catat(27, 'sale_get kasir miliknya (hari ini): ok, credit_amount, tanpa kata biaya/batch/profit',
  'ok; credit=20000; tanpa kata biaya',
  (SELECT value FROM _rv_values WHERE key = 'r_get_cashier'),
  (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_get_cashier') = 'true'
  AND (SELECT value::JSONB #>> '{data,credit_amount}' FROM _rv_values WHERE key = 'r_get_cashier')::BIGINT = 20000
  AND NOT ((SELECT value FROM _rv_values WHERE key = 'r_get_cashier')
        ~ '(cogs|unit_cost|reference_cost|hpp|batch|profit)'));

SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_owner_sale', public.sale_create(
  jsonb_build_array(pg_temp.rv_line(
    (SELECT value::UUID FROM _rv_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), '1')),
  NULL, '{"cash_received":3000}'::JSONB, NULL, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'sale_owner', value::JSONB #>> '{data,sale_id}' FROM _rv_values WHERE key = 'r_owner_sale';
INSERT INTO _rv_values (key, value)
SELECT 'r_list_owner2', public.sale_list(NULL, NULL, NULL, NULL, 200, 0)::TEXT;
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_get_other', public.sale_get((SELECT value::UUID FROM _rv_values WHERE key = 'sale_owner'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'r_list_cashier', public.sale_list(NULL, NULL, NULL, NULL, 200, 0)::TEXT;
-- Aturan tahap 4: kasir melihat penjualan semua penjual dalam 7 hari
-- (termasuk sale_owner milik OWNER), tetap tanpa kunci biaya/HPP/laba.
SELECT pg_temp.catat(28, 'Kasir lihat penjualan penjual lain dalam 7 hari: sale_get ok tanpa biaya, sale_list memuatnya',
  'ok; tanpa cogs/profit/unit_cost; list memuat sale_owner; owner list memuat',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s list_has_other=%s cost_key=%s',
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_get_other'),
    pg_temp.rv_list_has((SELECT value::JSONB FROM _rv_values WHERE key = 'r_list_cashier'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'sale_owner')),
    (SELECT value FROM _rv_values WHERE key = 'r_get_other')
      ~ '"(cogs_amount|gross_profit|unit_cost|allocations|below_cost)"') AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_get_other') = 'true'
    AND NOT ((SELECT value FROM _rv_values WHERE key = 'r_get_other')
      ~ '"(cogs_amount|gross_profit|unit_cost|allocations|below_cost)"')
    AND pg_temp.rv_list_has((SELECT value::JSONB FROM _rv_values WHERE key = 'r_list_cashier'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'sale_owner'))
    AND NOT ((SELECT value FROM _rv_values WHERE key = 'r_list_cashier')
      ~ '"(cogs_amount|gross_profit|unit_cost|allocations|below_cost)"')
    AND (SELECT value::JSONB -> 'data' -> 'items' FROM _rv_values WHERE key = 'r_list_owner2')
      @> jsonb_build_array(jsonb_build_object(
        'sale_id', (SELECT value::UUID FROM _rv_values WHERE key = 'sale_owner'))) AS ok
) q;

SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_sale_old', public.sale_create(
  jsonb_build_array(pg_temp.rv_line(
    (SELECT value::UUID FROM _rv_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), '0.1')),
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_old'),
  '{"credit":1000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'sale_old', value::JSONB #>> '{data,sale_id}' FROM _rv_values WHERE key = 'r_sale_old';
SELECT pg_temp.rv_shift_sold_at((SELECT value::UUID FROM _rv_values WHERE key = 'sale_old'), 5);
INSERT INTO _rv_values (key, value)
SELECT 'r_old_5get', public.sale_get((SELECT value::UUID FROM _rv_values WHERE key = 'sale_old'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'r_old_5list', public.sale_list(NULL, NULL, NULL, NULL, 200, 0)::TEXT;
SELECT pg_temp.rv_shift_sold_at((SELECT value::UUID FROM _rv_values WHERE key = 'sale_old'), 10);
INSERT INTO _rv_values (key, value)
SELECT 'r_old_10get', public.sale_get((SELECT value::UUID FROM _rv_values WHERE key = 'sale_old'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'r_old_10list', public.sale_list(NULL, NULL, NULL, NULL, 200, 0)::TEXT;
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_old_owner', public.sale_get((SELECT value::UUID FROM _rv_values WHERE key = 'sale_old'))::TEXT;
SELECT pg_temp.catat(29, 'Kasir 7 hari: 5 hari terlihat, 10 hari AUTH2/di luar list; OWNER tetap melihat',
  '5=ok+list, 10=AUTH2+tanpa list, owner=ok',
  q.aktual, q.ok)
FROM (
  SELECT format('5=%s/%s 10=%s/%s owner=%s',
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_old_5get'),
    pg_temp.rv_list_has((SELECT value::JSONB FROM _rv_values WHERE key = 'r_old_5list'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'sale_old')),
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_old_10get'),
    pg_temp.rv_list_has((SELECT value::JSONB FROM _rv_values WHERE key = 'r_old_10list'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'sale_old')),
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_old_owner')) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_old_5get') = 'true'
    AND pg_temp.rv_list_has((SELECT value::JSONB FROM _rv_values WHERE key = 'r_old_5list'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'sale_old'))
    AND (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_old_10get') = 'AUTH2'
    AND NOT pg_temp.rv_list_has((SELECT value::JSONB FROM _rv_values WHERE key = 'r_old_10list'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'sale_old'))
    AND (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_old_owner') = 'true' AS ok
) q;

-- Titik awal fase pembayaran (untuk uji "pembayaran tidak mengubah penjualan").
INSERT INTO _rv_values (key, value) VALUES
  ('pay_base_sales', pg_temp.rv_sales_count()::TEXT),
  ('pay_base_profit', pg_temp.rv_profit_sum()::TEXT);

-- ---------------------------------------------------------------------------
-- 30-32. Pembayaran tunai/transfer bertahap dan alokasi tertua dulu.
-- ---------------------------------------------------------------------------
INSERT INTO _rv_values (key, value) VALUES
  ('k_pay1', gen_random_uuid()::TEXT),
  ('k_cash_session_orig', (SELECT value FROM _rv_values WHERE key = 'k_cash_session')),
  ('k_epoch_orig', (SELECT value FROM _rv_values WHERE key = 'k_epoch')),
  ('rcp_before1', pg_temp.rv_rcp_counter()::TEXT),
  ('audit_before1', pg_temp.rv_audit_count('RECEIVABLE_PAYMENT')::TEXT),
  ('cash_before1', pg_temp.rv_cash_sum((SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session'))::TEXT);
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_pay1', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'), 8000, 'CASH', NULL,
  'cicilan pertama', (SELECT value::UUID FROM _rv_values WHERE key = 'k_pay1'),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'grp1', value::JSONB #>> '{data,payment_group_id}' FROM _rv_values WHERE key = 'r_pay1';
INSERT INTO _rv_values (key, value)
SELECT 'num1', value::JSONB #>> '{data,payment_number}' FROM _rv_values WHERE key = 'r_pay1';
SELECT pg_temp.catat(30, 'Bayar tunai 8000 (OWNER): R1 OPEN 8000, baris CASH bersesi kas, kas +8000, nomor RCP +1, audit +1',
  'ok; rcv=8000/OPEN; kas 8000; nomor RCP; counter+1; audit+1',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s rcv=%s/%s kas=%s nomor=%s counter=%s audit=%s sesi=%s',
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_pay1'),
    pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'), 'paid_total'),
    pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'), 'status'),
    pg_temp.rv_cash_kind_sum('RECEIVABLE_CASH', (SELECT value FROM _rv_values WHERE key = 'grp1')),
    (SELECT value FROM _rv_values WHERE key = 'num1'),
    pg_temp.rv_rcp_counter() - (SELECT value::INT FROM _rv_values WHERE key = 'rcp_before1'),
    pg_temp.rv_audit_count('RECEIVABLE_PAYMENT') - (SELECT value::INT FROM _rv_values WHERE key = 'audit_before1'),
    pg_temp.rv_group_cash_nosession(
      (SELECT value::UUID FROM _rv_values WHERE key = 'grp1'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session'))) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_pay1') = 'true'
    AND pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'), 'paid_total')::BIGINT = 8000
    AND pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'), 'status') = 'OPEN'
    AND pg_temp.rv_cash_kind_sum('RECEIVABLE_CASH', (SELECT value FROM _rv_values WHERE key = 'grp1')) = 8000
    AND pg_temp.rv_cash_kind_count('RECEIVABLE_CASH', (SELECT value FROM _rv_values WHERE key = 'grp1')) = 1
    AND (SELECT value FROM _rv_values WHERE key = 'num1') ~ '^RCP-[0-9]{6}-[0-9]{3,}$'
    AND pg_temp.rv_rcp_counter() = (SELECT value::INT FROM _rv_values WHERE key = 'rcp_before1') + 1
    AND pg_temp.rv_audit_count('RECEIVABLE_PAYMENT') = (SELECT value::INT FROM _rv_values WHERE key = 'audit_before1') + 1
    AND (SELECT value::JSONB #> '{data,allocations}' -> 0 ->> 'receivable_id' FROM _rv_values WHERE key = 'r_pay1')
        = pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'), 'id')
    AND pg_temp.rv_group_cash_nosession(
      (SELECT value::UUID FROM _rv_values WHERE key = 'grp1'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session')) = 1 AS ok
) q;

INSERT INTO _rv_values (key, value)
SELECT 'r_pay2', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'), 13000, 'TRANSFER', NULL,
  'pelunasan R1 + sebagian R2', gen_random_uuid(),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'grp2', value::JSONB #>> '{data,payment_group_id}' FROM _rv_values WHERE key = 'r_pay2';
SELECT pg_temp.catat(31, 'Transfer 13000: alokasi tertua R1 lunas lalu R2 1000; 2 baris satu grup/nomor; tanpa kas',
  'ok; R1 PAID; R2=1000/OPEN; rows=2 nomor=1 urut R1,R2; sisa 4000; kas=0',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s R1=%s R2=%s rows=%s nomor=%s first=%s sisa=%s kas=%s',
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_pay2'),
    pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'), 'status'),
    pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_part'), 'paid_total'),
    pg_temp.rv_group_rows((SELECT value::UUID FROM _rv_values WHERE key = 'grp2')),
    pg_temp.rv_group_numbers((SELECT value::UUID FROM _rv_values WHERE key = 'grp2')),
    (SELECT value::JSONB #> '{data,allocations}' -> 0 ->> 'receivable_id' FROM _rv_values WHERE key = 'r_pay2'),
    (SELECT value::JSONB #>> '{data,remaining_total_after}' FROM _rv_values WHERE key = 'r_pay2'),
    pg_temp.rv_cash_kind_count('RECEIVABLE_CASH', (SELECT value FROM _rv_values WHERE key = 'grp2'))) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_pay2') = 'true'
    AND pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'), 'status') = 'PAID'
    AND pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_part'), 'paid_total')::BIGINT = 1000
    AND pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_part'), 'status') = 'OPEN'
    AND pg_temp.rv_group_rows((SELECT value::UUID FROM _rv_values WHERE key = 'grp2')) = 2
    AND pg_temp.rv_group_number_count((SELECT value::UUID FROM _rv_values WHERE key = 'grp2')) = 1
    AND (SELECT value FROM _rv_values WHERE key = 'grp2') <> (SELECT value FROM _rv_values WHERE key = 'grp1')
    AND (SELECT value::JSONB #> '{data,allocations}' -> 0 ->> 'receivable_id' FROM _rv_values WHERE key = 'r_pay2')
        = pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'), 'id')
    AND (SELECT value::JSONB #> '{data,allocations}' -> 1 ->> 'receivable_id' FROM _rv_values WHERE key = 'r_pay2')
        = pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_part'), 'id')
    AND (SELECT value::JSONB #>> '{data,receivable_count}' FROM _rv_values WHERE key = 'r_pay2')::INT = 2
    AND (SELECT value::JSONB #>> '{data,remaining_total_after}' FROM _rv_values WHERE key = 'r_pay2')::BIGINT = 4000
    AND pg_temp.rv_cash_kind_count('RECEIVABLE_CASH', (SELECT value FROM _rv_values WHERE key = 'grp2')) = 0 AS ok
) q;

INSERT INTO _rv_values (key, value)
SELECT 'r_pay3', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'), 4000, 'TRANSFER', NULL,
  NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(32, 'Transfer 4000 melunasi R2; piutang pelanggan A nol',
  'ok; R2 PAID; outstanding=0',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s R2=%s outstanding=%s open=%s',
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_pay3'),
    pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_part'), 'status'),
    pg_temp.rv_outstanding((SELECT value::UUID FROM _rv_values WHERE key = 'cust_a')),
    pg_temp.rv_open_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'))) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_pay3') = 'true'
    AND pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_part'), 'status') = 'PAID'
    AND pg_temp.rv_outstanding((SELECT value::UUID FROM _rv_values WHERE key = 'cust_a')) = 0
    AND pg_temp.rv_open_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_a')) = 0 AS ok
) q;

-- ---------------------------------------------------------------------------
-- 33-37. RCV01, RCV02, CSH03, kas tutup tetap terlihat (7 hari), buka ulang.
-- ---------------------------------------------------------------------------
INSERT INTO _rv_values (key, value) VALUES
  ('cnt_before_rcv01', pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'))::TEXT),
  ('rcp_before_rcv01', pg_temp.rv_rcp_counter()::TEXT);
INSERT INTO _rv_values (key, value)
SELECT 'r_rcv01', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'), 1000, 'CASH', NULL, NULL,
  gen_random_uuid(), (SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(33, 'Pelanggan tanpa piutang terbuka -> RCV01; tanpa baris/nomor/kas baru',
  'RCV01; jumlah baris & counter & kas tetap',
  q.aktual, q.ok)
FROM (
  SELECT format('code=%s rows=%s counter=%s',
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_rcv01'),
    pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_a')),
    pg_temp.rv_rcp_counter()) AS aktual,
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_rcv01') = 'RCV01'
    AND pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'))
        = (SELECT value::INT FROM _rv_values WHERE key = 'cnt_before_rcv01')
    AND pg_temp.rv_rcp_counter() = (SELECT value::INT FROM _rv_values WHERE key = 'rcp_before_rcv01') AS ok
) q;

SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_c2_sale', public.sale_create(
  jsonb_build_array(pg_temp.rv_line(
    (SELECT value::UUID FROM _rv_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _rv_values WHERE key = 'u_kg'), '0.4')),
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'),
  '{"credit":4000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'sale_c2', value::JSONB #>> '{data,sale_id}' FROM _rv_values WHERE key = 'r_c2_sale';
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'));
INSERT INTO _rv_values (key, value)
SELECT 'cnt_before_rcv02', pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'r_rcv02', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 5000, 'CASH', NULL, NULL,
  gen_random_uuid(), (SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(34, 'Pembayaran melebihi saldo pelanggan -> RCV02; paid_total tetap 0',
  'RCV02; R3=0; jumlah baris tetap',
  q.aktual, q.ok)
FROM (
  SELECT format('code=%s R3=%s rows=%s',
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_rcv02'),
    pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_c2'), 'paid_total'),
    pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'))) AS aktual,
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_rcv02') = 'RCV02'
    AND pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_c2'), 'paid_total') = '0'
    AND pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'))
        = (SELECT value::INT FROM _rv_values WHERE key = 'cnt_before_rcv02') AS ok
) q;

INSERT INTO _rv_values (key, value)
SELECT 'closed_n', pg_temp.rv_close_cash_all((SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'cnt_before_csh03', pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'rcp_before_csh03', pg_temp.rv_rcp_counter()::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'r_csh03', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 1000, 'CASH', NULL, NULL,
  gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(35, 'Bayar tunai tanpa sesi kas OPEN -> CSH03; tanpa tulisan/nomor maju',
  'CSH03; rows & counter tetap',
  q.aktual, q.ok)
FROM (
  SELECT format('closed=%s code=%s rows=%s counter=%s',
    (SELECT value FROM _rv_values WHERE key = 'closed_n'),
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_csh03'),
    pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_b')),
    pg_temp.rv_rcp_counter()) AS aktual,
    (SELECT value::INT FROM _rv_values WHERE key = 'closed_n') >= 1
    AND (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_csh03') = 'CSH03'
    AND pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'))
        = (SELECT value::INT FROM _rv_values WHERE key = 'cnt_before_csh03')
    AND pg_temp.rv_rcp_counter() = (SELECT value::INT FROM _rv_values WHERE key = 'rcp_before_csh03') AS ok
) q;

SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_get_closed_cash', public.sale_get((SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'r_list_closed_cash', public.sale_list(NULL, NULL, NULL, NULL, 200, 0)::TEXT;
SELECT pg_temp.catat(36, 'Kasir tetap melihat penjualannya saat kas tutup (aturan 7 hari, bukan sesi kas)',
  'get ok; list memuat; tanpa data biaya',
  q.aktual, q.ok)
FROM (
  SELECT format('get=%s list=%s',
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_get_closed_cash'),
    pg_temp.rv_list_has((SELECT value::JSONB FROM _rv_values WHERE key = 'r_list_closed_cash'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'sale_full'))) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_get_closed_cash') = 'true'
    AND NOT ((SELECT value FROM _rv_values WHERE key = 'r_get_closed_cash')
        ~ '(cogs|unit_cost|reference_cost|hpp|batch|profit)')
    AND pg_temp.rv_list_has((SELECT value::JSONB FROM _rv_values WHERE key = 'r_list_closed_cash'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'sale_full')) AS ok
) q;

RESET ROLE;
UPDATE _rv_values
SET value = pg_temp.rv_open_cash((SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'))::TEXT
WHERE key = 'k_cash_session';
SELECT pg_temp.catat(37, 'Sesi kas baru dibuka untuk lanjutan uji tunai',
  'sesi OPEN baru', q.aktual, q.ok)
FROM (
  SELECT format('open=%s', count(*)) AS aktual, count(*) = 1 AS ok
  FROM public.cash_sessions WHERE status = 'OPEN'
) q;
SET LOCAL ROLE authenticated;

-- ---------------------------------------------------------------------------
-- 38-42. Validasi pembayaran: nominal, metode, catatan, pelanggan.
-- ---------------------------------------------------------------------------
-- Titik awal fase pembayaran untuk uji "pembayaran bukan omzet".
INSERT INTO _rv_values (key, value) VALUES
  ('pay_base_sales', pg_temp.rv_sales_count()::TEXT),
  ('pay_base_profit', pg_temp.rv_profit_sum()::TEXT)
ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;

SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_amt0', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 0, 'CASH', NULL, NULL,
  gen_random_uuid(), (SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(38, 'Nominal 0 -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _rv_values WHERE key = 'r_amt0'), 'MD02');

INSERT INTO _rv_values (key, value)
SELECT 'r_amtneg', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), -100, 'CASH', NULL, NULL,
  gen_random_uuid(), (SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(39, 'Nominal negatif -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _rv_values WHERE key = 'r_amtneg'), 'MD02');

INSERT INTO _rv_values (key, value)
SELECT 'r_method', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 500, 'QRIS', NULL, NULL,
  gen_random_uuid(), (SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(40, 'Metode QRIS tidak diterima -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _rv_values WHERE key = 'r_method'), 'MD02');

INSERT INTO _rv_values (key, value)
SELECT 'r_note', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 500, 'CASH', NULL,
  repeat('x', 501), gen_random_uuid(),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(41, 'Catatan 501 karakter -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _rv_values WHERE key = 'r_note'), 'MD02');

INSERT INTO _rv_values (key, value)
SELECT 'r_no_customer', public.receivable_payment_record(
  gen_random_uuid(), 500, 'CASH', NULL, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(42, 'Pelanggan tidak ditemukan -> MD03',
  '{ok:false, MD03}', (SELECT value::JSONB FROM _rv_values WHERE key = 'r_no_customer'), 'MD03');

-- ---------------------------------------------------------------------------
-- 43-49. Persetujuan kasir: APR01, APR04 x3, sah, APR03, APR02.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_apr01', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 1000, 'CASH', NULL, NULL,
  gen_random_uuid(), (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(43, 'Kasir tanpa persetujuan -> APR01; paid_total tetap 0',
  'APR01; R3=0; tanpa baris',
  q.aktual, q.ok)
FROM (
  SELECT format('code=%s R3=%s rows=%s',
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_apr01'),
    pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_c2'), 'paid_total'),
    pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'))) AS aktual,
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_apr01') = 'APR01'
    AND pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_c2'), 'paid_total') = '0'
    AND pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_b')) = 0 AS ok
) q;

INSERT INTO _rv_values (key, value)
SELECT 'appr_disc', pg_temp.rv_grant(
  (SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'),
  '402917', 'DISCOUNT',
  jsonb_build_object('op', 'SALE_DISCOUNT',
    'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'),
    'lines', '[]'::JSONB),
  1000);
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_apr04_action', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 1000, 'CASH',
  (SELECT value::UUID FROM _rv_values WHERE key = 'appr_disc'), NULL,
  gen_random_uuid(), (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(44, 'Persetujuan aksi DISCOUNT dipakai untuk piutang -> APR04',
  '{ok:false, APR04}', (SELECT value::JSONB FROM _rv_values WHERE key = 'r_apr04_action'), 'APR04');

INSERT INTO _rv_values (key, value)
SELECT 'appr_amount', pg_temp.rv_grant(
  (SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'),
  '402917', 'RECEIVABLE_PAYMENT',
  jsonb_build_object('op', 'RECEIVABLE_PAYMENT',
    'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'),
    'method', 'CASH'),
  5000);
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_apr04_amount', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 1000, 'CASH',
  (SELECT value::UUID FROM _rv_values WHERE key = 'appr_amount'), NULL,
  gen_random_uuid(), (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(45, 'Nominal persetujuan 5000 dipakai untuk 1000 -> APR04',
  '{ok:false, APR04}', (SELECT value::JSONB FROM _rv_values WHERE key = 'r_apr04_amount'), 'APR04');

INSERT INTO _rv_values (key, value)
SELECT 'appr_method', pg_temp.rv_grant(
  (SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'),
  '402917', 'RECEIVABLE_PAYMENT',
  jsonb_build_object('op', 'RECEIVABLE_PAYMENT',
    'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'),
    'method', 'CASH'),
  1000);
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_apr04_method', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 1000, 'TRANSFER',
  (SELECT value::UUID FROM _rv_values WHERE key = 'appr_method'), NULL,
  gen_random_uuid(), (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(46, 'Persetujuan metode CASH dipakai untuk TRANSFER -> APR04',
  '{ok:false, APR04}', (SELECT value::JSONB FROM _rv_values WHERE key = 'r_apr04_method'), 'APR04');

INSERT INTO _rv_values (key, value)
SELECT 'appr_ok', pg_temp.rv_grant(
  (SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'),
  '402917', 'RECEIVABLE_PAYMENT',
  jsonb_build_object('op', 'RECEIVABLE_PAYMENT',
    'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'),
    'method', 'CASH'),
  1000);
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_kasir_cash', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 1000, 'CASH',
  (SELECT value::UUID FROM _rv_values WHERE key = 'appr_ok'), 'kasir tunai',
  gen_random_uuid(), (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'grp_kasir_cash', value::JSONB #>> '{data,payment_group_id}'
FROM _rv_values WHERE key = 'r_kasir_cash';
SELECT pg_temp.catat(47, 'Kasir dengan persetujuan sah: ok, approval terkonsumsi ref receivable:<grup>, baris+audit+sesi benar',
  'ok; consumed=receivable:<grp>; R3=1000; baris & kas ber-approval',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s consumed=%s ref=%s R3=%s baris=%s kas=%s',
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_kasir_cash'),
    pg_temp.rv_appr_consumed((SELECT value::UUID FROM _rv_values WHERE key = 'appr_ok')),
    pg_temp.rv_appr_ref((SELECT value::UUID FROM _rv_values WHERE key = 'appr_ok')),
    pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_c2'), 'paid_total'),
    pg_temp.rv_group_filtered(
      (SELECT value::UUID FROM _rv_values WHERE key = 'grp_kasir_cash'), 'CASH',
      (SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'appr_ok')),
    pg_temp.rv_cash_approval_count(
      (SELECT value FROM _rv_values WHERE key = 'grp_kasir_cash'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'appr_ok'))) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_kasir_cash') = 'true'
    AND pg_temp.rv_appr_consumed((SELECT value::UUID FROM _rv_values WHERE key = 'appr_ok'))
    AND pg_temp.rv_appr_ref((SELECT value::UUID FROM _rv_values WHERE key = 'appr_ok'))
        = 'receivable:' || (SELECT value FROM _rv_values WHERE key = 'grp_kasir_cash')
    AND pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_c2'), 'paid_total')::BIGINT = 1000
    AND pg_temp.rv_group_filtered(
      (SELECT value::UUID FROM _rv_values WHERE key = 'grp_kasir_cash'), 'CASH',
      (SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'appr_ok')) = 1
    AND pg_temp.rv_cash_approval_count(
      (SELECT value FROM _rv_values WHERE key = 'grp_kasir_cash'),
      (SELECT value::UUID FROM _rv_values WHERE key = 'appr_ok')) = 1 AS ok
) q;

RESET ROLE;
INSERT INTO _rv_values (key, value)
SELECT 'appr_expired', pg_temp.rv_expired_approval(
  (SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'),
  jsonb_build_object('op', 'RECEIVABLE_PAYMENT',
    'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'),
    'method', 'CASH'), 500)::TEXT;
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_apr03', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 500, 'CASH',
  (SELECT value::UUID FROM _rv_values WHERE key = 'appr_expired'), NULL,
  gen_random_uuid(), (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(48, 'Persetujuan kedaluwarsa -> APR03',
  '{ok:false, APR03}', (SELECT value::JSONB FROM _rv_values WHERE key = 'r_apr03'), 'APR03');

INSERT INTO _rv_values (key, value)
SELECT 'r_apr02', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 1000, 'CASH',
  (SELECT value::UUID FROM _rv_values WHERE key = 'appr_ok'), NULL,
  gen_random_uuid(), (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(49, 'Persetujuan dipakai ulang -> APR02; paid_total tetap 1000',
  'APR02; R3=1000',
  (SELECT value FROM _rv_values WHERE key = 'r_apr02'),
  (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_apr02') = 'APR02'
  AND pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_c2'), 'paid_total') = '1000');

-- ---------------------------------------------------------------------------
-- 50. Atomisitas: gagal SETELAH konsumsi persetujuan tidak membakar apa pun.
-- ---------------------------------------------------------------------------
INSERT INTO _rv_values (key, value)
SELECT 'appr_atomic', pg_temp.rv_grant(
  (SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'),
  '402917', 'RECEIVABLE_PAYMENT',
  jsonb_build_object('op', 'RECEIVABLE_PAYMENT',
    'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'),
    'method', 'CASH'),
  1000);
INSERT INTO _rv_values (key, value) VALUES
  ('rcp_before_atomic', pg_temp.rv_rcp_counter()::TEXT),
  ('cash_before_atomic', pg_temp.rv_cash_sum((SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session'))::TEXT),
  ('rows_before_atomic', pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'))::TEXT);
RESET ROLE;
CREATE TRIGGER rv_fail_ins BEFORE INSERT ON public.receivable_payments
  FOR EACH ROW EXECUTE FUNCTION pg_temp.rv_fail_row();
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_atomic', pg_temp.rv_atomic_try(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 1000,
  (SELECT value::UUID FROM _rv_values WHERE key = 'appr_atomic'), gen_random_uuid());
RESET ROLE;
DROP TRIGGER rv_fail_ins ON public.receivable_payments;
SET LOCAL ROLE authenticated;
SELECT pg_temp.catat(50, 'Gagal setelah konsumsi persetujuan: approval tidak terbakar, tiada baris, nomor & kas tidak maju',
  'ERR:RV999; approval belum dipakai; rows/counter/kas/R3 tetap',
  q.aktual, q.ok)
FROM (
  SELECT format('hasil=%s consumed=%s rows=%s counter=%s kas=%s R3=%s',
    (SELECT value FROM _rv_values WHERE key = 'r_atomic'),
    pg_temp.rv_appr_consumed((SELECT value::UUID FROM _rv_values WHERE key = 'appr_atomic')),
    pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_b')),
    pg_temp.rv_rcp_counter(),
    pg_temp.rv_cash_sum((SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session')),
    pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_c2'), 'paid_total')) AS aktual,
    (SELECT value FROM _rv_values WHERE key = 'r_atomic') = 'ERR:RV999'
    AND NOT pg_temp.rv_appr_consumed((SELECT value::UUID FROM _rv_values WHERE key = 'appr_atomic'))
    AND pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'))
        = (SELECT value::INT FROM _rv_values WHERE key = 'rows_before_atomic')
    AND pg_temp.rv_rcp_counter() = (SELECT value::INT FROM _rv_values WHERE key = 'rcp_before_atomic')
    AND pg_temp.rv_cash_sum((SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session'))
        = (SELECT value::BIGINT FROM _rv_values WHERE key = 'cash_before_atomic')
    AND pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_c2'), 'paid_total') = '1000' AS ok
) q;

-- ---------------------------------------------------------------------------
-- 51-53. SES02, MD02 sesi kasir, transfer kasir tanpa kas.
-- ---------------------------------------------------------------------------
INSERT INTO _rv_values (key, value)
SELECT 'r_ses02', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 500, 'CASH', NULL, NULL,
  gen_random_uuid(), (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch') + 999)::TEXT;
SELECT pg_temp.catat_rpc(51, 'Epoch sesi kasir usang -> SES02',
  '{ok:false, SES02}', (SELECT value::JSONB FROM _rv_values WHERE key = 'r_ses02'), 'SES02');

INSERT INTO _rv_values (key, value)
SELECT 'r_no_cs', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 500, 'CASH', NULL, NULL,
  gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(52, 'Kasir tanpa p_cashier_session_id -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _rv_values WHERE key = 'r_no_cs'), 'MD02');

INSERT INTO _rv_values (key, value)
SELECT 'appr_trf', pg_temp.rv_grant(
  (SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'),
  '402917', 'RECEIVABLE_PAYMENT',
  jsonb_build_object('op', 'RECEIVABLE_PAYMENT',
    'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'),
    'method', 'TRANSFER'),
  1000);
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_kasir_trf', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 1000, 'TRANSFER',
  (SELECT value::UUID FROM _rv_values WHERE key = 'appr_trf'), 'kasir transfer',
  gen_random_uuid(), (SELECT value::UUID FROM _rv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'grp_kasir_trf', value::JSONB #>> '{data,payment_group_id}'
FROM _rv_values WHERE key = 'r_kasir_trf';
SELECT pg_temp.catat(53, 'Transfer kasir dengan persetujuan sah: ok, tanpa sesi kas/gerak kas, R3=2000',
  'ok; cash_session_id null; kas=0; R3=2000',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s sesi_null=%s kas=%s R3=%s',
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_kasir_trf'),
    pg_temp.rv_group_transfer_nosession((SELECT value::UUID FROM _rv_values WHERE key = 'grp_kasir_trf')),
    pg_temp.rv_cash_kind_count('RECEIVABLE_CASH', (SELECT value FROM _rv_values WHERE key = 'grp_kasir_trf')),
    pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_c2'), 'paid_total')) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_kasir_trf') = 'true'
    AND pg_temp.rv_group_transfer_nosession((SELECT value::UUID FROM _rv_values WHERE key = 'grp_kasir_trf')) = 1
    AND pg_temp.rv_cash_kind_count('RECEIVABLE_CASH', (SELECT value FROM _rv_values WHERE key = 'grp_kasir_trf')) = 0
    AND pg_temp.rv_rcv_field((SELECT value::UUID FROM _rv_values WHERE key = 'sale_c2'), 'paid_total')::BIGINT = 2000 AS ok
) q;

-- ---------------------------------------------------------------------------
-- 24. receivable_payments append-only (dijalankan setelah ada baris).
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(24, 'receivable_payments append-only: UPDATE dan DELETE ditolak 42501',
  'update=42501 delete=42501',
  q.aktual, q.ok)
FROM (
  SELECT format('update=%s delete=%s',
    pg_temp.rv_err(format('UPDATE public.receivable_payments SET amount = amount + 1 WHERE id = %L',
      (SELECT value::JSONB #> '{data,allocations}' -> 0 ->> 'payment_id' FROM _rv_values WHERE key = 'r_pay1'))),
    pg_temp.rv_err(format('DELETE FROM public.receivable_payments WHERE id = %L',
      (SELECT value::JSONB #> '{data,allocations}' -> 0 ->> 'payment_id' FROM _rv_values WHERE key = 'r_pay1')))) AS aktual,
    pg_temp.rv_err(format('UPDATE public.receivable_payments SET amount = amount + 1 WHERE id = %L',
      (SELECT value::JSONB #> '{data,allocations}' -> 0 ->> 'payment_id' FROM _rv_values WHERE key = 'r_pay1'))) = '42501'
    AND pg_temp.rv_err(format('DELETE FROM public.receivable_payments WHERE id = %L',
      (SELECT value::JSONB #> '{data,allocations}' -> 0 ->> 'payment_id' FROM _rv_values WHERE key = 'r_pay1'))) = '42501' AS ok
) q;

-- ---------------------------------------------------------------------------
-- 54-55. Idempotensi pembayaran: replay dan konflik payload.
-- ---------------------------------------------------------------------------
INSERT INTO _rv_values (key, value)
SELECT 'cnt_before_replay', pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'))::TEXT;
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_replay', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'), 8000, 'CASH', NULL,
  'cicilan pertama', (SELECT value::UUID FROM _rv_values WHERE key = 'k_pay1'),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session_orig'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch_orig'))::TEXT;
SELECT pg_temp.catat(54, 'Replay idempoten: grup/nomor sama, tanpa baris baru',
  'grup & nomor sama; baris grup 1; jumlah baris pelanggan tetap',
  q.aktual, q.ok)
FROM (
  SELECT format('grup=%s nomor=%s rows=%s cnt=%s',
    (SELECT value::JSONB #>> '{data,payment_group_id}' FROM _rv_values WHERE key = 'r_replay'),
    (SELECT value::JSONB #>> '{data,payment_number}' FROM _rv_values WHERE key = 'r_replay'),
    pg_temp.rv_group_rows((SELECT value::UUID FROM _rv_values WHERE key = 'grp1')),
    pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'))) AS aktual,
    (SELECT value::JSONB #>> '{data,payment_group_id}' FROM _rv_values WHERE key = 'r_replay')
        = (SELECT value FROM _rv_values WHERE key = 'grp1')
    AND (SELECT value::JSONB #>> '{data,payment_number}' FROM _rv_values WHERE key = 'r_replay')
        = (SELECT value FROM _rv_values WHERE key = 'num1')
    AND pg_temp.rv_group_rows((SELECT value::UUID FROM _rv_values WHERE key = 'grp1')) = 1
    AND pg_temp.rv_payment_count((SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'))
        = (SELECT value::INT FROM _rv_values WHERE key = 'cnt_before_replay') AS ok
) q;

INSERT INTO _rv_values (key, value)
SELECT 'r_idem_conflict', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'), 9000, 'CASH', NULL,
  'cicilan pertama', (SELECT value::UUID FROM _rv_values WHERE key = 'k_pay1'),
  (SELECT value::UUID FROM _rv_values WHERE key = 'k_cash_session_orig'),
  (SELECT value::BIGINT FROM _rv_values WHERE key = 'k_epoch_orig'))::TEXT;
SELECT pg_temp.catat_rpc(55, 'Key idempotensi sama dengan payload beda -> IDE01',
  '{ok:false, IDE01}', (SELECT value::JSONB FROM _rv_values WHERE key = 'r_idem_conflict'), 'IDE01');

-- Pelunasan piutang pelanggan CustOld (sisa data uji 7 hari).
INSERT INTO _rv_values (key, value)
SELECT 'r_old_pay', public.receivable_payment_record(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_old'), 1000, 'TRANSFER', NULL, NULL,
  gen_random_uuid(), NULL, NULL)::TEXT;

-- ---------------------------------------------------------------------------
-- 56. Pembayaran piutang bukan omzet: penjualan, HPP, laba tidak berubah.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(56, 'Pembayaran piutang tidak menambah penjualan/HPP/laba',
  'jumlah sales & SUM(line_net-cogs) sama dengan sebelum pembayaran',
  q.aktual, q.ok)
FROM (
  SELECT format('sales=%s profit=%s',
    pg_temp.rv_sales_count() - (SELECT value::INT FROM _rv_values WHERE key = 'pay_base_sales'),
    pg_temp.rv_profit_sum() - (SELECT value::BIGINT FROM _rv_values WHERE key = 'pay_base_profit')) AS aktual,
    pg_temp.rv_sales_count() = (SELECT value::INT FROM _rv_values WHERE key = 'pay_base_sales')
    AND pg_temp.rv_profit_sum() = (SELECT value::BIGINT FROM _rv_values WHERE key = 'pay_base_profit') AS ok
) q;

-- ---------------------------------------------------------------------------
-- 57-59. receivable_summary_list: OWNER, CASHIER, hanya-outstanding, cari, limit.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'OWNER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_sum_owner', public.receivable_summary_list(NULL, true, 50, 0)::TEXT;
SELECT pg_temp.catat(57, 'Ringkasan OWNER: hanya CustB terbuka 2000; CustA (lunas) tidak tampil; totals benar',
  'ok; 1 item CustB 2000; total_outstanding=2000; open=1',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s items=%s has_b=%s has_a=%s total=%s open=%s',
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_sum_owner'),
    jsonb_array_length((SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_owner')),
    (SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_owner')
      @> jsonb_build_array(jsonb_build_object(
        'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 'outstanding', 2000)),
    (SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_owner')
      @> jsonb_build_array(jsonb_build_object(
        'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'))),
    (SELECT value::JSONB #>> '{data,totals,total_outstanding}' FROM _rv_values WHERE key = 'r_sum_owner'),
    (SELECT value::JSONB #>> '{data,totals,open_receivable_count}' FROM _rv_values WHERE key = 'r_sum_owner')) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_sum_owner') = 'true'
    AND jsonb_array_length((SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_owner')) = 1
    AND (SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_owner')
      @> jsonb_build_array(jsonb_build_object(
        'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 'outstanding', 2000))
    AND NOT ((SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_owner')
      @> jsonb_build_array(jsonb_build_object(
        'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'))))
    AND (SELECT value::JSONB #>> '{data,totals,total_outstanding}' FROM _rv_values WHERE key = 'r_sum_owner')::BIGINT = 2000
    AND (SELECT value::JSONB #>> '{data,totals,open_receivable_count}' FROM _rv_values WHERE key = 'r_sum_owner')::INT = 1 AS ok
) q;

SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER'));
INSERT INTO _rv_values (key, value)
SELECT 'r_sum_cashier', public.receivable_summary_list(NULL, true, 50, 0)::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'r_sum_all', public.receivable_summary_list(NULL, false, 200, 0)::TEXT;
SELECT pg_temp.catat(58, 'Ringkasan CASHIER sama; p_only_outstanding=false menampilkan CustA (lunas) dan CustB',
  'ok; cashier: CustB 2000; semua: CustA 0 & CustB 2000',
  q.aktual, q.ok)
FROM (
  SELECT format('cashier=%s has_b=%s all=%s has_a0=%s',
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_sum_cashier'),
    (SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_cashier')
      @> jsonb_build_array(jsonb_build_object(
        'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 'outstanding', 2000)),
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_sum_all'),
    (SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_all')
      @> jsonb_build_array(jsonb_build_object(
        'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'), 'outstanding', 0))) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_sum_cashier') = 'true'
    AND (SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_cashier')
      @> jsonb_build_array(jsonb_build_object(
        'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 'outstanding', 2000))
    AND (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_sum_all') = 'true'
    AND (SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_all')
      @> jsonb_build_array(jsonb_build_object(
        'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'), 'outstanding', 0))
    AND (SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_all')
      @> jsonb_build_array(jsonb_build_object(
        'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'), 'outstanding', 2000)) AS ok
) q;

INSERT INTO _rv_values (key, value)
SELECT 'r_sum_name', public.receivable_summary_list(
  (SELECT value FROM _rv_values WHERE key = 'prefix') || ' CustB', true, 50, 0)::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'r_sum_phone', public.receivable_summary_list(
  (SELECT value FROM _rv_values WHERE key = 'phone_b'), false, 50, 0)::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'r_sum_limit1', public.receivable_summary_list(NULL, false, 1, 0)::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'r_sum_limit0', public.receivable_summary_list(NULL, true, 0, 0)::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'r_sum_limit201', public.receivable_summary_list(NULL, true, 201, 0)::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'r_sum_offset', public.receivable_summary_list(NULL, true, 50, -1)::TEXT;
SELECT pg_temp.catat(59, 'Ringkasan: cari nama/telepon, limit 1, limit 0/201 & offset negatif ditolak MD02',
  'cari=ok; limit1=1 item; 0/201/-1=MD02',
  q.aktual, q.ok)
FROM (
  SELECT format('nama=%s telepon=%s limit1=%s l0=%s l201=%s off=%s',
    (SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_name')
      @> jsonb_build_array(jsonb_build_object(
        'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'))),
    (SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_phone')
      @> jsonb_build_array(jsonb_build_object(
        'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b'))),
    jsonb_array_length((SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_limit1')),
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_sum_limit0'),
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_sum_limit201'),
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_sum_offset')) AS aktual,
    (SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_name')
      @> jsonb_build_array(jsonb_build_object(
        'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b')))
    AND (SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_phone')
      @> jsonb_build_array(jsonb_build_object(
        'customer_id', (SELECT value::UUID FROM _rv_values WHERE key = 'cust_b')))
    AND jsonb_array_length((SELECT value::JSONB #> '{data,items}' FROM _rv_values WHERE key = 'r_sum_limit1')) = 1
    AND (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_sum_limit0') = 'MD02'
    AND (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_sum_limit201') = 'MD02'
    AND (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_sum_offset') = 'MD02' AS ok
) q;

-- ---------------------------------------------------------------------------
-- 60-61. receivable_customer_get: saldo, daftar piutang, riwayat bayar.
-- ---------------------------------------------------------------------------
INSERT INTO _rv_values (key, value)
SELECT 'r_cust_get', public.receivable_customer_get(
  (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'))::TEXT;
SELECT pg_temp.catat(60, 'customer_get CASHIER CustA: outstanding 0, 2 piutang PAID, 4 baris pembayaran, tanpa biaya',
  'ok; outstanding=0; piutang=2/PAID; bayar=4 total 25000; tanpa kata biaya',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s outstanding=%s piutang=%s paid=%s bayar=%s total=%s urut=%s',
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_cust_get'),
    (SELECT value::JSONB #>> '{data,outstanding}' FROM _rv_values WHERE key = 'r_cust_get'),
    jsonb_array_length((SELECT value::JSONB #> '{data,receivables}' FROM _rv_values WHERE key = 'r_cust_get')),
    (SELECT count(*) FROM jsonb_array_elements(
      (SELECT value::JSONB #> '{data,receivables}' FROM _rv_values WHERE key = 'r_cust_get')) e
      WHERE e ->> 'status' = 'PAID'),
    jsonb_array_length((SELECT value::JSONB #> '{data,payments}' FROM _rv_values WHERE key = 'r_cust_get')),
    (SELECT COALESCE(SUM((e ->> 'amount')::BIGINT), 0)
      FROM jsonb_array_elements((SELECT value::JSONB #> '{data,payments}' FROM _rv_values WHERE key = 'r_cust_get')) e),
    (SELECT (value::JSONB #> '{data,payments}' -> 0 ->> 'paid_at')::TIMESTAMPTZ
        >= (value::JSONB #> '{data,payments}' -> -1 ->> 'paid_at')::TIMESTAMPTZ
      FROM _rv_values WHERE key = 'r_cust_get')) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _rv_values WHERE key = 'r_cust_get') = 'true'
    AND (SELECT value::JSONB #>> '{data,outstanding}' FROM _rv_values WHERE key = 'r_cust_get')::BIGINT = 0
    AND jsonb_array_length((SELECT value::JSONB #> '{data,receivables}' FROM _rv_values WHERE key = 'r_cust_get')) = 2
    AND (SELECT count(*) FROM jsonb_array_elements(
      (SELECT value::JSONB #> '{data,receivables}' FROM _rv_values WHERE key = 'r_cust_get')) e
      WHERE e ->> 'status' = 'PAID') = 2
    AND jsonb_array_length((SELECT value::JSONB #> '{data,payments}' FROM _rv_values WHERE key = 'r_cust_get')) = 4
    AND (SELECT COALESCE(SUM((e ->> 'amount')::BIGINT), 0)
      FROM jsonb_array_elements((SELECT value::JSONB #> '{data,payments}' FROM _rv_values WHERE key = 'r_cust_get')) e) = 25000
    AND NOT ((SELECT value FROM _rv_values WHERE key = 'r_cust_get')
        ~ '(cogs|unit_cost|reference_cost|hpp|batch|profit)') AS ok
) q;

INSERT INTO _rv_values (key, value)
SELECT 'r_cust_missing', public.receivable_customer_get(gen_random_uuid())::TEXT;
INSERT INTO _rv_values (key, value)
SELECT 'r_cust_null', public.receivable_customer_get(NULL)::TEXT;
SELECT pg_temp.catat(61, 'customer_get pelanggan tidak ada -> MD03; tanpa id -> MD02',
  'MD03 / MD02',
  q.aktual, q.ok)
FROM (
  SELECT format('missing=%s null=%s',
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_cust_missing'),
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_cust_null')) AS aktual,
    (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_cust_missing') = 'MD03'
    AND (SELECT value::JSONB ->> 'code' FROM _rv_values WHERE key = 'r_cust_null') = 'MD02' AS ok
) q;

-- ---------------------------------------------------------------------------
-- 62. Profil nonaktif: ketiga RPC piutang AUTH1.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _rv_fixture WHERE label = 'CASHIER_BAD'));
INSERT INTO _rv_values (key, value)
SELECT 'r_inactive_all', jsonb_build_object(
  'summary', public.receivable_summary_list(NULL, true, 50, 0),
  'cust', public.receivable_customer_get((SELECT value::UUID FROM _rv_values WHERE key = 'cust_a')),
  'pay', public.receivable_payment_record(
    (SELECT value::UUID FROM _rv_values WHERE key = 'cust_a'), 1000, 'CASH', NULL, NULL, NULL, NULL, NULL)
)::TEXT;
SELECT pg_temp.catat(62, 'Profil nonaktif: summary/customer_get/payment_record AUTH1',
  'summary/cust/pay = AUTH1',
  (SELECT value FROM _rv_values WHERE key = 'r_inactive_all'),
  (SELECT value::JSONB #>> '{summary,code}' FROM _rv_values WHERE key = 'r_inactive_all') = 'AUTH1'
  AND (SELECT value::JSONB #>> '{cust,code}' FROM _rv_values WHERE key = 'r_inactive_all') = 'AUTH1'
  AND (SELECT value::JSONB #>> '{pay,code}' FROM _rv_values WHERE key = 'r_inactive_all') = 'AUTH1');

-- ---------------------------------------------------------------------------
-- 63. Audit: satu baris per pembayaran sukses, tanpa PIN/hash.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(63, 'Audit RECEIVABLE_PAYMENT bertambah 6 (pembayaran sukses), tanpa PIN/hash',
  'delta=6; leak PIN=0; tanpa pin_hash',
  q.aktual, q.ok)
FROM (
  SELECT format('delta=%s leak=%s hash=%s',
    pg_temp.rv_audit_count('RECEIVABLE_PAYMENT') - (SELECT value::INT FROM _rv_values WHERE key = 'base_audit_receivable'),
    pg_temp.rv_audit_leak('731854') + pg_temp.rv_audit_leak('402917') + pg_temp.rv_audit_leak('685230'),
    (SELECT count(*) FROM public.audit_logs
      WHERE action = 'RECEIVABLE_PAYMENT'
        AND (COALESCE(new_values::TEXT, '') || COALESCE(metadata::TEXT, '')) LIKE '%pin_hash%')) AS aktual,
    pg_temp.rv_audit_count('RECEIVABLE_PAYMENT') - (SELECT value::INT FROM _rv_values WHERE key = 'base_audit_receivable') = 6
    AND pg_temp.rv_audit_leak('731854') + pg_temp.rv_audit_leak('402917') + pg_temp.rv_audit_leak('685230') = 0
    AND (SELECT count(*) FROM public.audit_logs
      WHERE action = 'RECEIVABLE_PAYMENT'
        AND (COALESCE(new_values::TEXT, '') || COALESCE(metadata::TEXT, '')) LIKE '%pin_hash%') = 0 AS ok
) q;

-- ---------------------------------------------------------------------------
-- 64. Konsistensi akhir seluruh data piutang.
-- ---------------------------------------------------------------------------
RESET ROLE;
SELECT pg_temp.catat(64, 'Konsistensi: payments=final, receivable=kredit, paid_total=SUM baris, status, kas=cash rows, nomor grup',
  'pelanggaran=0 semua',
  q.aktual, q.ok)
FROM (
  SELECT format('pay=%s credit=%s paid=%s status=%s kas=%s grup=%s',
    (SELECT count(*) FROM public.sales s
      WHERE (SELECT COALESCE(SUM(amount), 0) FROM public.sale_payments sp WHERE sp.sale_id = s.id)
            <> s.total_final),
    (SELECT count(*) FROM public.sales s
      LEFT JOIN public.receivables r ON r.sale_id = s.id
      WHERE (s.credit_amount > 0 AND (r.id IS NULL OR r.original_amount <> s.credit_amount))
         OR (s.credit_amount = 0 AND r.id IS NOT NULL)),
    (SELECT count(*) FROM public.receivables r
      WHERE r.paid_total <> (SELECT COALESCE(SUM(amount), 0)
        FROM public.receivable_payments rp WHERE rp.receivable_id = r.id)),
    (SELECT count(*) FROM public.receivables r
      WHERE r.status <> CASE WHEN r.paid_total = r.original_amount THEN 'PAID' ELSE 'OPEN' END),
    (SELECT COALESCE(SUM(amount), 0) FROM public.cash_movements WHERE kind = 'RECEIVABLE_CASH')
      - (SELECT COALESCE(SUM(amount), 0) FROM public.receivable_payments WHERE method = 'CASH'),
    (SELECT count(*) FROM (
      SELECT payment_group_id FROM public.receivable_payments
      GROUP BY payment_group_id HAVING count(DISTINCT payment_number) <> 1) g)) AS aktual,
    (SELECT count(*) FROM public.sales s
      WHERE (SELECT COALESCE(SUM(amount), 0) FROM public.sale_payments sp WHERE sp.sale_id = s.id)
            <> s.total_final) = 0
    AND (SELECT count(*) FROM public.sales s
      LEFT JOIN public.receivables r ON r.sale_id = s.id
      WHERE (s.credit_amount > 0 AND (r.id IS NULL OR r.original_amount <> s.credit_amount))
         OR (s.credit_amount = 0 AND r.id IS NOT NULL)) = 0
    AND (SELECT count(*) FROM public.receivables r
      WHERE r.paid_total <> (SELECT COALESCE(SUM(amount), 0)
        FROM public.receivable_payments rp WHERE rp.receivable_id = r.id)) = 0
    AND (SELECT count(*) FROM public.receivables r
      WHERE r.status <> CASE WHEN r.paid_total = r.original_amount THEN 'PAID' ELSE 'OPEN' END) = 0
    AND (SELECT COALESCE(SUM(amount), 0) FROM public.cash_movements WHERE kind = 'RECEIVABLE_CASH')
      = (SELECT COALESCE(SUM(amount), 0) FROM public.receivable_payments WHERE method = 'CASH')
    AND NOT EXISTS (SELECT 1 FROM public.receivable_payments WHERE method NOT IN ('CASH', 'TRANSFER'))
    AND NOT EXISTS (SELECT 1 FROM (
      SELECT payment_group_id FROM public.receivable_payments
      GROUP BY payment_group_id HAVING count(DISTINCT payment_number) <> 1) g) AS ok
) q;

RESET ROLE;

INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT 199, 'RINGKASAN', '0 gagal',
  format('%s lulus, %s gagal, %s total',
    count(*) FILTER (WHERE lulus),
    count(*) FILTER (WHERE lulus IS DISTINCT FROM TRUE),
    count(*)),
  count(*) FILTER (WHERE lulus IS DISTINCT FROM TRUE) = 0 AND count(*) > 0
FROM _verifikasi
WHERE urut < 199;

SELECT pemeriksaan, hasil_diharapkan, hasil_aktual, lulus
FROM _verifikasi ORDER BY urut;

ROLLBACK;

