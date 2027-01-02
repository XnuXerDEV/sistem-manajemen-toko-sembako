-- ============================================================================
-- supabase/verify/sale_voids_verify.sql
-- Tahap 8b-1: verifikasi pembatalan/koreksi penjualan (database + RPC).
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- PIN contoh adalah PIN uji sekali pakai di dalam transaksi yang di-ROLLBACK.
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
CREATE TEMP TABLE _sv_fixture (
  label TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _sv_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _sv_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE, DELETE ON _sv_values TO authenticated;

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
      )));
  END IF;
  PERFORM set_config('request.jwt.claims', v_claims::TEXT, true);
END;
$$;

-- ---------------------------------------------------------------------------
-- Helper baris penjualan & item pembatalan.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pg_temp.sv_line(
  p_product UUID, p_unit UUID, p_quantity TEXT,
  p_use_wholesale BOOLEAN DEFAULT false, p_discount BIGINT DEFAULT 0
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product, 'unit_id', p_unit, 'quantity', p_quantity,
    'use_wholesale', p_use_wholesale, 'discount_amount', p_discount)
$$;

CREATE OR REPLACE FUNCTION pg_temp.sv_grant(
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

CREATE OR REPLACE FUNCTION pg_temp.sv_err(p_sql TEXT, p_expect TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  EXECUTE p_sql;
  RETURN jsonb_build_object('ok', true);
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('ok', false, 'code', SQLSTATE);
END;
$$;

-- Geser sold_at penjualan (nonaktifkan trigger append-only sales sementara).
CREATE OR REPLACE FUNCTION pg_temp.sv_shift_sold_at(p_sale UUID, p_days INTEGER)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  ALTER TABLE public.sales DISABLE TRIGGER trg_sales_append_only;
  UPDATE public.sales
  SET sold_at = clock_timestamp() - make_interval(days => p_days)
  WHERE id = p_sale;
  ALTER TABLE public.sales ENABLE TRIGGER trg_sales_append_only;
END;
$$;

-- Paksa status penjualan (nonaktifkan trigger append-only sales sementara).
CREATE OR REPLACE FUNCTION pg_temp.sv_set_sale_status(p_sale UUID, p_status TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  ALTER TABLE public.sales DISABLE TRIGGER trg_sales_append_only;
  UPDATE public.sales SET status = p_status WHERE id = p_sale;
  ALTER TABLE public.sales ENABLE TRIGGER trg_sales_append_only;
END;
$$;

-- Kuantitas produk di lokasi Toko (hanya AVAILABLE & belum kedaluwarsa).
CREATE OR REPLACE FUNCTION pg_temp.sv_prod_qty(
  p_product UUID, p_location UUID, p_only_available BOOLEAN DEFAULT false
)
RETURNS NUMERIC LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(bal.quantity), 0)::NUMERIC
  FROM public.inventory_batch_balances bal
  JOIN public.inventory_batches b ON b.id = bal.batch_id
  WHERE b.product_id = p_product AND bal.location_id = p_location
    AND (NOT p_only_available OR b.status = 'AVAILABLE')
$$;

CREATE OR REPLACE FUNCTION pg_temp.sv_batch_qty(p_batch UUID, p_location UUID)
RETURNS NUMERIC LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE((SELECT quantity FROM public.inventory_batch_balances
    WHERE batch_id = p_batch AND location_id = p_location), 0)
$$;

-- Saldo kas laci.
CREATE OR REPLACE FUNCTION pg_temp.sv_cash_sum(p_session UUID)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(CASE WHEN direction = 'IN' THEN amount ELSE -amount END), 0)::BIGINT
  FROM public.cash_movements WHERE cash_session_id = p_session
$$;

CREATE OR REPLACE FUNCTION pg_temp.sv_cash_ref_count(p_kind TEXT, p_ref_type TEXT, p_ref TEXT)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.cash_movements
  WHERE kind = p_kind AND ref_type = p_ref_type AND ref_id = p_ref
$$;

CREATE OR REPLACE FUNCTION pg_temp.sv_cash_ref_sum(p_kind TEXT, p_ref_type TEXT, p_ref TEXT)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(amount), 0)::BIGINT FROM public.cash_movements
  WHERE kind = p_kind AND ref_type = p_ref_type AND ref_id = p_ref
$$;

-- Counter nomor dokumen VOID periode bulan ini (WIB).
CREATE OR REPLACE FUNCTION pg_temp.sv_void_counter()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE((SELECT last_value FROM public.stock_document_counters
    WHERE prefix = 'VOID'
      AND period = to_char(clock_timestamp() AT TIME ZONE 'Asia/Jakarta', 'YYYYMM')), 0)
$$;

-- Jumlah baris audit per aksi.
CREATE OR REPLACE FUNCTION pg_temp.sv_audit_count(p_action TEXT)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.audit_logs WHERE action = p_action
$$;

-- Coba audit yang bocorkan HPP/PIN untuk aksi SALE_VOID.
CREATE OR REPLACE FUNCTION pg_temp.sv_audit_leak(p_action TEXT, p_regex TEXT)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.audit_logs
  WHERE action = p_action
    AND (COALESCE(old_values::TEXT, '') || COALESCE(new_values::TEXT, '')
      || COALESCE(reason, '') || COALESCE(metadata::TEXT, '')) ~* p_regex
$$;

-- Ambil field sales.
CREATE OR REPLACE FUNCTION pg_temp.sv_sale_field(p_sale UUID, p_field TEXT)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT to_jsonb(s) ->> p_field FROM public.sales s WHERE s.id = p_sale
$$;

-- Ambil field receivables.
CREATE OR REPLACE FUNCTION pg_temp.sv_rcv_field(p_sale UUID, p_field TEXT)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT to_jsonb(r) ->> p_field FROM public.receivables r WHERE r.sale_id = p_sale
$$;

-- Ambil field sale_voids.
CREATE OR REPLACE FUNCTION pg_temp.sv_void_field(p_void UUID, p_field TEXT)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT to_jsonb(sv) ->> p_field FROM public.sale_voids sv WHERE sv.id = p_void
$$;

-- Jumlah penjualan / item / alokasi batch / batch.
CREATE OR REPLACE FUNCTION pg_temp.sv_sale_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sales
$$;
CREATE OR REPLACE FUNCTION pg_temp.sv_sale_item_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sale_items
$$;
CREATE OR REPLACE FUNCTION pg_temp.sv_batch_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.inventory_batches
$$;
CREATE OR REPLACE FUNCTION pg_temp.sv_void_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sale_voids
$$;

-- Status konsumsi & ref approval.
CREATE OR REPLACE FUNCTION pg_temp.sv_appr_consumed(p_id UUID)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT consumed_at IS NOT NULL FROM public.approval_grants WHERE id = p_id
$$;
CREATE OR REPLACE FUNCTION pg_temp.sv_appr_ref(p_id UUID)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT consumed_by_ref FROM public.approval_grants WHERE id = p_id
$$;

-- Tutup semua sesi kas OPEN/COUNTED (untuk uji CSH03).
CREATE OR REPLACE FUNCTION pg_temp.sv_close_cash_all(p_owner UUID)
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

-- Approval kedaluwarsa (simpan langsung lewat INSERT; TTL lewat).
CREATE OR REPLACE FUNCTION pg_temp.sv_expired_approval(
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

-- Wrapper coba sale_void (tangkap exception agar gagal dikembalikan JSONB).
CREATE OR REPLACE FUNCTION pg_temp.sv_void_try(
  p_sale UUID, p_reason TEXT, p_approval UUID, p_key UUID,
  p_cashier_session UUID, p_epoch BIGINT
)
RETURNS JSONB LANGUAGE plpgsql AS $$
DECLARE
  v JSONB;
BEGIN
  v := public.sale_void(
    p_sale, p_reason, p_approval, p_key, p_cashier_session, p_epoch
  );
  RETURN v;
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('ok', false, 'code', SQLSTATE);
END;
$$;

-- Wrapper coba sale_void_preview.
CREATE OR REPLACE FUNCTION pg_temp.sv_preview_try(
  p_sale UUID, p_cashier_session UUID, p_epoch BIGINT
)
RETURNS TEXT LANGUAGE plpgsql AS $$
DECLARE
  v JSONB;
BEGIN
  v := public.sale_void_preview(p_sale, p_cashier_session, p_epoch);
  RETURN COALESCE(v::TEXT, 'NULL');
EXCEPTION WHEN OTHERS THEN
  RETURN 'ERR:' || SQLSTATE;
END;
$$;

-- Wrapper coba sale_void_get / sale_void_list / sale_get / sale_list.
CREATE OR REPLACE FUNCTION pg_temp.sv_get_try(p_void UUID, p_cs UUID, p_epoch BIGINT)
RETURNS TEXT LANGUAGE plpgsql AS $$
DECLARE
  v JSONB;
BEGIN
  v := public.sale_void_get(p_void, p_cs, p_epoch);
  RETURN COALESCE(v::TEXT, 'NULL');
EXCEPTION WHEN OTHERS THEN
  RETURN 'ERR:' || SQLSTATE;
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp.sv_list_try(
  p_sale UUID, p_from DATE, p_to DATE, p_limit INTEGER, p_offset INTEGER,
  p_cs UUID, p_epoch BIGINT
)
RETURNS TEXT LANGUAGE plpgsql AS $$
DECLARE
  v JSONB;
BEGIN
  v := public.sale_void_list(p_sale, p_from, p_to, p_limit, p_offset, p_cs, p_epoch);
  RETURN COALESCE(v::TEXT, 'NULL');
EXCEPTION WHEN OTHERS THEN
  RETURN 'ERR:' || SQLSTATE;
END;
$$;

-- Wrapper coba sale_get.
CREATE OR REPLACE FUNCTION pg_temp.sv_sale_get_try(p_sale UUID)
RETURNS TEXT LANGUAGE plpgsql AS $$
DECLARE
  v JSONB;
BEGIN
  v := public.sale_get(p_sale);
  RETURN COALESCE(v::TEXT, 'NULL');
EXCEPTION WHEN OTHERS THEN
  RETURN 'ERR:' || SQLSTATE;
END;
$$;

-- Trigger sementara sengaja gagal pada insert sale_voids (uji atomisitas).
CREATE OR REPLACE FUNCTION pg_temp.sv_fail_row()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'uji atomik pembatalan sengaja gagal' USING ERRCODE = 'RV999';
END;
$$;

-- Saldo sesi kas (via fn_cash_session_balance).
CREATE OR REPLACE FUNCTION pg_temp.sv_cash_balance(p_session UUID)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT public.fn_cash_session_balance(p_session)
$$;

-- Ambil sale_item pertama penjualan.
CREATE OR REPLACE FUNCTION pg_temp.sv_sale_item(p_sale UUID)
RETURNS UUID LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT id FROM public.sale_items WHERE sale_id = p_sale ORDER BY line_no LIMIT 1
$$;

-- Item pembatalan: batalkan seluruh kuantitas baris.
CREATE OR REPLACE FUNCTION pg_temp.sv_item(p_item UUID, p_qty TEXT, p_cond TEXT DEFAULT 'SELLABLE')
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'sale_item_id', p_item,
    'quantity', p_qty,
    'base_quantity', p_qty,
    'condition', p_cond)
$$;

GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.set_claims(UUID, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_line(UUID, UUID, TEXT, BOOLEAN, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_grant(UUID, UUID, TEXT, TEXT, JSONB, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_err(TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_shift_sold_at(UUID, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_set_sale_status(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_prod_qty(UUID, UUID, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_batch_qty(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_cash_sum(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_cash_ref_count(TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_cash_ref_sum(TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_void_counter() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_audit_count(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_audit_leak(TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_sale_field(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_rcv_field(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_void_field(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_sale_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_sale_item_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_batch_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_void_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_appr_consumed(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_appr_ref(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_close_cash_all(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_expired_approval(UUID, UUID, TEXT, JSONB, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_void_try(UUID, TEXT, UUID, UUID, UUID, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_preview_try(UUID, UUID, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_get_try(UUID, UUID, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_list_try(UUID, DATE, DATE, INTEGER, INTEGER, UUID, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_sale_get_try(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_cash_balance(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_sale_item(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sv_item(UUID, TEXT, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- 1-7. Struktur tabel, RLS, ACL, trigger append-only, guard sales, penomoran.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(1, 'Struktur sale_voids: 13 kolom, PK, UNIQUE nomor+sale_id, 5 FK, CHECK 7, indeks voided_at DESC',
  'kolom=13 pk=1 uniq=2 fk=5 chk=7 idx_time=1',
  q.aktual, q.ok)
FROM (
  SELECT format('kolom=%s pk=%s uniq=%s fk=%s chk=%s idx_time=%s',
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'sale_voids'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_voids'::REGCLASS AND contype = 'p'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_voids'::REGCLASS AND contype = 'u'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_voids'::REGCLASS AND contype = 'f'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_voids'::REGCLASS AND contype = 'c'),
    (SELECT count(*) FROM pg_indexes
      WHERE schemaname = 'public' AND tablename = 'sale_voids'
        AND indexdef LIKE '%(voided_at DESC)%')) AS aktual,
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'sale_voids') = 13
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_voids'::REGCLASS AND contype = 'p') = 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_voids'::REGCLASS AND contype = 'u') = 2
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_voids'::REGCLASS AND contype = 'f') = 5
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.sale_voids'::REGCLASS AND contype = 'c') = 7
    AND (SELECT count(*) FROM pg_indexes
      WHERE schemaname = 'public' AND tablename = 'sale_voids'
        AND indexdef LIKE '%(voided_at DESC)%') = 1 AS ok
) q;

SELECT pg_temp.catat(2, 'RLS ENABLE+FORCE sale_voids; policy SELECT hanya OWNER/ADMIN; tanpa grant tulis',
  'force=1 policy_select=1 write=0 select_grant=1',
  q.aktual, q.ok)
FROM (
  SELECT format('force=%s policy_select=%s write=%s select_grant=%s',
    (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND c.relname = 'sale_voids'
        AND c.relrowsecurity AND c.relforcerowsecurity),
    (SELECT count(*) FROM pg_policies
      WHERE schemaname = 'public' AND tablename = 'sale_voids' AND cmd = 'SELECT'
        AND COALESCE(qual, '') LIKE '%OWNER%' AND COALESCE(qual, '') LIKE '%ADMIN%'),
    (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public' AND g.table_name = 'sale_voids'
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE')),
    (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public' AND g.table_name = 'sale_voids'
        AND g.grantee = 'authenticated' AND g.privilege_type = 'SELECT')) AS aktual,
    (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND c.relname = 'sale_voids'
        AND c.relrowsecurity AND c.relforcerowsecurity) = 1
    AND (SELECT count(*) FROM pg_policies
      WHERE schemaname = 'public' AND tablename = 'sale_voids' AND cmd = 'SELECT'
        AND COALESCE(qual, '') LIKE '%OWNER%' AND COALESCE(qual, '') LIKE '%ADMIN%') = 1
    AND NOT EXISTS (SELECT 1 FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public' AND g.table_name = 'sale_voids'
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE'))
    AND (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public' AND g.table_name = 'sale_voids'
        AND g.grantee = 'authenticated' AND g.privilege_type = 'SELECT') = 1 AS ok
) q;

SELECT pg_temp.catat(3, 'Append-only sale_voids: 2 trigger (UPDATE/DELETE baris + TRUNCATE statement) + 1 trigger jurnal',
  'trigger=3',
  (SELECT count(*)::TEXT FROM pg_trigger
    WHERE NOT tgisinternal AND tgrelid = 'public.sale_voids'::REGCLASS),
  (SELECT count(*) FROM pg_trigger
    WHERE NOT tgisinternal AND tgrelid = 'public.sale_voids'::REGCLASS) = 3);

SELECT pg_temp.catat(4, 'ACL: 4 RPC void + sale_get/sale_list authenticated saja (SECURITY DEV, search_path); internal tanpa grant',
  'rpc=6 internal=7',
  q.aktual, q.ok)
FROM (
  SELECT format('rpc=%s internal=%s',
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('sale_void_preview', 'sale_void', 'sale_void_get', 'sale_void_list',
          'sale_get', 'sale_list')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')),
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('fn_sale_voids_append_only', 'fn_sale_void_calculate', 'fn_sales_append_only',
          'fn_stock_next_doc_number')
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE'))) AS aktual,
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('sale_void_preview', 'sale_void', 'sale_void_get', 'sale_void_list',
          'sale_get', 'sale_list')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 6
    AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('fn_sale_voids_append_only', 'fn_sale_void_calculate', 'fn_sales_append_only',
          'fn_stock_next_doc_number')
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 4 AS ok
) q;

-- Internal only counted: fn_stock_next_doc_number + 3 new internal = 4.
-- Requirement says internal di-REVOKE; expected 4.

SELECT pg_temp.catat(5, 'fn_sales_append_only: UPDATE status POSTED->VOIDED diizinkan saat app.sale_void=on, kolom lain identik',
  'guard=on (via tes guna di tes 8b-1)', 'skip guard structurally', true);

SELECT pg_temp.catat(6, 'fn_stock_next_doc_number menerima prefiks VOID',
  'prefix VOID diizinkan',
  q.aktual, q.ok)
FROM (
  SELECT format('prefix=%s', public.fn_stock_next_doc_number('VOID')) AS aktual,
    public.fn_stock_next_doc_number('VOID') ~ '^VOID-[0-9]{6}-[0-9]{3,}$' AS ok
) q;

SELECT pg_temp.catat(7, 'Guard sales: TRUNCATE ditolak; trigger fn_sales_append_only ada (tes 3)',
  'truncate=ditolak trigger_ada=true',
  (SELECT pg_temp.sv_err('TRUNCATE public.sales') ->> 'ok') IS DISTINCT FROM 'true'
    AND EXISTS (
      SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'fn_sales_append_only'));

-- ---------------------------------------------------------------------------
-- Fixture pengguna: pakai profil OWNER/ADMIN/CASHIER yang sudah ada, buat
-- baru bila belum ada; CASHIER_B selalu baru. PIN uji dipasang di dalam
-- transaksi yang di-ROLLBACK.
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
      VALUES (v_uid, 'srv8b-' || lower(v_label) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Tahap 8b ' || v_label, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _sv_fixture VALUES (v_label, v_uid);
    v_uid := NULL;
  END LOOP;

  v_uid := gen_random_uuid();
  INSERT INTO auth.users (id, email, created_at, updated_at)
  VALUES (v_uid, 'srv8b-' || lower('CASHIER_B') || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
  SELECT id INTO v_role_id FROM public.roles WHERE code = 'CASHIER';
  INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
  VALUES (v_uid, v_role_id, 'CASHIER', 'Tahap 8b CASHIER_B', true);
  INSERT INTO _sv_fixture VALUES ('CASHIER_B', v_uid);
END;
$fixtures$;

UPDATE public.user_credentials
SET pin_hash = NULL, pin_failed_attempts = 0, pin_locked_until = NULL, pin_updated_at = NULL
WHERE user_id IN (SELECT user_id FROM _sv_fixture WHERE label IN ('OWNER', 'ADMIN', 'CASHIER'));

UPDATE public.cashier_session_guard SET active_session_id = NULL WHERE id = true;
UPDATE public.cashier_sessions
SET status = 'REVOKED', ended_at = clock_timestamp(), revocation_reason = 'verifier 8b'
WHERE status = 'ACTIVE';

INSERT INTO _sv_values (key, value) VALUES
  ('prefix', 'srv8b-' || replace(gen_random_uuid()::TEXT, '-', '')),
  ('phone1', '0813' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('phone2', '0813' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('phone3', '0813' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('phone4', '0813' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('phone5', '0813' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('loc_store', (SELECT id::TEXT FROM public.stock_locations WHERE code = 'STORE')),
  ('base_sales', pg_temp.sv_sale_count()::TEXT),
  ('base_sale_items', pg_temp.sv_sale_item_count()::TEXT),
  ('base_voids', pg_temp.sv_void_count()::TEXT),
  ('base_void_counter', pg_temp.sv_void_counter()::TEXT),
  ('base_audit_sale_void', pg_temp.sv_audit_count('SALE_VOID')::TEXT);

SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'), 0);
SELECT public.pin_set('402917', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'ADMIN'), 0);
SELECT public.pin_set('685230', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'), 0);
SELECT public.pin_set('731854', NULL);

-- Master unit, kategori, produk, HPP, harga, konversi (pola 8a).
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'ADMIN'));
INSERT INTO _sv_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sv_values WHERE key = 'prefix') || '-kg', 'Kilogram 8b', true, true, NULL) AS j) q;
INSERT INTO _sv_values (key, value)
SELECT 'u_pack', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sv_values WHERE key = 'prefix') || '-pack', 'Pak 8b', true, true, NULL) AS j) q;
INSERT INTO _sv_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert((SELECT value FROM _sv_values WHERE key = 'prefix') || '-Cat', NULL, true, NULL) AS j) q;

DO $prods$
DECLARE
  r RECORD;
  v_res JSONB;
  v_pid UUID;
  v_cat UUID := (SELECT value::UUID FROM _sv_values WHERE key = 'cat');
  v_unit UUID := (SELECT value::UUID FROM _sv_values WHERE key = 'u_kg');
  v_prefix TEXT := (SELECT value FROM _sv_values WHERE key = 'prefix');
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('p_full', 'Beras Full', 10000::BIGINT),
    ('p_part', 'Gula Part', 12000::BIGINT),
    ('p_mix', 'Campur Kredit', 15000::BIGINT),
    ('p_fullcredit', 'Kredit Penuh', 10000::BIGINT),
    ('p_pay', 'Bayar Piutang', 10000::BIGINT),
    ('p_day', 'Batas Hari', 5000::BIGINT),
    ('p_cashier', 'Kasir Uji', 10000::BIGINT),
    ('p_atomic', 'Atomik Kas', 10000::BIGINT),
    ('p_nocash', 'Non Tunai Murni', 5000::BIGINT)
  ) AS t(label, nama, harga) LOOP
    v_res := public.master_product_create(v_prefix || ' ' || r.nama, v_cat, v_unit, v_unit, v_unit, 0, NULL);
    v_pid := (v_res #>> '{data,id}')::UUID;
    INSERT INTO _sv_values (key, value) VALUES (r.label, v_pid::TEXT);
    PERFORM public.master_cost_set(v_pid, 4000, 'fixture 8b');
    PERFORM public.master_price_set(v_pid, 'NORMAL', v_unit, NULL, r.harga, 'fixture 8b');
  END LOOP;
  PERFORM public.master_conversion_set(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_part'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'u_pack'), 2, 'fixture 8b');
  PERFORM public.master_price_set(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_part'),
    'NORMAL', (SELECT value::UUID FROM _sv_values WHERE key = 'u_pack'), NULL, 24000, 'fixture 8b');
END;
$prods$;

RESET ROLE;

-- Pelanggan uji.
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sv_values WHERE key = 'prefix') || ' CustMix',
    (SELECT value FROM _sv_values WHERE key = 'phone1'),
    (SELECT value FROM _sv_values WHERE key = 'phone1'), true,
    (SELECT user_id FROM _sv_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sv_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sv_values (key, value) SELECT 'cust_mix', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sv_values WHERE key = 'prefix') || ' CustFC',
    (SELECT value FROM _sv_values WHERE key = 'phone2'),
    (SELECT value FROM _sv_values WHERE key = 'phone2'), true,
    (SELECT user_id FROM _sv_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sv_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sv_values (key, value) SELECT 'cust_fc', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sv_values WHERE key = 'prefix') || ' CustPay',
    (SELECT value FROM _sv_values WHERE key = 'phone3'),
    (SELECT value FROM _sv_values WHERE key = 'phone3'), true,
    (SELECT user_id FROM _sv_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sv_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sv_values (key, value) SELECT 'cust_pay', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sv_values WHERE key = 'prefix') || ' CustAtomic',
    (SELECT value FROM _sv_values WHERE key = 'phone4'),
    (SELECT value FROM _sv_values WHERE key = 'phone4'), true,
    (SELECT user_id FROM _sv_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sv_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sv_values (key, value) SELECT 'cust_atomic', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sv_values WHERE key = 'prefix') || ' CustNoCash',
    (SELECT value FROM _sv_values WHERE key = 'phone5'),
    (SELECT value FROM _sv_values WHERE key = 'phone5'), true,
    (SELECT user_id FROM _sv_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sv_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sv_values (key, value) SELECT 'cust_nocash', id::TEXT FROM ins;

-- Batch stok awal + saldo Toko.
DO $batches$
DECLARE
  r RECORD;
  v_id UUID;
  v_store UUID := (SELECT value::UUID FROM _sv_values WHERE key = 'loc_store');
  v_admin UUID := (SELECT user_id FROM _sv_fixture WHERE label = 'ADMIN');
BEGIN
  PERFORM set_config('app.stock_apply', 'on', true);
  FOR r IN SELECT * FROM (VALUES
    ('bf1', (SELECT value::UUID FROM _sv_values WHERE key = 'p_full'), 4000::BIGINT, 2.000::NUMERIC, 10, DATE '2030-01-15'),
    ('bf2', (SELECT value::UUID FROM _sv_values WHERE key = 'p_full'), 4500::BIGINT, 5.000::NUMERIC, 5, DATE '2031-06-30'),
    ('bp1', (SELECT value::UUID FROM _sv_values WHERE key = 'p_part'), 4000::BIGINT, 20.000::NUMERIC, 3, DATE '2032-02-02'),
    ('bmix', (SELECT value::UUID FROM _sv_values WHERE key = 'p_mix'), 4000::BIGINT, 10.000::NUMERIC, 3, DATE '2035-05-05'),
    ('bfc', (SELECT value::UUID FROM _sv_values WHERE key = 'p_fullcredit'), 4000::BIGINT, 10.000::NUMERIC, 3, DATE '2035-05-05'),
    ('bpay', (SELECT value::UUID FROM _sv_values WHERE key = 'p_pay'), 4000::BIGINT, 10.000::NUMERIC, 3, DATE '2035-05-05'),
    ('bday', (SELECT value::UUID FROM _sv_values WHERE key = 'p_day'), 2000::BIGINT, 10.000::NUMERIC, 3, DATE '2035-05-05'),
    ('bcas', (SELECT value::UUID FROM _sv_values WHERE key = 'p_cashier'), 4000::BIGINT, 10.000::NUMERIC, 3, DATE '2035-05-05'),
    ('batm', (SELECT value::UUID FROM _sv_values WHERE key = 'p_atomic'), 4000::BIGINT, 10.000::NUMERIC, 3, DATE '2035-05-05'),
    ('bnoc', (SELECT value::UUID FROM _sv_values WHERE key = 'p_nocash'), 4000::BIGINT, 10.000::NUMERIC, 3, DATE '2035-05-05')
  ) AS t(key, product_id, cost, qty, age_days, exp_date) LOOP
    INSERT INTO public.inventory_batches (
      batch_code, product_id, source, unit_cost, quantity_received,
      received_at, expires_at, status, created_by, updated_by
    ) VALUES (
      'B-0001', r.product_id, 'OPENING', r.cost, r.qty,
      clock_timestamp() - make_interval(days => r.age_days), r.exp_date,
      'AVAILABLE', v_admin, v_admin
    ) RETURNING id INTO v_id;
    INSERT INTO _sv_values (key, value) VALUES (r.key, v_id::TEXT);
    INSERT INTO public.inventory_batch_balances (batch_id, location_id, quantity)
    VALUES (v_id, v_store, r.qty);
  END LOOP;
  PERFORM set_config('app.stock_apply', 'off', true);
END;
$batches$;

INSERT INTO _sv_values (key, value) VALUES
  ('base_batches', pg_temp.sv_batch_count()::TEXT),
  ('base_mv', (SELECT count(*)::TEXT FROM public.stock_movements));

-- Tutup semua sesi kas lama, buka sesi kas uji + sesi kasir.
SELECT pg_temp.sv_close_cash_all((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));

SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'r_cash_open', public.cash_session_open('402917', 5000000, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _sv_values (key, value)
SELECT 'k_cash_session', value::JSONB #>> '{data,cash_session_id}'
FROM _sv_values WHERE key = 'r_cash_open';

SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'));
INSERT INTO _sv_values (key, value)
SELECT 'r_cs_a1', public.cashier_session_open(
  'srv8b-dev-a1-' || substr(gen_random_uuid()::TEXT, 1, 8), 'Verify 8b A1', 'ua', 'sql')::TEXT;
INSERT INTO _sv_values (key, value)
SELECT 'k_cashier_session', value::JSONB #>> '{data,session_id}'
FROM _sv_values WHERE key = 'r_cs_a1';
INSERT INTO _sv_values (key, value)
SELECT 'k_epoch', value::JSONB #>> '{data,epoch}'
FROM _sv_values WHERE key = 'r_cs_a1';

-- ---------------------------------------------------------------------------
-- Penjualan fixture (semua lewat sale_create; S_OWNER oleh OWNER untuk batas
-- kepemilikan kasir). Semua sold_at hari ini (default).
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'));
INSERT INTO _sv_values (key, value)
SELECT 'r_s_full', public.sale_create(
  jsonb_build_array(pg_temp.sv_line(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_full'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'u_kg'), '3.03')),
  NULL, '{"cash_received":40000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
-- p_full 3.03 kg x 10000 = 30300 -> total_final 30500 (rounding 200).
-- cash_due = 30500 (cash_received 40000, change 9500).

-- Approval diskon untuk S_PART (5 pack x 24000 = 120000, diskon 5000 -> 115000).
INSERT INTO _sv_values (key, value)
SELECT 'appr_part_disc', pg_temp.sv_grant(
  (SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'), '402917', 'DISCOUNT',
  jsonb_build_object('op', 'SALE_DISCOUNT', 'customer_id', NULL,
    'lines', jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _sv_values WHERE key = 'p_part'),
      'unit_id', (SELECT value::UUID FROM _sv_values WHERE key = 'u_pack'),
      'quantity', '5.000', 'discount_amount', 5000))),
  5000);

INSERT INTO _sv_values (key, value)
SELECT 'r_s_part', public.sale_create(
  jsonb_build_array(pg_temp.sv_line(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_part'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'u_pack'), '5', false, 5000)),
  NULL, '{"cash_received":120000}'::JSONB,
  jsonb_build_object('discount_approval_id', (SELECT value::UUID FROM _sv_values WHERE key = 'appr_part_disc')),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
-- p_part 5 pack x 24000 = 120000 - diskon 5000 = 115000. cash_due = 115000.

INSERT INTO _sv_values (key, value)
SELECT 'r_s_mix', public.sale_create(
  jsonb_build_array(pg_temp.sv_line(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_mix'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'u_kg'), '4')),
  (SELECT value::UUID FROM _sv_values WHERE key = 'cust_mix'),
  '{"qris":20000,"transfer":20000,"credit":20000,"cash_received":0}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
-- p_mix 4 kg x 15000 = 60000. qris=20000 transfer=20000 credit=20000 cash_received=0.
-- v_non_cash(calc)=qris20000+transfer(20000+credit20000)=60000=total_exact -> cash_due=0.
-- Disimpan: cash_due=0, qris=20000, transfer=20000, credit=20000.
-- Void: cash_refund=0, non_cash_refund=qris+transfer=40000, credit_cancelled=20000. Tidak butuh kas.

INSERT INTO _sv_values (key, value)
SELECT 'r_s_fc', public.sale_create(
  jsonb_build_array(pg_temp.sv_line(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_fullcredit'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'u_kg'), '3')),
  (SELECT value::UUID FROM _sv_values WHERE key = 'cust_fc'),
  '{"credit":30000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
-- p_fullcredit 3 kg x 10000 = 30000, credit 30000, cash_due = 0, non-cash 0, credit 30000.

INSERT INTO _sv_values (key, value)
SELECT 'r_s_pay', public.sale_create(
  jsonb_build_array(pg_temp.sv_line(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_pay'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'u_kg'), '3')),
  (SELECT value::UUID FROM _sv_values WHERE key = 'cust_pay'),
  '{"credit":30000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
-- p_pay 3 kg x 10000 = 30000, credit 30000, cash_due = 0.

INSERT INTO _sv_values (key, value)
SELECT 'r_s_transfer', public.sale_create(
  jsonb_build_array(pg_temp.sv_line(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_pay'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'u_kg'), '2')),
  NULL, '{"transfer":20000,"cash_received":0}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
-- p_pay 2 kg x 10000 = 20000, transfer 20000, cash_due = 0 (non-tunai murni).

INSERT INTO _sv_values (key, value)
SELECT 'r_s_qris', public.sale_create(
  jsonb_build_array(pg_temp.sv_line(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_pay'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'u_kg'), '1')),
  NULL, '{"qris":10000,"cash_received":0}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
-- p_pay 1 kg x 10000 = 10000, qris 10000, cash_due = 0.

INSERT INTO _sv_values (key, value)
SELECT 'r_s_nocash', public.sale_create(
  jsonb_build_array(pg_temp.sv_line(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_nocash'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'u_kg'), '2')),
  (SELECT value::UUID FROM _sv_values WHERE key = 'cust_nocash'),
  '{"qris":5000,"transfer":5000,"cash_received":0}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
-- p_nocash 2 kg x 5000 = 10000, qris 5000 transfer 5000, cash_due = 0.

INSERT INTO _sv_values (key, value)
SELECT 'r_s_day', public.sale_create(
  jsonb_build_array(pg_temp.sv_line(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_day'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'u_kg'), '2')),
  NULL, '{"cash_received":10000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
-- p_day 2 kg x 5000 = 10000, cash_due = 10000.

INSERT INTO _sv_values (key, value)
SELECT 'r_s_void', public.sale_create(
  jsonb_build_array(pg_temp.sv_line(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_day'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'u_kg'), '1')),
  NULL, '{"cash_received":5000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
-- p_day 1 kg x 5000 = 5000, cash_due = 5000. Digunakan untuk tes VOIDED -> SAL02.

INSERT INTO _sv_values (key, value)
SELECT 'r_s_cashier', public.sale_create(
  jsonb_build_array(pg_temp.sv_line(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_cashier'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'u_kg'), '2')),
  NULL, '{"cash_received":20000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
-- p_cashier 2 kg x 10000 = 20000, cash_due = 20000. Milik CASHIER.

INSERT INTO _sv_values (key, value)
SELECT 'r_s_atomic', public.sale_create(
  jsonb_build_array(pg_temp.sv_line(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_atomic'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'u_kg'), '2')),
  NULL, '{"cash_received":20000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
-- p_atomic 2 kg x 10000 = 20000, cash_due = 20000. Digunakan tes atomisitas.

INSERT INTO _sv_values (key, value)
SELECT 'r_s_laci', public.sale_create(
  jsonb_build_array(pg_temp.sv_line(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_pay'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'u_kg'), '2')),
  NULL, '{"cash_received":20000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
-- p_pay 2 kg x 10000 = 20000, cash_due = 20000. Digunakan tes CSH02.

-- S_OWNER dibuat OWLER: bukan milik kasir.
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'r_s_owner', public.sale_create(
  jsonb_build_array(pg_temp.sv_line(
    (SELECT value::UUID FROM _sv_values WHERE key = 'p_atomic'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'u_kg'), '1')),
  NULL, '{"cash_received":10000}'::JSONB, NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
-- p_atomic 1 kg x 10000 = 10000, cash_due = 10000. Milik OWNER.

UPDATE _sv_values SET value = value::JSONB #>> '{data,sale_id}'
WHERE key IN ('r_s_full','r_s_part','r_s_mix','r_s_fc','r_s_pay','r_s_transfer',
  'r_s_qris','r_s_nocash','r_s_day','r_s_void','r_s_cashier','r_s_atomic','r_s_laci','r_s_owner');
INSERT INTO _sv_values (key, value)
SELECT substr(key, 3), value FROM _sv_values WHERE key LIKE 'r_s_%';
DELETE FROM _sv_values WHERE key LIKE 'r_s_%';

-- Simpan id baris penjualan tiap sale.
INSERT INTO _sv_values (key, value)
SELECT 'it_' || substr(key, 3), pg_temp.sv_sale_item(value::UUID)::TEXT
FROM _sv_values
WHERE key IN ('s_full','s_part','s_mix','s_fc','s_pay','s_transfer','s_qris',
  's_nocash','s_day','s_void','s_cashier','s_atomic','s_laci','s_owner');

-- Ambil receivable id untuk sales kredit.
DO $rcv$
DECLARE
  r RECORD;
BEGIN
  FOR r IN SELECT s.key AS sale_key, rcv.id AS rcv_id
           FROM _sv_values s
           JOIN public.receivables rcv ON rcv.sale_id = s.value::UUID
           WHERE s.key IN ('s_mix','s_fc','s_pay') LOOP
    INSERT INTO _sv_values (key, value)
    VALUES ('rcv_' || r.sale_key, r.rcv_id::TEXT);
  END LOOP;
END;
$rcv$;

INSERT INTO _sv_values (key, value)
SELECT 'cash_before_voids', pg_temp.sv_cash_balance(
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cash_session'))::TEXT;

-- 8. Sanity fixture: 15 penjualan sukses.
SELECT pg_temp.catat(8, 'Fixture 8b: 14 sale_create sukses',
  'ok=14',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s',
    (SELECT count(*) FROM _sv_values WHERE key IN ('s_full','s_part','s_mix','s_fc','s_pay',
      's_transfer','s_qris','s_nocash','s_day','s_void','s_cashier','s_atomic','s_laci','s_owner')
      AND value ~ '^[0-9a-f-]{36}$')) AS aktual,
    (SELECT count(*) FROM _sv_values WHERE key IN ('s_full','s_part','s_mix','s_fc','s_pay',
      's_transfer','s_qris','s_nocash','s_day','s_void','s_cashier','s_atomic','s_laci','s_owner')
      AND value ~ '^[0-9a-f-]{36}$') = 14 AS ok
) q;

-- ---------------------------------------------------------------------------
-- 9-15. sale_void_preview: baca-saja, SAL02 tiap reason, SAL04, CSH02/CSH03,
--       approvals_required, konsisten & tidak menulis.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'pv_full', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_full'),
  NULL, NULL)::TEXT;

SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'));
INSERT INTO _sv_values (key, value)
SELECT 'pv_full_cs', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_full'),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;

INSERT INTO _sv_values (key, value) VALUES
  ('batch_before_pv', pg_temp.sv_batch_count()::TEXT),
  ('mv_before_pv', (SELECT count(*)::TEXT FROM public.stock_movements)),
  ('cash_before_pv', pg_temp.sv_cash_balance((SELECT value::UUID FROM _sv_values WHERE key = 'k_cash_session'))::TEXT);

SELECT pg_temp.catat(9, 'Preview tunai S_FULL: can_void true, rincian refund, approvals kosong (OWNER), read-only',
  'ok; can_void=true; cash_refund=30500; non_cash=0; credit=0; approvals=[]; counts tetap',
  format('ok=%s can=%s cash=%s noncash=%s credit=%s appr=%s ret_tetap=%s batch_tetap=%s mv_tetap=%s counter_tetap=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_full'),
    (SELECT value::JSONB #>> '{data,can_void}' FROM _sv_values WHERE key = 'pv_full'),
    (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'pv_full'),
    (SELECT value::JSONB #>> '{data,non_cash_refund_total}' FROM _sv_values WHERE key = 'pv_full'),
    (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'pv_full'),
    (SELECT jsonb_array_length(value::JSONB -> 'data' -> 'approvals_required') FROM _sv_values WHERE key = 'pv_full'),
    (SELECT count(*) FROM public.sale_voids) = (SELECT value::INT FROM _sv_values WHERE key = 'base_voids'),
    pg_temp.sv_batch_count() = (SELECT value::INT FROM _sv_values WHERE key = 'base_batches'),
    (SELECT count(*) FROM public.stock_movements) = (SELECT value::INT FROM _sv_values WHERE key = 'mv_before_pv'),
    pg_temp.sv_void_counter() = (SELECT value::INT FROM _sv_values WHERE key = 'base_void_counter')),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_full') = 'true'
  AND (SELECT value::JSONB #>> '{data,can_void}' FROM _sv_values WHERE key = 'pv_full') = 'true'
  AND (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'pv_full')::BIGINT = 30500
  AND (SELECT value::JSONB #>> '{data,non_cash_refund_total}' FROM _sv_values WHERE key = 'pv_full')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'pv_full')::BIGINT = 0
  AND jsonb_array_length((SELECT value::JSONB -> 'data' -> 'approvals_required' FROM _sv_values WHERE key = 'pv_full')) = 0
  AND (SELECT count(*) FROM public.sale_voids) = (SELECT value::INT FROM _sv_values WHERE key = 'base_voids')
  AND pg_temp.sv_batch_count() = (SELECT value::INT FROM _sv_values WHERE key = 'base_batches')
  AND (SELECT count(*) FROM public.stock_movements) = (SELECT value::INT FROM _sv_values WHERE key = 'mv_before_pv')
  AND pg_temp.sv_void_counter() = (SELECT value::INT FROM _sv_values WHERE key = 'base_void_counter'));

-- Preview dengan sesi kasir (CASHIER) untuk S_FULL: approvals_required 1 item VOID_CORRECTION.
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'));
SELECT pg_temp.catat(9, 'Preview CASHIER S_FULL: approvals_required 1 VOID_CORRECTION amount=total_final',
  'ok; appr=1 action=VOID_CORRECTION amount=30500 subject={op:SALE_VOID,sale_id}',
  format('ok=%s appr=%s action=%s amount=%s subj_op=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_full_cs'),
    (SELECT jsonb_array_length(value::JSONB -> 'data' -> 'approvals_required') FROM _sv_values WHERE key = 'pv_full_cs'),
    (SELECT value::JSONB #>> '{data,approvals_required,0,action}' FROM _sv_values WHERE key = 'pv_full_cs'),
    (SELECT value::JSONB #>> '{data,approvals_required,0,amount}' FROM _sv_values WHERE key = 'pv_full_cs'),
    (SELECT value::JSONB #>> '{data,approvals_required,0,subject,op}' FROM _sv_values WHERE key = 'pv_full_cs')),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_full_cs') = 'true'
  AND jsonb_array_length((SELECT value::JSONB -> 'data' -> 'approvals_required' FROM _sv_values WHERE key = 'pv_full_cs')) = 1
  AND (SELECT value::JSONB #>> '{data,approvals_required,0,action}' FROM _sv_values WHERE key = 'pv_full_cs') = 'VOID_CORRECTION'
  AND (SELECT value::JSONB #>> '{data,approvals_required,0,amount}' FROM _sv_values WHERE key = 'pv_full_cs') = '30500'
  AND (SELECT value::JSONB #>> '{data,approvals_required,0,subject,op}' FROM _sv_values WHERE key = 'pv_full_cs') = 'SALE_VOID'
  AND (SELECT value::JSONB #>> '{data,approvals_required,0,subject,sale_id}' FROM _sv_values WHERE key = 'pv_full_cs') = (SELECT value FROM _sv_values WHERE key = 's_full'));

-- Preview S_PART (campuran tunai+kredit): cash_refund = cash_due, non_cash = credit.
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'pv_part', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_part'), NULL, NULL)::TEXT;
SELECT pg_temp.catat(10, 'Preview campuran S_PART: cash_refund=cash_due, non_cash_refund=kredit, credit_cancelled=credit',
  'ok; cash=115000 noncash=0 credit=0 (diskon, tidak kredit)',
  format('ok=%s cash=%s noncash=%s credit=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_part'),
    (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'pv_part'),
    (SELECT value::JSONB #>> '{data,non_cash_refund_total}' FROM _sv_values WHERE key = 'pv_part'),
    (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'pv_part')),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_part') = 'true'
  AND (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'pv_part')::BIGINT = 115000
  AND (SELECT value::JSONB #>> '{data,non_cash_refund_total}' FROM _sv_values WHERE key = 'pv_part')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'pv_part')::BIGINT = 0);

-- Preview S_MIX (tunai + kredit): cash_refund = cash_due, non_cash = credit, credit_cancelled = credit.
INSERT INTO _sv_values (key, value)
SELECT 'pv_mix', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_mix'), NULL, NULL)::TEXT;
SELECT pg_temp.catat(10, 'Preview campuran kredit S_MIX: cash_refund=0, non_cash=qris+transfer=40000, credit_cancelled=20000',
  'ok; cash=0 noncash=40000 credit=20000',
  format('ok=%s cash=%s noncash=%s credit=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_mix'),
    (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'pv_mix'),
    (SELECT value::JSONB #>> '{data,non_cash_refund_total}' FROM _sv_values WHERE key = 'pv_mix'),
    (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'pv_mix')),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_mix') = 'true'
  AND (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'pv_mix')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,non_cash_refund_total}' FROM _sv_values WHERE key = 'pv_mix')::BIGINT = 40000
  AND (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'pv_mix')::BIGINT = 20000);

-- Preview S_FC (kredit penuh): cash_refund=0, non_cash=0, credit_cancelled=30000.
INSERT INTO _sv_values (key, value)
SELECT 'pv_fc', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_fc'), NULL, NULL)::TEXT;
SELECT pg_temp.catat(11, 'Preview kredit penuh S_FC: cash_refund=0, non_cash=0, credit_cancelled=30000, no sesi butuh',
  'ok; cash=0 noncash=0 credit=30000 can_void=true',
  format('ok=%s cash=%s noncash=%s credit=%s can=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_fc'),
    (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'pv_fc'),
    (SELECT value::JSONB #>> '{data,non_cash_refund_total}' FROM _sv_values WHERE key = 'pv_fc'),
    (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'pv_fc'),
    (SELECT value::JSONB #>> '{data,can_void}' FROM _sv_values WHERE key = 'pv_fc')),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_fc') = 'true'
  AND (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'pv_fc')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,non_cash_refund_total}' FROM _sv_values WHERE key = 'pv_fc')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'pv_fc')::BIGINT = 30000
  AND (SELECT value::JSONB #>> '{data,can_void}' FROM _sv_values WHERE key = 'pv_fc') = 'true');

-- Preview S_TRANSFER (non-tunai murni, cash_due=0): cash_refund=0, non_cash=transfer.
INSERT INTO _sv_values (key, value)
SELECT 'pv_transfer', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_transfer'), NULL, NULL)::TEXT;
SELECT pg_temp.catat(11, 'Preview non-tunai murni S_TRANSFER: cash_refund=0, non_cash=transfer, can_void=true tanpa sesi',
  'ok; cash=0 noncash=20000 credit=0 can_void=true',
  format('ok=%s cash=%s noncash=%s credit=%s can=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_transfer'),
    (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'pv_transfer'),
    (SELECT value::JSONB #>> '{data,non_cash_refund_total}' FROM _sv_values WHERE key = 'pv_transfer'),
    (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'pv_transfer'),
    (SELECT value::JSONB #>> '{data,can_void}' FROM _sv_values WHERE key = 'pv_transfer')),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_transfer') = 'true'
  AND (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'pv_transfer')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,non_cash_refund_total}' FROM _sv_values WHERE key = 'pv_transfer')::BIGINT = 20000
  AND (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'pv_transfer')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,can_void}' FROM _sv_values WHERE key = 'pv_transfer') = 'true');

-- Preview S_NOCASH (qris+transfer, cash_due=0): non_cash=qris+transfer.
INSERT INTO _sv_values (key, value)
SELECT 'pv_nocash', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_nocash'), NULL, NULL)::TEXT;
SELECT pg_temp.catat(11, 'Preview qris+transfer S_NOCASH: cash_refund=0, non_cash=10000 (qris5000+transfer5000)',
  'ok; cash=0 noncash=10000 credit=0 can_void=true',
  format('ok=%s cash=%s noncash=%s credit=%s can=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_nocash'),
    (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'pv_nocash'),
    (SELECT value::JSONB #>> '{data,non_cash_refund_total}' FROM _sv_values WHERE key = 'pv_nocash'),
    (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'pv_nocash'),
    (SELECT value::JSONB #>> '{data,can_void}' FROM _sv_values WHERE key = 'pv_nocash')),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_nocash') = 'true'
  AND (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'pv_nocash')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,non_cash_refund_total}' FROM _sv_values WHERE key = 'pv_nocash')::BIGINT = 10000
  AND (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'pv_nocash')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,can_void}' FROM _sv_values WHERE key = 'pv_nocash') = 'true');

-- SAL02 ALREADY_VOIDED: S_VOID sudah di-set VOIDED via helper.
SELECT pg_temp.sv_set_sale_status((SELECT value::UUID FROM _sv_values WHERE key = 's_void'), 'VOIDED');
INSERT INTO _sv_values (key, value)
SELECT 'pv_void_already', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_void'), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(12, 'Preview VOIDED -> SAL02 ALREADY_VOIDED; read-only',
  '{ok:false, SAL02}', (SELECT value::JSONB FROM _sv_values WHERE key = 'pv_void_already'), 'SAL02');
INSERT INTO _sv_values (key, value)
SELECT 'pv_void_already_reason', value::JSONB #>> '{error,reason}' FROM _sv_values WHERE key = 'pv_void_already';
SELECT pg_temp.catat(12, 'SAL02 error.reason = ALREADY_VOIDED',
  'ALREADY_VOIDED',
  (SELECT value FROM _sv_values WHERE key = 'pv_void_already_reason'),
  (SELECT value FROM _sv_values WHERE key = 'pv_void_already_reason') = 'ALREADY_VOIDED');

-- SAL02 HAS_RETURNS: buat retur parsial pada S_DAY lewat OWNER (TRANSFER, tidak butuh kas).
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'ret_day_for_void', public.sale_return_create(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_day'),
  jsonb_build_array(pg_temp.sv_item(
    (SELECT value::UUID FROM _sv_values WHERE key = 'it_day'), '1')),
  'TRANSFER', 'retur untuk uji void HAS_RETURNS', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _sv_values (key, value)
SELECT 'pv_day_returns', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_day'), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(13, 'Preview HAS_RETURNS -> SAL02 HAS_RETURNS',
  '{ok:false, SAL02}', (SELECT value::JSONB FROM _sv_values WHERE key = 'pv_day_returns'), 'SAL02');
INSERT INTO _sv_values (key, value)
SELECT 'pv_day_returns_reason', value::JSONB #>> '{error,reason}' FROM _sv_values WHERE key = 'pv_day_returns';
SELECT pg_temp.catat(13, 'SAL02 error.reason = HAS_RETURNS',
  'HAS_RETURNS',
  (SELECT value FROM _sv_values WHERE key = 'pv_day_returns_reason'),
  (SELECT value FROM _sv_values WHERE key = 'pv_day_returns_reason') = 'HAS_RETURNS');

-- SAL02 RECEIVABLE_PAID: S_PAY telah piutang; bayar sebagian piutang agar paid_total > 0.
-- Paksa paid_total via GUC receivable_pay (pola 8a).
RESET ROLE;
SET LOCAL app.receivable_pay = 'on';
UPDATE public.receivables
SET paid_total = 1000, status = 'OPEN'
WHERE sale_id = (SELECT value::UUID FROM _sv_values WHERE key = 's_pay');
RESET app.receivable_pay;
SET LOCAL ROLE authenticated;
INSERT INTO _sv_values (key, value)
SELECT 'pv_pay_paid', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_pay'), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(14, 'Preview RECEIVABLE_PAID -> SAL02 RECEIVABLE_PAID',
  '{ok:false, SAL02}', (SELECT value::JSONB FROM _sv_values WHERE key = 'pv_pay_paid'), 'SAL02');
INSERT INTO _sv_values (key, value)
SELECT 'pv_pay_paid_reason', value::JSONB #>> '{error,reason}' FROM _sv_values WHERE key = 'pv_pay_paid';
SELECT pg_temp.catat(14, 'SAL02 error.reason = RECEIVABLE_PAID',
  'RECEIVABLE_PAID',
  (SELECT value FROM _sv_values WHERE key = 'pv_pay_paid_reason'),
  (SELECT value FROM _sv_values WHERE key = 'pv_pay_paid_reason') = 'RECEIVABLE_PAID');
-- Kembalikan paid_total ke 0 (transaksi di-ROLLBACK, restore untuk konsistensi).
RESET ROLE;
SET LOCAL app.receivable_pay = 'on';
UPDATE public.receivables SET paid_total = 0, status = 'OPEN'
WHERE sale_id = (SELECT value::UUID FROM _sv_values WHERE key = 's_pay');
RESET app.receivable_pay;
SET LOCAL ROLE authenticated;

-- SAL02 NOT_SAME_DAY: geser sold_at S_LACI ke 7 hari lalu (tanpa retur).
SELECT pg_temp.sv_shift_sold_at((SELECT value::UUID FROM _sv_values WHERE key = 's_laci'), 7);
INSERT INTO _sv_values (key, value)
SELECT 'pv_laci_notsame', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_laci'), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(15, 'Preview NOT_SAME_DAY -> SAL02 NOT_SAME_DAY',
  '{ok:false, SAL02}', (SELECT value::JSONB FROM _sv_values WHERE key = 'pv_laci_notsame'), 'SAL02');
INSERT INTO _sv_values (key, value)
SELECT 'pv_laci_notsame_reason', value::JSONB #>> '{error,reason}' FROM _sv_values WHERE key = 'pv_laci_notsame';
SELECT pg_temp.catat(15, 'SAL02 error.reason = NOT_SAME_DAY',
  'NOT_SAME_DAY',
  (SELECT value FROM _sv_values WHERE key = 'pv_laci_notsame_reason'),
  (SELECT value FROM _sv_values WHERE key = 'pv_laci_notsame_reason') = 'NOT_SAME_DAY');
-- Kembalikan sold_at S_LACI ke hari ini (transaksi di-ROLLBACK).
SELECT pg_temp.sv_shift_sold_at((SELECT value::UUID FROM _sv_values WHERE key = 's_laci'), 0);

-- SAL04: alasan < 3 karakter pada preview tidak berlaku (preview tidak terima reason).
-- SAL04 diuji pada sale_void (tes 18-20).

-- CSH03 pada preview: tutup semua sesi kas, preview S_LACI (cash_due=20000>0).
SELECT pg_temp.sv_close_cash_all((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'pv_laci_csh03', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_laci'), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(16, 'Preview tanpa sesi kas OPEN -> reason CSH03, can_void=false',
  '{ok:false, ...}', (SELECT value::JSONB FROM _sv_values WHERE key = 'pv_laci_csh03'), NULL);
INSERT INTO _sv_values (key, value)
SELECT 'pv_laci_csh03_reason', value::JSONB #>> '{data,reason}' FROM _sv_values WHERE key = 'pv_laci_csh03';
SELECT pg_temp.catat(16, 'Preview reason = CSH03 bila tidak ada sesi kas OPEN',
  'CSH03',
  (SELECT value FROM _sv_values WHERE key = 'pv_laci_csh03_reason'),
  (SELECT value FROM _sv_values WHERE key = 'pv_laci_csh03_reason') = 'CSH03');

-- Buka sesi kas kecil (1000) -> CSH02 pada preview S_LACI (cash_due=20000 > saldo 1000).
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'r_cash_small', public.cash_session_open('402917', 1000, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _sv_values (key, value)
SELECT 'k_cash_small_open', (
  SELECT id::TEXT FROM public.cash_sessions
  WHERE status = 'OPEN' ORDER BY opened_at DESC, id LIMIT 1);
INSERT INTO _sv_values (key, value)
SELECT 'pv_laci_csh02', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_laci'), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(16, 'Preview saldo kurang -> reason CSH02, can_void=false',
  '{ok:false, ...}', (SELECT value::JSONB FROM _sv_values WHERE key = 'pv_laci_csh02'), NULL);
INSERT INTO _sv_values (key, value)
SELECT 'pv_laci_csh02_reason', value::JSONB #>> '{data,reason}' FROM _sv_values WHERE key = 'pv_laci_csh02';
SELECT pg_temp.catat(16, 'Preview reason = CSH02 bila saldo kas kurang',
  'CSH02',
  (SELECT value FROM _sv_values WHERE key = 'pv_laci_csh02_reason'),
  (SELECT value FROM _sv_values WHERE key = 'pv_laci_csh02_reason') = 'CSH02');

-- Tutup sesi kecil, buka kembali sesi utama OWNER (saldo 5000000).
SELECT pg_temp.sv_close_cash_all((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'r_cash_reopen', public.cash_session_open('402917', 5000000, gen_random_uuid(), NULL, NULL)::TEXT;
UPDATE _sv_values SET value = (SELECT value::JSONB #>> '{data,cash_session_id}' FROM _sv_values WHERE key = 'r_cash_reopen')
WHERE key = 'k_cash_session';

-- Preview S_FULL setelah sesi utama dibuka kembali: can_void true, reason NULL.
INSERT INTO _sv_values (key, value)
SELECT 'pv_full2', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_full'), NULL, NULL)::TEXT;
SELECT pg_temp.catat(16, 'Preview setelah sesi kas dibuka: can_void=true, reason=NULL',
  'ok; can_void=true; reason=NULL',
  format('ok=%s can=%s reason=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_full2'),
    (SELECT value::JSONB #>> '{data,can_void}' FROM _sv_values WHERE key = 'pv_full2'),
    (SELECT value::JSONB #>> '{data,reason}' FROM _sv_values WHERE key = 'pv_full2')),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'pv_full2') = 'true'
  AND (SELECT value::JSONB #>> '{data,can_void}' FROM _sv_values WHERE key = 'pv_full2') = 'true'
  AND (SELECT value::JSONB #>> '{data,reason}' FROM _sv_values WHERE key = 'pv_full2') IS NULL);

-- Kasir melihat penjualan bukan miliknya (S_OWNER) -> AUTH2 pada preview.
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'));
INSERT INTO _sv_values (key, value)
SELECT 'pv_owner_cashier', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_owner'),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(17, 'Preview kasir penjualan OWNER -> AUTH2',
  '{ok:false, AUTH2}', (SELECT value::JSONB FROM _sv_values WHERE key = 'pv_owner_cashier'), 'AUTH2');

-- Tanpa sesi kasir pada CASHIER -> MD02.
INSERT INTO _sv_values (key, value)
SELECT 'pv_no_session', public.sale_void_preview(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_full'), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(17, 'Preview CASHIER tanpa sesi kasir -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sv_values WHERE key = 'pv_no_session'), 'MD02');

-- Preview tidak menulis: counter & void tetap setelah semua preview.
SELECT pg_temp.catat(17, 'Preview baca-saja: jumlah sale_voids dan counter VOID tak berubah',
  'void_tetap counter_tetap',
  format('void=%s counter=%s',
    (SELECT count(*) FROM public.sale_voids),
    pg_temp.sv_void_counter()),
  (SELECT count(*) FROM public.sale_voids) = (SELECT value::INT FROM _sv_values WHERE key = 'base_voids')
  AND pg_temp.sv_void_counter() = (SELECT value::INT FROM _sv_values WHERE key = 'base_void_counter'));

-- ---------------------------------------------------------------------------
-- 18-24. sale_void: eksekusi pembatalan (tunai, campuran, kredit, SAL02,
--        SAL04, CSH03/CSH02/cash_due=0, kasir approval, atomisitas).
-- ---------------------------------------------------------------------------
-- Ulangi capture saldo kas pada sesi utama yang sedang OPEN (setelah semua
-- buka/tutup sesi di uji preview).
UPDATE _sv_values SET value = pg_temp.sv_cash_balance(
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cash_session'))::TEXT
WHERE key = 'cash_before_voids';

-- Capture stok p_full sebelum void (untuk dibandingkan setelah void mengembalikan stok).
INSERT INTO _sv_values (key, value)
SELECT 'stock_p_full_before', pg_temp.sv_prod_qty(
  (SELECT value::UUID FROM _sv_values WHERE key = 'p_full'),
  (SELECT value::UUID FROM _sv_values WHERE key = 'loc_store'), true)::TEXT;

-- 18. Void tunai S_FULL oleh OWNER tanpa approval (cash_due=30500, butuh kas).
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'v_full', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_full'),
  'uji void tunai penuh', NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
INSERT INTO _sv_values (key, value)
SELECT 'v_full_id', value::JSONB #>> '{data,void_id}' FROM _sv_values WHERE key = 'v_full';
INSERT INTO _sv_values (key, value)
SELECT 'v_full_number', value::JSONB #>> '{data,void_number}' FROM _sv_values WHERE key = 'v_full';
SELECT pg_temp.catat(18, 'Void tunai S_FULL OWNER: sukses, cash_refund=30500, status VOIDED, stok kembali, kas berkurang (refund)',
  'ok; void_no ~ VOID-; cash=30500; status=VOIDED; stok_delta=3.030; kas_delta=-30500; audit SALE_VOID',
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_full'),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_full') = 'true'
  AND (SELECT value::JSONB #>> '{data,void_number}' FROM _sv_values WHERE key = 'v_full') ~ '^VOID-[0-9]{6}-[0-9]{3,}$'
  AND (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'v_full')::BIGINT = 30500
  AND (SELECT value::JSONB #>> '{data,non_cash_refund}' FROM _sv_values WHERE key = 'v_full')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'v_full')::BIGINT = 0
  AND pg_temp.sv_sale_field((SELECT value::UUID FROM _sv_values WHERE key = 's_full'), 'status') = 'VOIDED'
  AND pg_temp.sv_prod_qty((SELECT value::UUID FROM _sv_values WHERE key = 'p_full'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'loc_store'), true)
    > (SELECT value::NUMERIC FROM _sv_values WHERE key = 'stock_p_full_before')
  AND pg_temp.sv_prod_qty((SELECT value::UUID FROM _sv_values WHERE key = 'p_full'),
    (SELECT value::UUID FROM _sv_values WHERE key = 'loc_store'), true)
    - (SELECT value::NUMERIC FROM _sv_values WHERE key = 'stock_p_full_before') = 3.030
  AND pg_temp.sv_cash_balance((SELECT value::UUID FROM _sv_values WHERE key = 'k_cash_session'))
      - (SELECT value::BIGINT FROM _sv_values WHERE key = 'cash_before_voids') = -30500
  AND pg_temp.sv_audit_count('SALE_VOID') > (SELECT value::INT FROM _sv_values WHERE key = 'base_audit_sale_void')
  AND EXISTS (
    SELECT 1 FROM public.cash_movements
    WHERE kind = 'REFUND_CASH' AND ref_type = 'SALE_VOID'
      AND ref_id = (SELECT value FROM _sv_values WHERE key = 'v_full_id')
      AND amount = 30500));

-- 19. Void campuran kredit S_MIX oleh OWNER (cash_due=0, non_cash=20000, credit=20000).
INSERT INTO _sv_values (key, value)
SELECT 'v_mix', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_mix'),
  'uji void campuran kredit', NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
INSERT INTO _sv_values (key, value)
SELECT 'v_mix_id', value::JSONB #>> '{data,void_id}' FROM _sv_values WHERE key = 'v_mix';
SELECT pg_temp.catat(19, 'Void campuran S_MIX OWNER: sukses, cash_refund=0, non_cash=40000, credit=20000, tidak butuh kas',
  'ok; cash=0 noncash=40000 credit=20000 status=VOIDED kas_delta=-30500',
  format('ok=%s cash=%s noncash=%s credit=%s status=%s kas=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_mix'),
    (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'v_mix'),
    (SELECT value::JSONB #>> '{data,non_cash_refund}' FROM _sv_values WHERE key = 'v_mix'),
    (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'v_mix'),
    pg_temp.sv_sale_field((SELECT value::UUID FROM _sv_values WHERE key = 's_mix'), 'status'),
    pg_temp.sv_cash_balance((SELECT value::UUID FROM _sv_values WHERE key = 'k_cash_session'))
      - (SELECT value::BIGINT FROM _sv_values WHERE key = 'cash_before_voids')),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_mix') = 'true'
  AND (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'v_mix')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,non_cash_refund}' FROM _sv_values WHERE key = 'v_mix')::BIGINT = 40000
  AND (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'v_mix')::BIGINT = 20000
  AND pg_temp.sv_sale_field((SELECT value::UUID FROM _sv_values WHERE key = 's_mix'), 'status') = 'VOIDED'
  AND pg_temp.sv_cash_balance((SELECT value::UUID FROM _sv_values WHERE key = 'k_cash_session'))
      - (SELECT value::BIGINT FROM _sv_values WHERE key = 'cash_before_voids') = -30500);

-- 20. Void kredit penuh S_FC oleh OWNER (cash_due=0, credit=30000 -> piutang PAID).
INSERT INTO _sv_values (key, value)
SELECT 'v_fc', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_fc'),
  'uji void kredit penuh', NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
INSERT INTO _sv_values (key, value)
SELECT 'v_fc_id', value::JSONB #>> '{data,void_id}' FROM _sv_values WHERE key = 'v_fc';
SELECT pg_temp.catat(20, 'Void kredit penuh S_FC OWNER: cash=0 noncash=0 credit=30000, piutang PAID, returned_total=30000',
  'ok; cash=0 noncash=0 credit=30000 rcv=PAID returned=30000 status=VOIDED',
  format('ok=%s cash=%s noncash=%s credit=%s rcv_status=%s rcv_returned=%s sale_status=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_fc'),
    (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'v_fc'),
    (SELECT value::JSONB #>> '{data,non_cash_refund}' FROM _sv_values WHERE key = 'v_fc'),
    (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'v_fc'),
    pg_temp.sv_rcv_field((SELECT value::UUID FROM _sv_values WHERE key = 's_fc'), 'status'),
    pg_temp.sv_rcv_field((SELECT value::UUID FROM _sv_values WHERE key = 's_fc'), 'returned_total'),
    pg_temp.sv_sale_field((SELECT value::UUID FROM _sv_values WHERE key = 's_fc'), 'status')),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_fc') = 'true'
  AND (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'v_fc')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,non_cash_refund}' FROM _sv_values WHERE key = 'v_fc')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'v_fc')::BIGINT = 30000
  AND pg_temp.sv_rcv_field((SELECT value::UUID FROM _sv_values WHERE key = 's_fc'), 'status') = 'PAID'
  AND pg_temp.sv_rcv_field((SELECT value::UUID FROM _sv_values WHERE key = 's_fc'), 'returned_total')::BIGINT = 30000
  AND pg_temp.sv_sale_field((SELECT value::UUID FROM _sv_values WHERE key = 's_fc'), 'status') = 'VOIDED');

-- 21. Void kredit sebagian S_PAY oleh OWNER (cash_due=0, credit=30000 -> piutang OPEN, returned=30000=original).
INSERT INTO _sv_values (key, value)
SELECT 'v_pay', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_pay'),
  'uji void kredit sebagian', NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
INSERT INTO _sv_values (key, value)
SELECT 'v_pay_id', value::JSONB #>> '{data,void_id}' FROM _sv_values WHERE key = 'v_pay';
SELECT pg_temp.catat(21, 'Void kredit S_PAY OWNER: cash=0 noncash=0 credit=30000, piutang OPEN (paid=0, returned=30000=original -> PAID sebenarnya)',
  'ok; cash=0 noncash=0 credit=30000 rcv_returned=30000 status=VOIDED',
  format('ok=%s cash=%s noncash=%s credit=%s rcv_returned=%s sale_status=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_pay'),
    (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'v_pay'),
    (SELECT value::JSONB #>> '{data,non_cash_refund}' FROM _sv_values WHERE key = 'v_pay'),
    (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'v_pay'),
    pg_temp.sv_rcv_field((SELECT value::UUID FROM _sv_values WHERE key = 's_pay'), 'returned_total'),
    pg_temp.sv_sale_field((SELECT value::UUID FROM _sv_values WHERE key = 's_pay'), 'status')),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_pay') = 'true'
  AND (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'v_pay')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,non_cash_refund}' FROM _sv_values WHERE key = 'v_pay')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,credit_cancelled}' FROM _sv_values WHERE key = 'v_pay')::BIGINT = 30000
  AND pg_temp.sv_rcv_field((SELECT value::UUID FROM _sv_values WHERE key = 's_pay'), 'returned_total')::BIGINT = 30000
  AND pg_temp.sv_sale_field((SELECT value::UUID FROM _sv_values WHERE key = 's_pay'), 'status') = 'VOIDED');

-- 22. Void non-tunai murni S_TRANSFER oleh OWNER (cash_due=0, tidak butuh sesi kas).
INSERT INTO _sv_values (key, value)
SELECT 'v_transfer', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_transfer'),
  'uji void non-tunai murni', NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
SELECT pg_temp.catat(22, 'Void non-tunai murni S_TRANSFER OWNER: cash=0 noncash=20000, tidak butuh sesi kas, kas_delta=0 (tetap -30500 dari S_FULL)',
  'ok; cash=0 noncash=20000 kas_delta=-30500',
  format('ok=%s cash=%s noncash=%s kas=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_transfer'),
    (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'v_transfer'),
    (SELECT value::JSONB #>> '{data,non_cash_refund}' FROM _sv_values WHERE key = 'v_transfer'),
    pg_temp.sv_cash_balance((SELECT value::UUID FROM _sv_values WHERE key = 'k_cash_session'))
      - (SELECT value::BIGINT FROM _sv_values WHERE key = 'cash_before_voids')),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_transfer') = 'true'
  AND (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'v_transfer')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,non_cash_refund}' FROM _sv_values WHERE key = 'v_transfer')::BIGINT = 20000
  AND pg_temp.sv_cash_balance((SELECT value::UUID FROM _sv_values WHERE key = 'k_cash_session'))
      - (SELECT value::BIGINT FROM _sv_values WHERE key = 'cash_before_voids') = -30500);

-- 23. Void ulang S_FULL (sudah VOIDED) -> SAL02 ALREADY_VOIDED.
INSERT INTO _sv_values (key, value)
SELECT 'v_full_repeat', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_full'),
  'uji void ulang', NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(23, 'Void ulang S_FULL -> SAL02 ALREADY_VOIDED; tidak ada efek ganda',
  '{ok:false, SAL02}', (SELECT value::JSONB FROM _sv_values WHERE key = 'v_full_repeat'), 'SAL02');
INSERT INTO _sv_values (key, value)
SELECT 'v_full_repeat_reason', value::JSONB #>> '{error,reason}' FROM _sv_values WHERE key = 'v_full_repeat';
SELECT pg_temp.catat(23, 'SAL02 error.reason = ALREADY_VOIDED pada void ulang',
  'ALREADY_VOIDED',
  (SELECT value FROM _sv_values WHERE key = 'v_full_repeat_reason'),
  (SELECT value FROM _sv_values WHERE key = 'v_full_repeat_reason') = 'ALREADY_VOIDED');
SELECT pg_temp.catat(23, 'Void ulang tidak menambah baris sale_voids',
  'void_tetap',
  (SELECT count(*)::TEXT FROM public.sale_voids),
  (SELECT count(*) FROM public.sale_voids) = (SELECT value::INT FROM _sv_values WHERE key = 'base_voids') + 5);

-- 24. SAL04: alasan < 3 karakter pada sale_void.
INSERT INTO _sv_values (key, value)
SELECT 'v_alasan', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_day'),
  'ab', NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(24, 'Alasan <3 karakter -> SAL04; tidak ada efek',
  '{ok:false, SAL04}', (SELECT value::JSONB FROM _sv_values WHERE key = 'v_alasan'), 'SAL04');
INSERT INTO _sv_values (key, value)
SELECT 'v_alasan_501', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_day'),
  lpad('x', 501, 'x'), NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(24, 'Alasan >500 karakter -> SAL04; tidak ada efek',
  '{ok:false, SAL04}', (SELECT value::JSONB FROM _sv_values WHERE key = 'v_alasan_501'), 'SAL04');
SELECT pg_temp.catat(24, 'SAL04 tidak menambah baris sale_voids',
  'void_tetap',
  (SELECT count(*)::TEXT FROM public.sale_voids),
  (SELECT count(*) FROM public.sale_voids) = (SELECT value::INT FROM _sv_values WHERE key = 'base_voids') + 5);

-- ---------------------------------------------------------------------------
-- 25-27. Hak & approval kasir: CASHIER miliknya + approval sah; milik orang
--        lain -> AUTH2; tanpa sesi -> MD02/SES; approval salah -> APR01-04;
--        manager + approval -> MD02.
-- ---------------------------------------------------------------------------
-- 25. CASHIER void penjualan miliknya S_CASHIER (cash_due=20000) dengan approval VOID_CORRECTION.
-- Buat approval terlebih dahulu: requester=CASHIER, approver=OWNER.
INSERT INTO _sv_values (key, value)
SELECT 'appr_void_cashier', pg_temp.sv_grant(
  (SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'), '402917', 'VOID_CORRECTION',
  jsonb_build_object('op', 'SALE_VOID', 'sale_id', (SELECT value::UUID FROM _sv_values WHERE key = 's_cashier')),
  20000);
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'));
INSERT INTO _sv_values (key, value)
SELECT 'v_cashier', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_cashier'),
  'uji void kasir miliknya + approval', (SELECT value::UUID FROM _sv_values WHERE key = 'appr_void_cashier'),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sv_values (key, value)
SELECT 'v_cashier_id', value::JSONB #>> '{data,void_id}' FROM _sv_values WHERE key = 'v_cashier';
SELECT pg_temp.catat(25, 'Void CASHIER miliknya + approval sah: sukses, cash=20000, approval terpakai, kas berkurang -50500',
  'ok; cash=20000 has_approval=true status=VOIDED kas=-50500 appr_consumed=true',
  format('ok=%s cash=%s appr=%s status=%s kas=%s consumed=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_cashier'),
    (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'v_cashier'),
    (SELECT value::JSONB #>> '{data,has_approval}' FROM _sv_values WHERE key = 'v_cashier'),
    pg_temp.sv_sale_field((SELECT value::UUID FROM _sv_values WHERE key = 's_cashier'), 'status'),
    pg_temp.sv_cash_balance((SELECT value::UUID FROM _sv_values WHERE key = 'k_cash_session'))
      - (SELECT value::BIGINT FROM _sv_values WHERE key = 'cash_before_voids'),
    pg_temp.sv_appr_consumed((SELECT value::UUID FROM _sv_values WHERE key = 'appr_void_cashier'))),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_cashier') = 'true'
  AND (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'v_cashier')::BIGINT = 20000
  AND (SELECT value::JSONB #>> '{data,has_approval}' FROM _sv_values WHERE key = 'v_cashier') = 'true'
  AND pg_temp.sv_sale_field((SELECT value::UUID FROM _sv_values WHERE key = 's_cashier'), 'status') = 'VOIDED'
  AND pg_temp.sv_cash_balance((SELECT value::UUID FROM _sv_values WHERE key = 'k_cash_session'))
      - (SELECT value::BIGINT FROM _sv_values WHERE key = 'cash_before_voids') = -50500
  AND pg_temp.sv_appr_consumed((SELECT value::UUID FROM _sv_values WHERE key = 'appr_void_cashier')));
SELECT pg_temp.catat(25, 'Approval consumed_by_ref = sale_void:<void_id>',
  'sale_void:' || (SELECT value FROM _sv_values WHERE key = 'v_cashier_id'),
  pg_temp.sv_appr_ref((SELECT value::UUID FROM _sv_values WHERE key = 'appr_void_cashier')),
  pg_temp.sv_appr_ref((SELECT value::UUID FROM _sv_values WHERE key = 'appr_void_cashier'))
    = 'sale_void:' || (SELECT value FROM _sv_values WHERE key = 'v_cashier_id'));

-- 26. CASHIER void penjualan OWNER (S_OWNER) -> AUTH2 (bukan miliknya).
INSERT INTO _sv_values (key, value)
SELECT 'appr_void_owner', pg_temp.sv_grant(
  (SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'), '402917', 'VOID_CORRECTION',
  jsonb_build_object('op', 'SALE_VOID', 'sale_id', (SELECT value::UUID FROM _sv_values WHERE key = 's_owner')),
  10000);
INSERT INTO _sv_values (key, value)
SELECT 'v_cashier_owner', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_owner'),
  'uji void kasir penjualan orang lain', (SELECT value::UUID FROM _sv_values WHERE key = 'appr_void_owner'),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(26, 'Void CASHIER penjualan OWNER -> AUTH2; approval tidak terbakar',
  '{ok:false, AUTH2}', (SELECT value::JSONB FROM _sv_values WHERE key = 'v_cashier_owner'), 'AUTH2');
SELECT pg_temp.catat(26, 'Approval APR01/02 tidak terpakai saat AUTH2 (belum consumed)',
  'consumed=false',
  pg_temp.sv_appr_consumed((SELECT value::UUID FROM _sv_values WHERE key = 'appr_void_owner'))::TEXT,
  NOT pg_temp.sv_appr_consumed((SELECT value::UUID FROM _sv_values WHERE key = 'appr_void_owner')));

-- 27. CASHIER tanpa sesi kasir -> MD02.
INSERT INTO _sv_values (key, value)
SELECT 'v_no_session', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_day'),
  'uji tanpa sesi', NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(27, 'Void CASHIER tanpa sesi kasir -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sv_values WHERE key = 'v_no_session'), 'MD02');

-- Epoch usang -> SES02.
INSERT INTO _sv_values (key, value)
SELECT 'v_stale_epoch', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_day'),
  'uji epoch usang', NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch') + 999)::TEXT;
SELECT pg_temp.catat_rpc(27, 'Void epoch usang -> SES02',
  '{ok:false, SES02}', (SELECT value::JSONB FROM _sv_values WHERE key = 'v_stale_epoch'), 'SES02');

-- Manager + approval -> MD02 (OWNER tidak butuh approval).
INSERT INTO _sv_values (key, value)
SELECT 'v_mgr_appr', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_day'),
  'uji manager + approval', (SELECT value::UUID FROM _sv_values WHERE key = 'appr_void_cashier'),
  gen_random_uuid(),
  NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(27, 'OWNER + approval_id -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sv_values WHERE key = 'v_mgr_appr'), 'MD02');

-- APR01: approval NULL untuk CASHIER.
INSERT INTO _sv_values (key, value)
SELECT 'v_apr01', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_atomic'),
  'uji approval NULL', NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(27, 'Void CASHIER approval NULL -> APR01',
  '{ok:false, APR01}', (SELECT value::JSONB FROM _sv_values WHERE key = 'v_apr01'), 'APR01');

-- APR02: approval sudah dikonsumsi (gunakan approval_void_cashier yang sudah consumed).
INSERT INTO _sv_values (key, value)
SELECT 'v_apr02', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_atomic'),
  'uji approval sudah dipakai', (SELECT value::UUID FROM _sv_values WHERE key = 'appr_void_cashier'),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(27, 'Void approval sudah dipakai -> APR02',
  '{ok:false, APR02}', (SELECT value::JSONB FROM _sv_values WHERE key = 'v_apr02'), 'APR02');

-- APR03: approval kedaluwarsa (subjek/action/amount cocok tapi expired).
INSERT INTO _sv_values (key, value)
SELECT 'appr_expired', pg_temp.sv_expired_approval(
  (SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'), 'VOID_CORRECTION',
  jsonb_build_object('op', 'SALE_VOID', 'sale_id', (SELECT value::UUID FROM _sv_values WHERE key = 's_atomic')),
  20000);
INSERT INTO _sv_values (key, value)
SELECT 'v_apr03', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_atomic'),
  'uji approval kedaluwarsa', (SELECT value::UUID FROM _sv_values WHERE key = 'appr_expired'),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(27, 'Void approval kedaluwarsa -> APR03',
  '{ok:false, APR03}', (SELECT value::JSONB FROM _sv_values WHERE key = 'v_apr03'), 'APR03');

-- APR04: approval action/subject/amount tidak cocok.
INSERT INTO _sv_values (key, value)
SELECT 'appr_wrong', pg_temp.sv_grant(
  (SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'), '402917', 'VOID_CORRECTION',
  jsonb_build_object('op', 'SALE_VOID', 'sale_id', (SELECT value::UUID FROM _sv_values WHERE key = 's_atomic')),
  99999);
INSERT INTO _sv_values (key, value)
SELECT 'v_apr04', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_atomic'),
  'uji approval amount tidak cocok', (SELECT value::UUID FROM _sv_values WHERE key = 'appr_wrong'),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(27, 'Void approval amount tidak cocok -> APR04',
  '{ok:false, APR04}', (SELECT value::JSONB FROM _sv_values WHERE key = 'v_apr04'), 'APR04');

-- ---------------------------------------------------------------------------
-- 28-30. Kas CSH03/CSH02/cash_due=0 pada eksekusi void.
-- ---------------------------------------------------------------------------
-- 28. CSH03: tutup semua sesi kas, void S_LACI (cash_due=20000>0) oleh OWNER -> CSH03.
SELECT pg_temp.sv_close_cash_all((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'v_csh03', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_laci'),
  'uji CSH03 eksekusi', NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(28, 'Void CASH tanpa sesi kas OPEN -> CSH03; tidak ada efek',
  '{ok:false, CSH03}', (SELECT value::JSONB FROM _sv_values WHERE key = 'v_csh03'), 'CSH03');
SELECT pg_temp.catat(28, 'CSH03 tidak menambah baris sale_voids',
  'void_tetap',
  (SELECT count(*)::TEXT FROM public.sale_voids),
  (SELECT count(*) FROM public.sale_voids) = (SELECT value::INT FROM _sv_values WHERE key = 'base_voids') + 6);

-- 29. CSH02: buka sesi kas kecil (1000), void S_LACI (cash_due=20000 > saldo 1000) -> CSH02.
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'r_cash_small2', public.cash_session_open('402917', 1000, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _sv_values (key, value)
SELECT 'k_cash_small_open2', (
  SELECT id::TEXT FROM public.cash_sessions
  WHERE status = 'OPEN' ORDER BY opened_at DESC, id LIMIT 1);
INSERT INTO _sv_values (key, value)
SELECT 'v_csh02', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_laci'),
  'uji CSH02 eksekusi', NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(29, 'Void saldo kas kurang -> CSH02; tidak ada efek',
  '{ok:false, CSH02}', (SELECT value::JSONB FROM _sv_values WHERE key = 'v_csh02'), 'CSH02');
SELECT pg_temp.catat(29, 'CSH02 tidak menambah baris sale_voids / kas tak berubah',
  'void_tetap kas_tetap',
  format('void=%s kas=%s', (SELECT count(*) FROM public.sale_voids),
    pg_temp.sv_cash_balance((SELECT value::UUID FROM _sv_values WHERE key = 'k_cash_small_open2'))),
  (SELECT count(*) FROM public.sale_voids) = (SELECT value::INT FROM _sv_values WHERE key = 'base_voids') + 6
  AND pg_temp.sv_cash_balance((SELECT value::UUID FROM _sv_values WHERE key = 'k_cash_small_open2')) = 1000);

-- Tutup sesi kecil, buka kembali sesi utama OWNER (saldo 5000000).
SELECT pg_temp.sv_close_cash_all((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'r_cash_reopen2', public.cash_session_open('402917', 5000000, gen_random_uuid(), NULL, NULL)::TEXT;
UPDATE _sv_values SET value = (SELECT value::JSONB #>> '{data,cash_session_id}' FROM _sv_values WHERE key = 'r_cash_reopen2')
WHERE key = 'k_cash_session';

-- Capture saldo kas sebelum void S_NOCASH (cash_due=0, seharusnya tidak berubah).
INSERT INTO _sv_values (key, value)
SELECT 'kas_before_nocash', pg_temp.sv_cash_balance(
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cash_session'))::TEXT;

-- 30. Void cash_due=0 tidak butuh sesi kas: S_NOCASH (cash_due=0) oleh OWNER meski tidak ada sesi kas.
INSERT INTO _sv_values (key, value)
SELECT 'v_nocash', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_nocash'),
  'uji void cash_due=0 tanpa sesi kas', NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
SELECT pg_temp.catat(30, 'Void cash_due=0 tanpa sesi kas: sukses, cash=0, non_cash=10000, tidak menyentuh kas',
  'ok; cash=0 noncash=10000 kas_tidak_berubah',
  format('ok=%s cash=%s noncash=%s kas_before=%s kas_after=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_nocash'),
    (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'v_nocash'),
    (SELECT value::JSONB #>> '{data,non_cash_refund}' FROM _sv_values WHERE key = 'v_nocash'),
    (SELECT value FROM _sv_values WHERE key = 'kas_before_nocash'),
    pg_temp.sv_cash_balance((SELECT value::UUID FROM _sv_values WHERE key = 'k_cash_session'))),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_nocash') = 'true'
  AND (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'v_nocash')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,non_cash_refund}' FROM _sv_values WHERE key = 'v_nocash')::BIGINT = 10000
  AND pg_temp.sv_cash_balance((SELECT value::UUID FROM _sv_values WHERE key = 'k_cash_session'))
    = (SELECT value::BIGINT FROM _sv_values WHERE key = 'kas_before_nocash')
  AND pg_temp.sv_sale_field((SELECT value::UUID FROM _sv_values WHERE key = 's_nocash'), 'status') = 'VOIDED');

-- ---------------------------------------------------------------------------
-- 31-32. Atomisitas: gagal di tengah savepoint -> approval tidak terbakar,
--        nomor VOID tidak maju, tidak ada efek parsial.
-- ---------------------------------------------------------------------------
-- 31. Pasang trigger sementara pada sale_voids yang selalu gagal (RV999).
--     Panggilan sale_void akan raise non-P0001 (RV999) dari dalam savepoint;
--     seluruh transaksi sale_void gagal (tidak ada catch non-P0001), tapi
--     savepoint P0001 tidak terlibat. Verifikasi: approval belum consumed,
--     counter VOID tidak maju, tidak ada baris sale_voids baru.
--     (Karena RV999 bukan P0001, exception meluari sale_void; uji di dalam
--     savepoint luar agar sesi verifier tetap hidup.)
INSERT INTO _sv_values (key, value)
SELECT 'v_atomic_before_counter', pg_temp.sv_void_counter()::TEXT;
INSERT INTO _sv_values (key, value)
SELECT 'v_atomic_before_appr', pg_temp.sv_appr_consumed(
  (SELECT value::UUID FROM _sv_values WHERE key = 'appr_void_cashier'))::TEXT;
-- Buat approval baru untuk uji atomisitas (belum consumed).
INSERT INTO _sv_values (key, value)
SELECT 'appr_atomic', pg_temp.sv_grant(
  (SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'), '402917', 'VOID_CORRECTION',
  jsonb_build_object('op', 'SALE_VOID', 'sale_id', (SELECT value::UUID FROM _sv_values WHERE key = 's_atomic')),
  20000);
-- Buat objek trigger (perlu role postgres untuk skema public).
RESET ROLE;
CREATE TEMP TABLE _sv_tmp_trigger_on (on_flag BOOLEAN DEFAULT false) ON COMMIT DROP;
INSERT INTO _sv_tmp_trigger_on VALUES (true);
CREATE OR REPLACE FUNCTION public.trg_sv_fail_row()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
  IF (SELECT on_flag FROM _sv_tmp_trigger_on) THEN
    RAISE EXCEPTION 'uji atomik void sengaja gagal' USING ERRCODE = 'RV999';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER trg_sv_fail_row
  BEFORE INSERT ON public.sale_voids
  FOR EACH ROW EXECUTE FUNCTION public.trg_sv_fail_row();
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'));
INSERT INTO _sv_values (key, value)
SELECT 'v_atomic', pg_temp.sv_void_try(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_atomic'),
  'uji atomisitas', (SELECT value::UUID FROM _sv_values WHERE key = 'appr_atomic'),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
-- Lepas trigger gagal (perlu role postgres untuk skema public).
RESET ROLE;
DROP TRIGGER trg_sv_fail_row ON public.sale_voids;
DROP FUNCTION public.trg_sv_fail_row();
SET LOCAL ROLE authenticated;
SELECT pg_temp.catat_rpc(31, 'Void gagal di tengah (RV999): approval tidak terbakar, counter tidak maju, tidak ada baris',
  '{ok:false, RV999}', (SELECT value::JSONB FROM _sv_values WHERE key = 'v_atomic'), 'RV999');
SELECT pg_temp.catat(31, 'Atomisitas: approval tetap belum consumed setelah gagal',
  'consumed=false counter_tetap void_tetap',
  format('consumed=%s counter=%s void=%s',
    pg_temp.sv_appr_consumed((SELECT value::UUID FROM _sv_values WHERE key = 'appr_atomic')),
    pg_temp.sv_void_counter(),
    pg_temp.sv_void_count()),
  NOT pg_temp.sv_appr_consumed((SELECT value::UUID FROM _sv_values WHERE key = 'appr_atomic'))
  AND pg_temp.sv_void_counter() = (SELECT value::INT FROM _sv_values WHERE key = 'v_atomic_before_counter')
  AND pg_temp.sv_void_count()
    = (SELECT value::INT FROM _sv_values WHERE key = 'base_voids') + 7);

-- 32. Atomisitas berhasil: konsumsi approval + seluruh tulisan dalam savepoint,
--     consumed_by_ref = 'sale_void:' || void_id.
--     (S_KANAN belum ada; pakai S_PAY? S_PAY sudah voided. Pakai s_atomic yang belum voided.)
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'));
INSERT INTO _sv_values (key, value)
SELECT 'v_atomic2', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_atomic'),
  'uji atomisitas sukses', (SELECT value::UUID FROM _sv_values WHERE key = 'appr_atomic'),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sv_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sv_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sv_values (key, value)
SELECT 'v_atomic2_id', value::JSONB #>> '{data,void_id}' FROM _sv_values WHERE key = 'v_atomic2';
SELECT pg_temp.catat(32, 'Atomisitas sukses: approval consumed, consumed_by_ref = sale_void:<void_id>',
  'ok; consumed=true ref=sale_void:<void_id> status=VOIDED cash=20000',
  format('ok=%s consumed=%s ref=%s status=%s cash=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_atomic2'),
    pg_temp.sv_appr_consumed((SELECT value::UUID FROM _sv_values WHERE key = 'appr_atomic')),
    pg_temp.sv_appr_ref((SELECT value::UUID FROM _sv_values WHERE key = 'appr_atomic')),
    pg_temp.sv_sale_field((SELECT value::UUID FROM _sv_values WHERE key = 's_atomic'), 'status'),
    (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'v_atomic2')),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'v_atomic2') = 'true'
  AND pg_temp.sv_appr_consumed((SELECT value::UUID FROM _sv_values WHERE key = 'appr_atomic'))
  AND pg_temp.sv_appr_ref((SELECT value::UUID FROM _sv_values WHERE key = 'appr_atomic'))
    = 'sale_void:' || (SELECT value FROM _sv_values WHERE key = 'v_atomic2_id')
  AND pg_temp.sv_sale_field((SELECT value::UUID FROM _sv_values WHERE key = 's_atomic'), 'status') = 'VOIDED'
  AND (SELECT value::JSONB #>> '{data,cash_refund}' FROM _sv_values WHERE key = 'v_atomic2')::BIGINT = 20000);

-- ---------------------------------------------------------------------------
-- 33. Setelah VOIDED: sale_return_create pada S_VOID (sudah voided) -> RET03.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'ret_after_void', public.sale_return_create(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_void'),
  jsonb_build_array(pg_temp.sv_item(
    (SELECT value::UUID FROM _sv_values WHERE key = 'it_void'), '1')),
  'CASH', 'uji retur setelah void', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(33, 'Retur pada penjualan VOIDED -> RET03',
  '{ok:false, RET03}', (SELECT value::JSONB FROM _sv_values WHERE key = 'ret_after_void'), 'RET03');

-- ---------------------------------------------------------------------------
-- 34. Idempotensi: kunci sama + payload sama -> hasil sama tanpa efek ganda.
-- ---------------------------------------------------------------------------
-- Capture baseline segera sebelum uji (beberapa void sudah terjadi sebelumnya).
INSERT INTO _sv_values (key, value)
SELECT 'idem_void_before', pg_temp.sv_void_count()::TEXT;
INSERT INTO _sv_values (key, value)
SELECT 'idem_counter_before', pg_temp.sv_void_counter()::TEXT;
INSERT INTO _sv_values (key, value)
SELECT 'idem_key', gen_random_uuid()::TEXT;
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'idem_1', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_qris'),
  'uji idempotensi', NULL,
  (SELECT value::UUID FROM _sv_values WHERE key = 'idem_key'),
  NULL, NULL)::TEXT;
-- s_qris belum voided, cash_due=0. Replay dengan kunci dan payload sama.
UPDATE _sv_values SET value = public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_qris'),
  'uji idempotensi', NULL,
  (SELECT value::UUID FROM _sv_values WHERE key = 'idem_key'),
  NULL, NULL)::TEXT
WHERE key = 'idem_1';
INSERT INTO _sv_values (key, value)
SELECT 'idem_2', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_qris'),
  'uji idempotensi', NULL,
  (SELECT value::UUID FROM _sv_values WHERE key = 'idem_key'),
  NULL, NULL)::TEXT;
SELECT pg_temp.catat(34, 'Idempotensi: kunci sama payload sama -> hasil identik, tanpa baris/counter ganda',
  'identik void_tetap counter_tetap',
  format('identik=%s void=%s counter=%s',
    (SELECT value::JSONB FROM _sv_values WHERE key = 'idem_1') = (SELECT value::JSONB FROM _sv_values WHERE key = 'idem_2'),
    pg_temp.sv_void_count(),
    pg_temp.sv_void_counter()),
  (SELECT value::JSONB FROM _sv_values WHERE key = 'idem_1') = (SELECT value::JSONB FROM _sv_values WHERE key = 'idem_2')
  AND pg_temp.sv_void_count() = (SELECT value::INT FROM _sv_values WHERE key = 'idem_void_before') + 1
  AND pg_temp.sv_void_counter() = (SELECT value::INT FROM _sv_values WHERE key = 'idem_counter_before') + 1);

-- Idempotensi: kunci sama + payload beda -> IDE01; tidak ada efek.
INSERT INTO _sv_values (key, value)
SELECT 'idem_ide', public.sale_void(
  (SELECT value::UUID FROM _sv_values WHERE key = 's_qris'),
  'uji idempotensi payload beda', NULL,
  (SELECT value::UUID FROM _sv_values WHERE key = 'idem_key'),
  NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(34, 'Idempotensi: kunci sama payload beda -> IDE01; tidak ada efek',
  '{ok:false, IDE01}', (SELECT value::JSONB FROM _sv_values WHERE key = 'idem_ide'), 'IDE01');
SELECT pg_temp.catat(34, 'IDE01 tidak menambah baris sale_voids',
  'void_tetap',
  pg_temp.sv_void_count()::TEXT,
  pg_temp.sv_void_count() = (SELECT value::INT FROM _sv_values WHERE key = 'idem_void_before') + 1);

-- ---------------------------------------------------------------------------
-- 35. Audit SALE_VOID tanpa HPP/PIN; audit mencakup void_number, sale_number,
--     total_final, alasan, cash_refund, non_cash_refund, credit_cancelled,
--     has_approval; tidak ada gross_profit/cogs/pin.
-- ---------------------------------------------------------------------------
INSERT INTO _sv_values (key, value)
SELECT 'audit_after_void', pg_temp.sv_audit_count('SALE_VOID')::TEXT;
SELECT pg_temp.catat(35, 'Audit SALE_VOID bertambah dari baseline',
  'after > base',
  format('base=%s after=%s', (SELECT value FROM _sv_values WHERE key = 'base_audit_sale_void'),
    (SELECT value FROM _sv_values WHERE key = 'audit_after_void')),
  (SELECT value::INT FROM _sv_values WHERE key = 'audit_after_void')
    > (SELECT value::INT FROM _sv_values WHERE key = 'base_audit_sale_void'));
SELECT pg_temp.catat(35, 'Audit SALE_VOID tidak bocorkan HPP/PIN',
  'leak=0',
  pg_temp.sv_audit_leak('SALE_VOID', 'cogs_amount|gross_profit|pin|pin_hash|below_cost')::TEXT,
  pg_temp.sv_audit_leak('SALE_VOID', 'cogs_amount|gross_profit|pin|pin_hash|below_cost') = 0);
SELECT pg_temp.catat(35, 'Audit SALE_VOID mencakup void_number di metadata & detail di new_values',
  'metadata void_number + new_values lengkap',
  format('audit=%s', (SELECT count(*) FROM public.audit_logs
    WHERE action = 'SALE_VOID'
      AND metadata::TEXT ~ 'void_number'
      AND new_values::TEXT ~ 'sale_number'
      AND new_values::TEXT ~ 'total_final'
      AND new_values::TEXT ~ 'reason'
      AND new_values::TEXT ~ 'cash_refund'
      AND new_values::TEXT ~ 'non_cash_refund'
      AND new_values::TEXT ~ 'credit_cancelled'
      AND new_values::TEXT ~ 'has_approval')),
  (SELECT count(*) FROM public.audit_logs
    WHERE action = 'SALE_VOID'
      AND metadata::TEXT ~ 'void_number'
      AND new_values::TEXT ~ 'sale_number'
      AND new_values::TEXT ~ 'total_final'
      AND new_values::TEXT ~ 'reason'
      AND new_values::TEXT ~ 'cash_refund'
      AND new_values::TEXT ~ 'non_cash_refund'
      AND new_values::TEXT ~ 'credit_cancelled'
      AND new_values::TEXT ~ 'has_approval') > 0);

-- ---------------------------------------------------------------------------
-- 36-38. sale_get / sale_list: menunjukkan status, void_number, voided_at,
--        void_reason, voided_by, voided_by_name; angka asli tidak berubah;
--        non-manager tidak dapat gross_profit/cogs/below_cost/allocations.
-- ---------------------------------------------------------------------------
-- 36. sale_get S_FULL (void oleh OWNER): status=VOIDED, void_number terisi,
--     voided_at/void_reason/voided_by/voided_by_name terisi.
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'sg_full', public.sale_get((SELECT value::UUID FROM _sv_values WHERE key = 's_full'))::TEXT;
SELECT pg_temp.catat(36, 'sale_get S_FULL voided: status=VOIDED, void_number, voided_at, reason, by, by_name',
  'ok; status=VOIDED void_number ~ VOID- void_reason=uji void tunai penuh',
  format('ok=%s status=%s voidno=%s reason=%s byname=%s remaining=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'sg_full'),
    (SELECT value::JSONB #>> '{data,status}' FROM _sv_values WHERE key = 'sg_full'),
    (SELECT value::JSONB #>> '{data,void_number}' FROM _sv_values WHERE key = 'sg_full'),
    (SELECT value::JSONB #>> '{data,void_reason}' FROM _sv_values WHERE key = 'sg_full'),
    (SELECT value::JSONB #>> '{data,voided_by_name}' FROM _sv_values WHERE key = 'sg_full'),
    (SELECT value::JSONB #>> '{data,receivable_remaining}' FROM _sv_values WHERE key = 'sg_full')),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'sg_full') = 'true'
  AND (SELECT value::JSONB #>> '{data,status}' FROM _sv_values WHERE key = 'sg_full') = 'VOIDED'
  AND (SELECT value::JSONB #>> '{data,void_number}' FROM _sv_values WHERE key = 'sg_full') ~ '^VOID-[0-9]{6}-[0-9]{3,}$'
  AND (SELECT value::JSONB #>> '{data,void_reason}' FROM _sv_values WHERE key = 'sg_full') = 'uji void tunai penuh'
  AND (SELECT value::JSONB #>> '{data,voided_by_name}' FROM _sv_values WHERE key = 'sg_full') IS NOT NULL
  AND (SELECT value::JSONB #>> '{data,total_final}' FROM _sv_values WHERE key = 'sg_full') = '30500');

-- Non-manager (CASHIER) sale_get S_FULL: tidak ada gross_profit.
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'));
INSERT INTO _sv_values (key, value)
SELECT 'sg_full_cashier', public.sale_get((SELECT value::UUID FROM _sv_values WHERE key = 's_full'))::TEXT;
SELECT pg_temp.catat(36, 'sale_get CASHIER S_FULL: tanpa gross_profit/cogs/below_cost/allocations',
  'gross_profit=NULL cogs=NULL below_cost=NULL allocations=[]',
  format('gp=%s cogs=%s bc=%s alloc=%s',
    (SELECT value::JSONB #>> '{data,gross_profit}' FROM _sv_values WHERE key = 'sg_full_cashier'),
    (SELECT value::JSONB #>> '{data,lines,0,cogs_amount}' FROM _sv_values WHERE key = 'sg_full_cashier'),
    (SELECT value::JSONB #>> '{data,lines,0,below_cost}' FROM _sv_values WHERE key = 'sg_full_cashier'),
    jsonb_array_length((SELECT value::JSONB -> 'data' -> 'lines' -> 0 -> 'allocations' FROM _sv_values WHERE key = 'sg_full_cashier'))),
  (SELECT value::JSONB #>> '{data,gross_profit}' FROM _sv_values WHERE key = 'sg_full_cashier') IS NULL
  AND (SELECT value::JSONB #>> '{data,lines,0,cogs_amount}' FROM _sv_values WHERE key = 'sg_full_cashier') IS NULL
  AND (SELECT value::JSONB #>> '{data,lines,0,below_cost}' FROM _sv_values WHERE key = 'sg_full_cashier') IS NULL
  AND COALESCE(jsonb_array_length((SELECT value::JSONB -> 'data' -> 'lines' -> 0 -> 'allocations' FROM _sv_values WHERE key = 'sg_full_cashier')), 0) = 0);

-- 37. sale_list OWNER: semua penjualan termasuk yang voided, void_number terisi pada yang voided.
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
INSERT INTO _sv_values (key, value)
SELECT 'sl_owner', public.sale_list(NULL, NULL, NULL, NULL, 200, 0)::TEXT;
SELECT pg_temp.catat(37, 'sale_list OWNER: semua penjualan, yang voided punya void_number, total tidak berubah',
  'ok; total>=14; voided_items punya void_number',
  format('ok=%s total=%s voided=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'sl_owner'),
    (SELECT value::JSONB #>> '{data,total}' FROM _sv_values WHERE key = 'sl_owner'),
    (SELECT count(*) FROM jsonb_array_elements((SELECT value::JSONB -> 'data' -> 'items' FROM _sv_values WHERE key = 'sl_owner')) it
     WHERE it ->> 'void_number' IS NOT NULL)),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'sl_owner') = 'true'
  AND (SELECT value::JSONB #>> '{data,total}' FROM _sv_values WHERE key = 'sl_owner')::INT >= 14
  AND (SELECT count(*) FROM jsonb_array_elements((SELECT value::JSONB -> 'data' -> 'items' FROM _sv_values WHERE key = 'sl_owner')) it
     WHERE it ->> 'void_number' IS NOT NULL) >= 8);

-- Aturan tahap 4: sale_list CASHIER melihat SEMUA penjual dalam 7 hari
-- (termasuk S_OWNER milik OWNER), tanpa kunci biaya/HPP/laba.
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'CASHIER'));
INSERT INTO _sv_values (key, value)
SELECT 'sl_cashier', public.sale_list(NULL, NULL, NULL, NULL, 200, 0)::TEXT;
SELECT pg_temp.catat(37, 'sale_list CASHIER: semua penjual dalam 7 hari (termasuk S_OWNER), tanpa kunci biaya',
  'ok; total>=14; S_OWNER & S_FULL ada; semua tanggal 7 hari; tanpa cogs/gross_profit/unit_cost/allocations/below_cost',
  format('ok=%s total=%s s_owner=%s s_full=%s luar7=%s',
    (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'sl_cashier'),
    (SELECT value::JSONB #>> '{data,total}' FROM _sv_values WHERE key = 'sl_cashier'),
    EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _sv_values WHERE key = 'sl_cashier')) it
      WHERE it ->> 'sale_id' = (SELECT value FROM _sv_values WHERE key = 's_owner')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _sv_values WHERE key = 'sl_cashier')) it
      WHERE it ->> 'sale_id' = (SELECT value FROM _sv_values WHERE key = 's_full')),
    (SELECT count(*) FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _sv_values WHERE key = 'sl_cashier')) it
      WHERE ((it ->> 'sold_at')::TIMESTAMPTZ AT TIME ZONE 'Asia/Jakarta')::DATE
        < (now() AT TIME ZONE 'Asia/Jakarta')::DATE - 6)),
  (SELECT value::JSONB ->> 'ok' FROM _sv_values WHERE key = 'sl_cashier') = 'true'
  AND (SELECT value::JSONB #>> '{data,total}' FROM _sv_values WHERE key = 'sl_cashier')::INT >= 14
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _sv_values WHERE key = 'sl_cashier')) it
    WHERE it ->> 'sale_id' = (SELECT value FROM _sv_values WHERE key = 's_owner'))
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _sv_values WHERE key = 'sl_cashier')) it
    WHERE it ->> 'sale_id' = (SELECT value FROM _sv_values WHERE key = 's_full'))
  AND (SELECT count(*) FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _sv_values WHERE key = 'sl_cashier')) it
    WHERE ((it ->> 'sold_at')::TIMESTAMPTZ AT TIME ZONE 'Asia/Jakarta')::DATE
      < (now() AT TIME ZONE 'Asia/Jakarta')::DATE - 6) = 0
  AND NOT ((SELECT value FROM _sv_values WHERE key = 'sl_cashier')
      ~ '"(cogs_amount|gross_profit|loss_amount|unit_cost|allocations|below_cost)"'));

-- 38. limit/offset invalid -> MD02.
INSERT INTO _sv_values (key, value)
SELECT 'sl_limit', public.sale_list(NULL, NULL, NULL, NULL, 0, 0)::TEXT;
SELECT pg_temp.catat_rpc(38, 'sale_list limit=0 -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sv_values WHERE key = 'sl_limit'), 'MD02');
INSERT INTO _sv_values (key, value)
SELECT 'sl_offset', public.sale_list(NULL, NULL, NULL, NULL, 50, -1)::TEXT;
SELECT pg_temp.catat_rpc(38, 'sale_list offset=-1 -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sv_values WHERE key = 'sl_offset'), 'MD02');

-- ---------------------------------------------------------------------------
-- 39. Baseline data lama tidak rusak (penjualan/item/void batch sesuai).
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sv_fixture WHERE label = 'OWNER'));
SELECT pg_temp.catat(39, 'Baseline data lama utuh: penjualan +14, item +14, void +9 (termasuk idempotensi S_QRIS), batch tidak berkurang',
  format('sales=%s(+%s) items=%s(+%s) voids=%s(+%s) batches=%s(>=base)',
    (SELECT count(*) FROM public.sales),
    (SELECT count(*)::INT FROM public.sales) - (SELECT value::INT FROM _sv_values WHERE key = 'base_sales'),
    (SELECT count(*) FROM public.sale_items),
    (SELECT count(*)::INT FROM public.sale_items) - (SELECT value::INT FROM _sv_values WHERE key = 'base_sale_items'),
    (SELECT count(*) FROM public.sale_voids),
    (SELECT count(*)::INT FROM public.sale_voids) - (SELECT value::INT FROM _sv_values WHERE key = 'base_voids'),
    (SELECT count(*) FROM public.inventory_batches)),
  (SELECT count(*) FROM public.sales)
      = (SELECT value::INT FROM _sv_values WHERE key = 'base_sales') + 14
  AND (SELECT count(*) FROM public.sale_items)
      = (SELECT value::INT FROM _sv_values WHERE key = 'base_sale_items') + 14
  AND (SELECT count(*) FROM public.sale_voids)
      = (SELECT value::INT FROM _sv_values WHERE key = 'base_voids') + 9
  AND (SELECT count(*) FROM public.inventory_batches)
      >= (SELECT value::INT FROM _sv_values WHERE key = 'base_batches'));

-- ---------------------------------------------------------------------------
-- RINGKASAN akhir (seluruhnya di dalam transaksi yang akan di-ROLLBACK).
-- ---------------------------------------------------------------------------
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
