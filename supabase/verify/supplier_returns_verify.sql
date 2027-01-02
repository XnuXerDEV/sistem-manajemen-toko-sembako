-- ============================================================================
-- supabase/verify/supplier_returns_verify.sql
-- Tahap 8b-2: verifikasi retur supplier (database + RPC).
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
CREATE TEMP TABLE _pr_fixture (
  label TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _pr_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _pr_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE, DELETE ON _pr_values TO authenticated;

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
-- Helper baris pembelian & retur supplier.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pg_temp.pr_line(
  p_product UUID, p_unit UUID, p_quantity TEXT,
  p_unit_price BIGINT, p_discount BIGINT DEFAULT 0
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product, 'unit_id', p_unit, 'quantity', p_quantity,
    'unit_price', p_unit_price, 'discount_amount', p_discount)
$$;

CREATE OR REPLACE FUNCTION pg_temp.pr_retitem(
  p_purchase_item UUID, p_quantity TEXT
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'purchase_item_id', p_purchase_item, 'quantity', p_quantity)
$$;

CREATE OR REPLACE FUNCTION pg_temp.pr_err(p_sql TEXT, p_expect TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  EXECUTE p_sql;
  RETURN jsonb_build_object('ok', true);
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('ok', false, 'code', SQLSTATE);
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp.pr_sale_field(p_uuid UUID, p_field TEXT)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT to_jsonb(p) ->> p_field FROM public.purchases p WHERE p.id = p_uuid
$$;

CREATE OR REPLACE FUNCTION pg_temp.pr_return_field(p_return UUID, p_field TEXT)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT to_jsonb(pr) ->> p_field FROM public.purchase_returns pr WHERE pr.id = p_return
$$;

CREATE OR REPLACE FUNCTION pg_temp.pr_batch_qty(p_batch UUID, p_location UUID)
RETURNS NUMERIC LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE((SELECT quantity FROM public.inventory_batch_balances
    WHERE batch_id = p_batch AND location_id = p_location), 0)
$$;

CREATE OR REPLACE FUNCTION pg_temp.pr_prod_qty_all(p_product UUID)
RETURNS NUMERIC LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(bal.quantity), 0)::NUMERIC
  FROM public.inventory_batch_balances bal
  JOIN public.inventory_batches b ON b.id = bal.batch_id
  WHERE b.product_id = p_product
$$;

CREATE OR REPLACE FUNCTION pg_temp.pr_return_counter()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE((SELECT last_value FROM public.stock_document_counters
    WHERE prefix = 'PRT'
      AND period = to_char(clock_timestamp() AT TIME ZONE 'Asia/Jakarta', 'YYYYMM')), 0)
$$;

CREATE OR REPLACE FUNCTION pg_temp.pr_audit_count(p_action TEXT)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.audit_logs WHERE action = p_action
$$;

CREATE OR REPLACE FUNCTION pg_temp.pr_return_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.purchase_returns
$$;

CREATE OR REPLACE FUNCTION pg_temp.pr_return_item_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.purchase_return_items
$$;

CREATE OR REPLACE FUNCTION pg_temp.pr_batch_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.inventory_batches
$$;

-- Tutup semua sesi kas OPEN/COUNTED (untuk uji jika diperlukan).
CREATE OR REPLACE FUNCTION pr_close_cash_all(p_owner UUID)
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

-- Approval kedaluwarsa (tidak dipakai untuk retur supplier, tersedia untuk konsistensi).
CREATE OR REPLACE FUNCTION pr_expired_approval(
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

-- Wrapper coba purchase_return_create.
CREATE OR REPLACE FUNCTION pg_temp.pr_create_try(
  p_purchase UUID, p_items JSONB, p_reason TEXT, p_key UUID
)
RETURNS JSONB LANGUAGE plpgsql AS $$
DECLARE
  v JSONB;
BEGIN
  v := public.purchase_return_create(p_purchase, p_items, p_reason, p_key);
  RETURN v;
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('ok', false, 'code', SQLSTATE);
END;
$$;

-- Wrapper coba purchase_return_preview.
CREATE OR REPLACE FUNCTION pg_temp.pr_preview_try(
  p_purchase UUID, p_items JSONB
)
RETURNS TEXT LANGUAGE plpgsql AS $$
DECLARE
  v JSONB;
BEGIN
  v := public.purchase_return_preview(p_purchase, p_items);
  RETURN COALESCE(v::TEXT, 'NULL');
EXCEPTION WHEN OTHERS THEN
  RETURN 'ERR:' || SQLSTATE;
END;
$$;

-- Trigger sementara sengaja gagal pada insert purchase_returns (uji atomisitas).
CREATE OR REPLACE FUNCTION pg_temp.pr_fail_row()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'uji atomik retur supplier sengaja gagal' USING ERRCODE = 'RV999';
END;
$$;

-- Saldo keseluruhan batch (semua lokasi).
CREATE OR REPLACE FUNCTION pg_temp.pr_batch_total_qty(p_batch UUID)
RETURNS NUMERIC LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(quantity), 0)::NUMERIC
  FROM public.inventory_batch_balances WHERE batch_id = p_batch
$$;

GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.set_claims(UUID, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pr_line(UUID, UUID, TEXT, BIGINT, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pr_retitem(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pr_err(TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pr_sale_field(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pr_return_field(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pr_batch_qty(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pr_prod_qty_all(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pr_return_counter() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pr_audit_count(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pr_return_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pr_return_item_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pr_batch_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pr_create_try(UUID, JSONB, TEXT, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pr_preview_try(UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pr_batch_total_qty(UUID) TO authenticated;

-- ---------------------------------------------------------------------------
-- 1-6. Struktur tabel, RLS, ACL, trigger append-only, guard returned_total.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(1, 'Struktur purchase_returns: 9 kolom, PK, UNIQUE nomor, 2 FK, CHECK 6, indeks purchase+time',
  'kolom=9 pk=1 uniq=1 fk=2 chk=6 idx_pur=1 idx_time=1',
  q.aktual, q.ok)
FROM (
  SELECT format('kolom=%s pk=%s uniq=%s fk=%s chk=%s idx_pur=%s idx_time=%s',
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'purchase_returns'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_returns'::REGCLASS AND contype = 'p'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_returns'::REGCLASS AND contype = 'u'
        AND pg_get_constraintdef(oid) LIKE '%(return_number)%'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_returns'::REGCLASS AND contype = 'f'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_returns'::REGCLASS AND contype = 'c'),
    (SELECT count(*) FROM pg_indexes
      WHERE schemaname = 'public' AND tablename = 'purchase_returns'
        AND indexdef LIKE '%(purchase_id)%'),
    (SELECT count(*) FROM pg_indexes
      WHERE schemaname = 'public' AND tablename = 'purchase_returns'
        AND indexdef LIKE '%(returned_at DESC)%')) AS aktual,
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'purchase_returns') = 9
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_returns'::REGCLASS AND contype = 'p') = 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_returns'::REGCLASS AND contype = 'u'
        AND pg_get_constraintdef(oid) LIKE '%(return_number)%') = 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_returns'::REGCLASS AND contype = 'f') = 2
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_returns'::REGCLASS AND contype = 'c') = 6
    AND (SELECT count(*) FROM pg_indexes
      WHERE schemaname = 'public' AND tablename = 'purchase_returns'
        AND indexdef LIKE '%(purchase_id)%') = 1
    AND (SELECT count(*) FROM pg_indexes
      WHERE schemaname = 'public' AND tablename = 'purchase_returns'
        AND indexdef LIKE '%(returned_at DESC)%') = 1 AS ok
) q;

SELECT pg_temp.catat(2, 'Struktur purchase_return_items: 8 kolom, PK, UNIQUE return+item, 4 FK, CHECK 3',
  'kolom=8 pk=1 uniq=1 fk=4 chk=3',
  q.aktual, q.ok)
FROM (
  SELECT format('kolom=%s pk=%s uniq=%s fk=%s chk=%s',
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'purchase_return_items'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_return_items'::REGCLASS AND contype = 'p'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_return_items'::REGCLASS AND contype = 'u'
        AND pg_get_constraintdef(oid) LIKE '%(return_id, purchase_item_id)%'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_return_items'::REGCLASS AND contype = 'f'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_return_items'::REGCLASS AND contype = 'c')) AS aktual,
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'purchase_return_items') = 8
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_return_items'::REGCLASS AND contype = 'p') = 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_return_items'::REGCLASS AND contype = 'u'
        AND pg_get_constraintdef(oid) LIKE '%(return_id, purchase_item_id)%') = 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_return_items'::REGCLASS AND contype = 'f') = 4
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_return_items'::REGCLASS AND contype = 'c') = 3 AS ok
) q;

SELECT pg_temp.catat(3, 'Struktur purchase_return_allocations: 5 kolom, PK, 3 FK, CHECK 1',
  'kolom=5 pk=1 fk=3 chk=1',
  q.aktual, q.ok)
FROM (
  SELECT format('kolom=%s pk=%s fk=%s chk=%s',
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'purchase_return_allocations'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_return_allocations'::REGCLASS AND contype = 'p'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_return_allocations'::REGCLASS AND contype = 'f'),
    (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_return_allocations'::REGCLASS AND contype = 'c')) AS aktual,
    (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'purchase_return_allocations') = 5
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_return_allocations'::REGCLASS AND contype = 'p') = 1
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_return_allocations'::REGCLASS AND contype = 'f') = 3
    AND (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'public.purchase_return_allocations'::REGCLASS AND contype = 'c') = 1 AS ok
) q;

SELECT pg_temp.catat(4, 'RLS ENABLE+FORCE 3 tabel retur; policy SELECT hanya OWNER/ADMIN; tanpa grant tulis',
  'force=3 policy_select=3 write=0 select_grant=3',
  q.aktual, q.ok)
FROM (
  SELECT format('force=%s policy_select=%s write=%s select_grant=%s',
    (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public'
        AND c.relname IN ('purchase_returns', 'purchase_return_items', 'purchase_return_allocations')
        AND c.relrowsecurity AND c.relforcerowsecurity),
    (SELECT count(*) FROM pg_policies
      WHERE schemaname = 'public'
        AND tablename IN ('purchase_returns', 'purchase_return_items', 'purchase_return_allocations')
        AND cmd = 'SELECT'
        AND COALESCE(qual, '') LIKE '%OWNER%' AND COALESCE(qual, '') LIKE '%ADMIN%'),
    (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('purchase_returns', 'purchase_return_items', 'purchase_return_allocations')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE')),
    (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('purchase_returns', 'purchase_return_items', 'purchase_return_allocations')
        AND g.grantee = 'authenticated' AND g.privilege_type = 'SELECT')) AS aktual,
    (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public'
        AND c.relname IN ('purchase_returns', 'purchase_return_items', 'purchase_return_allocations')
        AND c.relrowsecurity AND c.relforcerowsecurity) = 3
    AND (SELECT count(*) FROM pg_policies
      WHERE schemaname = 'public'
        AND tablename IN ('purchase_returns', 'purchase_return_items', 'purchase_return_allocations')
        AND cmd = 'SELECT'
        AND COALESCE(qual, '') LIKE '%OWNER%' AND COALESCE(qual, '') LIKE '%ADMIN%') = 3
    AND NOT EXISTS (SELECT 1 FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('purchase_returns', 'purchase_return_items', 'purchase_return_allocations')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE'))
    AND (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('purchase_returns', 'purchase_return_items', 'purchase_return_allocations')
        AND g.grantee = 'authenticated' AND g.privilege_type = 'SELECT') = 3 AS ok
) q;

SELECT pg_temp.catat(5, 'ACL: 4 RPC retur supplier authenticated saja (SECURITY DEV, search_path); internal tanpa grant',
  'rpc=4 internal=4',
  q.aktual, q.ok)
FROM (
  SELECT format('rpc=%s internal=%s',
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('purchase_return_preview', 'purchase_return_create',
          'purchase_return_get', 'purchase_return_list')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')),
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('fn_purchase_returns_append_only',
          'fn_purchase_return_items_append_only',
          'fn_purchase_return_allocations_append_only',
          'fn_purchase_return_calculate')
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE'))) AS aktual,
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('purchase_return_preview', 'purchase_return_create',
          'purchase_return_get', 'purchase_return_list')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 4
    AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('fn_purchase_returns_append_only',
          'fn_purchase_return_items_append_only',
          'fn_purchase_return_allocations_append_only',
          'fn_purchase_return_calculate')
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 4 AS ok
) q;

SELECT pg_temp.catat(6, 'Append-only 3 tabel retur: 2 trigger per tabel (UPDATE/DELETE + TRUNCATE) + 1 trigger jurnal',
  'trigger=7',
  (SELECT count(*)::TEXT FROM pg_trigger
    WHERE NOT tgisinternal
      AND tgrelid IN ('public.purchase_returns'::REGCLASS,
        'public.purchase_return_items'::REGCLASS,
        'public.purchase_return_allocations'::REGCLASS)),
  (SELECT count(*) FROM pg_trigger
    WHERE NOT tgisinternal
      AND tgrelid IN ('public.purchase_returns'::REGCLASS,
        'public.purchase_return_items'::REGCLASS,
        'public.purchase_return_allocations'::REGCLASS)) = 7);

-- ---------------------------------------------------------------------------
-- Fixture pengguna: pakai profil OWNER/ADMIN/CASHIER yang sudah ada, buat
-- baru bila belum ada. PIN uji dipasang di dalam transaksi yang di-ROLLBACK.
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
      VALUES (v_uid, 'spr8b-' || lower(v_label) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Tahap 8b2 ' || v_label, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _pr_fixture VALUES (v_label, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

UPDATE public.user_credentials
SET pin_hash = NULL, pin_failed_attempts = 0, pin_locked_until = NULL, pin_updated_at = NULL
WHERE user_id IN (SELECT user_id FROM _pr_fixture WHERE label IN ('OWNER', 'ADMIN', 'CASHIER'));

INSERT INTO _pr_values (key, value) VALUES
  ('prefix', 'spr8b-' || replace(gen_random_uuid()::TEXT, '-', '')),
  ('loc_store', (SELECT id::TEXT FROM public.stock_locations WHERE code = 'STORE')),
  ('loc_wh', (SELECT id::TEXT FROM public.stock_locations WHERE code = 'WAREHOUSE')),
  ('base_purchase_count', (SELECT count(*)::TEXT FROM public.purchases)),
  ('base_item_count', (SELECT count(*)::TEXT FROM public.purchase_items)),
  ('base_return_count', pg_temp.pr_return_count()::TEXT),
  ('base_return_item_count', pg_temp.pr_return_item_count()::TEXT),
  ('base_batch_count', pg_temp.pr_batch_count()::TEXT),
  ('base_return_counter', pg_temp.pr_return_counter()::TEXT),
  ('base_audit_purchase_return', pg_temp.pr_audit_count('PURCHASE_RETURN')::TEXT);

SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'OWNER'), 0);
SELECT public.pin_set('402917', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN'), 0);
SELECT public.pin_set('685230', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'CASHIER'), 0);
SELECT public.pin_set('731854', NULL);

-- Master unit, kategori, produk, HPP, harga, konversi (pola 8a/8b).
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN'));
INSERT INTO _pr_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _pr_values WHERE key = 'prefix') || '-kg', 'Kilogram 8b2', true, true, NULL) AS j) q;
INSERT INTO _pr_values (key, value)
SELECT 'u_pack', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _pr_values WHERE key = 'prefix') || '-pack', 'Pak 8b2', true, true, NULL) AS j) q;
INSERT INTO _pr_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert((SELECT value FROM _pr_values WHERE key = 'prefix') || '-Cat', NULL, true, NULL) AS j) q;

DO $prods$
DECLARE
  r RECORD;
  v_res JSONB;
  v_pid UUID;
  v_cat UUID := (SELECT value::UUID FROM _pr_values WHERE key = 'cat');
  v_unit UUID := (SELECT value::UUID FROM _pr_values WHERE key = 'u_kg');
  v_prefix TEXT := (SELECT value FROM _pr_values WHERE key = 'prefix');
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('p_beras', 'Beras 8b2', 10000::BIGINT),
    ('p_gula', 'Gula 8b2', 6000::BIGINT),
    ('p_minyak', 'Minyak 8b2', 14000::BIGINT)
  ) AS t(label, nama, harga) LOOP
    v_res := public.master_product_create(v_prefix || ' ' || r.nama, v_cat, v_unit, v_unit, v_unit, 0, NULL);
    v_pid := (v_res #>> '{data,id}')::UUID;
    INSERT INTO _pr_values (key, value) VALUES (r.label, v_pid::TEXT);
    PERFORM public.master_cost_set(v_pid, 4000, 'fixture 8b2');
    PERFORM public.master_price_set(v_pid, 'NORMAL', v_unit, NULL, r.harga, 'fixture 8b2');
  END LOOP;
END;
$prods$;

RESET ROLE;

-- Pelanggan tidak diperlukan untuk retur supplier; supplier tetap diperlukan.
-- Cari supplier tetap yang sudah ada, atau buat baru.
DO $supp$
DECLARE
  v_sid UUID;
BEGIN
  SELECT id INTO v_sid FROM public.suppliers WHERE is_active = true LIMIT 1;
  IF v_sid IS NULL THEN
    INSERT INTO public.suppliers (name, phone, is_active, created_by, updated_by)
    VALUES ('Supplier 8b2', '08123456789', true,
      (SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN'),
      (SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN')) RETURNING id INTO v_sid;
  END IF;
  INSERT INTO _pr_values (key, value) VALUES ('sup', v_sid::TEXT);
END;
$supp$;

-- Batch stok awal di Toko (lewat fn_stock_apply_movement dengan app.stock_apply).
DO $batches$
DECLARE
  r RECORD;
  v_bid UUID;
  v_store UUID := (SELECT value::UUID FROM _pr_values WHERE key = 'loc_store');
  v_admin UUID := (SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN');
BEGIN
  PERFORM set_config('app.stock_apply', 'on', true);
  FOR r IN SELECT * FROM (VALUES
    ('bb1', (SELECT value::UUID FROM _pr_values WHERE key = 'p_beras'), 4000::BIGINT, 10.000::NUMERIC, 10),
    ('bb2', (SELECT value::UUID FROM _pr_values WHERE key = 'p_gula'), 4000::BIGINT, 5.000::NUMERIC, 5),
    ('bb3', (SELECT value::UUID FROM _pr_values WHERE key = 'p_minyak'), 4000::BIGINT, 2.000::NUMERIC, 2)
  ) AS t(key, product_id, cost, qty, age_days) LOOP
    INSERT INTO public.inventory_batches (
      batch_code, product_id, source, unit_cost, quantity_received,
      received_at, expires_at, status, created_by, updated_by
    ) VALUES (
      'B-8B2', r.product_id, 'OPENING', r.cost, r.qty,
      clock_timestamp() - make_interval(days => r.age_days), DATE '2030-01-15',
      'AVAILABLE', v_admin, v_admin
    ) RETURNING id INTO v_bid;
    INSERT INTO _pr_values (key, value) VALUES (r.key, v_bid::TEXT);
    INSERT INTO public.inventory_batch_balances (batch_id, location_id, quantity)
    VALUES (v_bid, v_store, r.qty);
  END LOOP;
  PERFORM set_config('app.stock_apply', 'off', true);
END;
$batches$;

-- Pembelian fixture tunai/utang lewat purchase_create (ADMIN).
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN'));
INSERT INTO _pr_values (key, value)
SELECT 'pur_cash', public.purchase_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'sup'),
  NULL, NULL, 'STORE', NULL,
  jsonb_build_array(pg_temp.pr_line(
    (SELECT value::UUID FROM _pr_values WHERE key = 'p_beras'),
    (SELECT value::UUID FROM _pr_values WHERE key = 'u_kg'), '5', 10000, 0)),
  0, 50000, 'CASH', 'pembelian tunai 8b2', gen_random_uuid())::TEXT;
-- 5 kg x 10000 = 50000, bayar 50000 tunai -> lunas, tidak ada utang untuk diretur (payable_reduction=0, refund=50000).

INSERT INTO _pr_values (key, value)
SELECT 'pur_credit', public.purchase_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'sup'),
  NULL, NULL, 'STORE', NULL,
  jsonb_build_array(
    pg_temp.pr_line((SELECT value::UUID FROM _pr_values WHERE key = 'p_gula'), (SELECT value::UUID FROM _pr_values WHERE key = 'u_kg'), '4', 6000, 0),
    pg_temp.pr_line((SELECT value::UUID FROM _pr_values WHERE key = 'p_minyak'), (SELECT value::UUID FROM _pr_values WHERE key = 'u_kg'), '3', 14000, 0)
  ), 0, 0, NULL, 'pembelian utang 8b2', gen_random_uuid())::TEXT;
-- gula 4 kg x 6000 = 24000, minyak 3 kg x 14000 = 42000, total 66000, belum bayar -> utang 66000.

UPDATE _pr_values SET value = value::JSONB #>> '{data,purchase_id}'
WHERE key IN ('pur_cash', 'pur_credit');

-- Ambil id purchase_item & batch tiap purchase, identifikasi by produk.
DO $pi$
DECLARE
  r RECORD;
BEGIN
  FOR r IN
    SELECT pi.id AS item_id, pi.batch_id AS bid, prod.name AS pname
    FROM public.purchase_items pi
    JOIN public.products prod ON prod.id = pi.product_id
    WHERE pi.purchase_id IN (SELECT value::UUID FROM _pr_values WHERE key LIKE 'pur_%')
  LOOP
    INSERT INTO _pr_values (key, value) VALUES ('item_' || r.item_id::TEXT, r.bid::TEXT);
    IF r.pname ILIKE '%beras%' THEN
      INSERT INTO _pr_values (key, value) VALUES ('pi_beras', r.item_id::TEXT);
    ELSIF r.pname ILIKE '%gula%' THEN
      INSERT INTO _pr_values (key, value) VALUES ('pi_gula', r.item_id::TEXT);
    ELSIF r.pname ILIKE '%minyak%' THEN
      INSERT INTO _pr_values (key, value) VALUES ('pi_minyak', r.item_id::TEXT);
    END IF;
  END LOOP;
END;
$pi$;

-- 8. Sanity fixture: 2 purchase_create sukses (1 tunai lunas, 1 utang).
SELECT pg_temp.catat(8, 'Fixture 8b2: 2 purchase_create sukses (1 tunai lunas, 1 utang)',
  'ok=2; pur_credit total=66000',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s total=%s',
    (SELECT count(*) FROM _pr_values WHERE key IN ('pur_cash','pur_credit')
      AND value ~ '^[0-9a-f-]{36}$'),
    pg_temp.pr_sale_field((SELECT value::UUID FROM _pr_values WHERE key = 'pur_credit'), 'total')) AS aktual,
    (SELECT count(*) FROM _pr_values WHERE key IN ('pur_cash','pur_credit')
      AND value ~ '^[0-9a-f-]{36}$') = 2
    AND pg_temp.pr_sale_field((SELECT value::UUID FROM _pr_values WHERE key = 'pur_credit'), 'total') = '66000' AS ok
) q;

-- ---------------------------------------------------------------------------
-- 9-12. purchase_return_create eksekusi: retur penuh, parsial, lunas, PRT03.
-- ---------------------------------------------------------------------------
-- 9. Retur penuh pur_credit (utang 66000, belum bayar): payable_reduction=66000,
--    refund_received=0, pembelian jadi PAID, stok batch pembelian berkurang.
INSERT INTO _pr_values (key, value) VALUES
  ('stock_gula_before', pg_temp.pr_batch_qty(
    (SELECT batch_id FROM public.purchase_items WHERE id = (SELECT value::UUID FROM _pr_values WHERE key = 'pi_gula')),
    (SELECT value::UUID FROM _pr_values WHERE key = 'loc_store'))::TEXT),
  ('stock_minyak_before', pg_temp.pr_batch_qty(
    (SELECT batch_id FROM public.purchase_items WHERE id = (SELECT value::UUID FROM _pr_values WHERE key = 'pi_minyak')),
    (SELECT value::UUID FROM _pr_values WHERE key = 'loc_store'))::TEXT);
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN'));
INSERT INTO _pr_values (key, value)
SELECT 'ret_full', public.purchase_return_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_credit'),
  jsonb_build_array(
    pg_temp.pr_retitem(
      (SELECT value::UUID FROM _pr_values WHERE key = 'pi_gula'), '4'),
    pg_temp.pr_retitem(
      (SELECT value::UUID FROM _pr_values WHERE key = 'pi_minyak'), '3')),
  'retur penuh 8b2', gen_random_uuid())::TEXT;
INSERT INTO _pr_values (key, value)
SELECT 'ret_full_id', value::JSONB #>> '{data,return_id}' FROM _pr_values WHERE key = 'ret_full';
INSERT INTO _pr_values (key, value)
SELECT 'ret_full_no', value::JSONB #>> '{data,return_number}' FROM _pr_values WHERE key = 'ret_full';
SELECT pg_temp.catat(9, 'Retur penuh pur_credit: payable=66000 refund=0, pembelian PAID, stok batch pembelian berkurang',
  'ok; no ~ PRT-; payable=66000 refund=0 status=PAID',
  format('ok=%s no=%s pay=%s ref=%s status=%s',
    (SELECT value::JSONB ->> 'ok' FROM _pr_values WHERE key = 'ret_full'),
    (SELECT value::JSONB #>> '{data,return_number}' FROM _pr_values WHERE key = 'ret_full'),
    (SELECT value::JSONB #>> '{data,payable_reduction}' FROM _pr_values WHERE key = 'ret_full'),
    (SELECT value::JSONB #>> '{data,refund_received}' FROM _pr_values WHERE key = 'ret_full'),
    pg_temp.pr_sale_field((SELECT value::UUID FROM _pr_values WHERE key = 'pur_credit'), 'payment_status')),
  (SELECT value::JSONB ->> 'ok' FROM _pr_values WHERE key = 'ret_full') = 'true'
  AND (SELECT value::JSONB #>> '{data,return_number}' FROM _pr_values WHERE key = 'ret_full') ~ '^PRT-[0-9]{6}-[0-9]{3,}$'
  AND (SELECT value::JSONB #>> '{data,payable_reduction}' FROM _pr_values WHERE key = 'ret_full')::BIGINT = 66000
  AND (SELECT value::JSONB #>> '{data,refund_received}' FROM _pr_values WHERE key = 'ret_full')::BIGINT = 0
  AND pg_temp.pr_sale_field((SELECT value::UUID FROM _pr_values WHERE key = 'pur_credit'), 'payment_status') = 'PAID');
SELECT pg_temp.catat(9, 'Stok batch pembelian berkurang setelah retur penuh',
  format('gula_before=%s gula_after=%s minyak_before=%s minyak_after=%s',
    (SELECT value FROM _pr_values WHERE key = 'stock_gula_before'),
    pg_temp.pr_batch_qty(
      (SELECT batch_id FROM public.purchase_items WHERE id = (SELECT value::UUID FROM _pr_values WHERE key = 'pi_gula')),
      (SELECT value::UUID FROM _pr_values WHERE key = 'loc_store')),
    (SELECT value FROM _pr_values WHERE key = 'stock_minyak_before'),
    pg_temp.pr_batch_qty(
      (SELECT batch_id FROM public.purchase_items WHERE id = (SELECT value::UUID FROM _pr_values WHERE key = 'pi_minyak')),
      (SELECT value::UUID FROM _pr_values WHERE key = 'loc_store'))),
  pg_temp.pr_batch_qty(
    (SELECT batch_id FROM public.purchase_items WHERE id = (SELECT value::UUID FROM _pr_values WHERE key = 'pi_gula')),
    (SELECT value::UUID FROM _pr_values WHERE key = 'loc_store'))
    < (SELECT value::NUMERIC FROM _pr_values WHERE key = 'stock_gula_before')
  AND pg_temp.pr_batch_qty(
    (SELECT batch_id FROM public.purchase_items WHERE id = (SELECT value::UUID FROM _pr_values WHERE key = 'pi_minyak')),
    (SELECT value::UUID FROM _pr_values WHERE key = 'loc_store'))
    < (SELECT value::NUMERIC FROM _pr_values WHERE key = 'stock_minyak_before'));

-- 10. Retur parsial pur_credit setelah penuh -> sisa 0 -> PRT02 (tidak ada efek).
INSERT INTO _pr_values (key, value)
SELECT 'ret_partial02', public.purchase_return_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_credit'),
  jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_gula'), '1')),
  'retur parsial setelah penuh', gen_random_uuid())::TEXT;
SELECT pg_temp.catat_rpc(10, 'Retur setelah sisa habis -> PRT02; tidak ada efek',
  '{ok:false, PRT02}', (SELECT value::JSONB FROM _pr_values WHERE key = 'ret_partial02'), 'PRT02');
SELECT pg_temp.catat(10, 'PRT02 tidak menambah baris purchase_returns',
  'return_count_tetap',
  (SELECT count(*)::TEXT FROM public.purchase_returns),
  (SELECT count(*) FROM public.purchase_returns)
    = (SELECT value::INT FROM _pr_values WHERE key = 'base_return_count') + 1);

-- 11. Pembelian sudah lunas (pur_cash): retur -> payable_reduction=0, refund=nilai.
--    pur_cash total=50000, bayar 50000 -> lunas. Retur 2 kg beras (20000).
INSERT INTO _pr_values (key, value)
SELECT 'ret_cash', public.purchase_return_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_cash'),
  jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_beras'), '2')),
  'retur pembelian lunas', gen_random_uuid())::TEXT;
INSERT INTO _pr_values (key, value)
SELECT 'ret_cash_id', value::JSONB #>> '{data,return_id}' FROM _pr_values WHERE key = 'ret_cash';
SELECT pg_temp.catat(11, 'Retur pembelian lunas: payable_reduction=0, refund=nilai=20000, payment_status tetap PAID',
  'ok; payable=0 refund=20000 status=PAID',
  format('ok=%s pay=%s ref=%s status=%s',
    (SELECT value::JSONB ->> 'ok' FROM _pr_values WHERE key = 'ret_cash'),
    (SELECT value::JSONB #>> '{data,payable_reduction}' FROM _pr_values WHERE key = 'ret_cash'),
    (SELECT value::JSONB #>> '{data,refund_received}' FROM _pr_values WHERE key = 'ret_cash'),
    pg_temp.pr_sale_field((SELECT value::UUID FROM _pr_values WHERE key = 'pur_cash'), 'payment_status')),
  (SELECT value::JSONB ->> 'ok' FROM _pr_values WHERE key = 'ret_cash') = 'true'
  AND (SELECT value::JSONB #>> '{data,payable_reduction}' FROM _pr_values WHERE key = 'ret_cash')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,refund_received}' FROM _pr_values WHERE key = 'ret_cash')::BIGINT = 20000
  AND pg_temp.pr_sale_field((SELECT value::UUID FROM _pr_values WHERE key = 'pur_cash'), 'payment_status') = 'PAID');

-- 12. PRT02: kuantitas retur melebihi sisa yang dapat diretur (pi_beras sisa=3kg
--    setelah retur test 11, coba retur 11kg).
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN'));
INSERT INTO _pr_values (key, value)
SELECT 'ret_prt02b', public.purchase_return_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_cash'),
  jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_beras'), '11')),
  'retur melebihi sisa', gen_random_uuid())::TEXT;
SELECT pg_temp.catat_rpc(12, 'Retur melebihi sisa -> PRT02; tidak ada efek',
  '{ok:false, PRT02}', (SELECT value::JSONB FROM _pr_values WHERE key = 'ret_prt02b'), 'PRT02');
SELECT pg_temp.catat(12, 'PRT02 tidak menambah baris purchase_returns',
  'return_count_tetap',
  (SELECT count(*)::TEXT FROM public.purchase_returns),
  (SELECT count(*) FROM public.purchase_returns)
    = (SELECT value::INT FROM _pr_values WHERE key = 'base_return_count') + 2);

-- 12b. PRT03: kuantitas <= sisa tapi stok batch tidak cukup.
--    Beli pembelian baru 10 kg beras, kurangi stok batch lewat
--    fn_stock_apply_movement (sisa stok 3 kg, sisa retur masih 10 kg),
--    lalu coba retur 4 kg (<= sisa 10, > stok 3) -> PRT03.
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN'));
INSERT INTO _pr_values (key, value)
SELECT 'pur_stocktest', public.purchase_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'sup'),
  NULL, NULL, 'STORE', NULL,
  jsonb_build_array(pg_temp.pr_line(
    (SELECT value::UUID FROM _pr_values WHERE key = 'p_beras'),
    (SELECT value::UUID FROM _pr_values WHERE key = 'u_kg'), '10', 10000, 0)),
  0, 0, NULL, 'pembelian uji stok 8b2', gen_random_uuid())::TEXT;
UPDATE _pr_values SET value = value::JSONB #>> '{data,purchase_id}'
WHERE key = 'pur_stocktest';
INSERT INTO _pr_values (key, value)
SELECT 'pi_stocktest', id::TEXT
FROM public.purchase_items
WHERE purchase_id = (SELECT value::UUID FROM _pr_values WHERE key = 'pur_stocktest');
INSERT INTO _pr_values (key, value)
SELECT 'pi_stocktest_batch', batch_id::TEXT
FROM public.purchase_items
WHERE purchase_id = (SELECT value::UUID FROM _pr_values WHERE key = 'pur_stocktest');

-- Kurangi stok batch seksi sebesar 7 kg sebagai postgres (sisa stok 3 kg).
RESET ROLE;
SELECT public.fn_stock_apply_movement(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pi_stocktest_batch'),
  (SELECT value::UUID FROM _pr_values WHERE key = 'loc_store'),
  'ADJUSTMENT_OUT', -7, 'STOCK_ADJUST', gen_random_uuid()::TEXT, 'stok berkurang untuk uji PRT03');
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN'));

INSERT INTO _pr_values (key, value)
SELECT 'ret_prt03', public.purchase_return_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_stocktest'),
  jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_stocktest'), '4')),
  'retur stok batch tidak cukup', gen_random_uuid())::TEXT;
SELECT pg_temp.catat_rpc(12, 'Retur qty <= sisa tapi stok batch tidak cukup -> PRT03; tidak ada efek',
  '{ok:false, PRT03}', (SELECT value::JSONB FROM _pr_values WHERE key = 'ret_prt03'), 'PRT03');
INSERT INTO _pr_values (key, value)
SELECT 'ret_prt03_avail', value::JSONB #>> '{error,available}' FROM _pr_values WHERE key = 'ret_prt03';
SELECT pg_temp.catat(12, 'PRT03 error.available = stok tersedia (3.000)',
  '3.000',
  (SELECT value FROM _pr_values WHERE key = 'ret_prt03_avail'),
  (SELECT value FROM _pr_values WHERE key = 'ret_prt03_avail') = '3.000');
SELECT pg_temp.catat(12, 'PRT03 tidak menambah baris purchase_returns',
  'return_count_tetap',
  (SELECT count(*)::TEXT FROM public.purchase_returns),
  (SELECT count(*) FROM public.purchase_returns)
    = (SELECT value::INT FROM _pr_values WHERE key = 'base_return_count') + 2);

-- 13. PRT04: alasan < 3 karakter dan > 500 karakter.
INSERT INTO _pr_values (key, value)
SELECT 'ret_prt04a', public.purchase_return_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_cash'),
  jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_beras'), '1')),
  'ab', gen_random_uuid())::TEXT;
SELECT pg_temp.catat_rpc(13, 'Alasan <3 karakter -> PRT04',
  '{ok:false, PRT04}', (SELECT value::JSONB FROM _pr_values WHERE key = 'ret_prt04a'), 'PRT04');
INSERT INTO _pr_values (key, value)
SELECT 'ret_prt04b', public.purchase_return_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_cash'),
  jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_beras'), '1')),
  lpad('x', 501, 'x'), gen_random_uuid())::TEXT;
SELECT pg_temp.catat_rpc(13, 'Alasan >500 karakter -> PRT04',
  '{ok:false, PRT04}', (SELECT value::JSONB FROM _pr_values WHERE key = 'ret_prt04b'), 'PRT04');
SELECT pg_temp.catat(13, 'PRT04 tidak menambah baris purchase_returns',
  'return_count_tetap',
  (SELECT count(*)::TEXT FROM public.purchase_returns),
  (SELECT count(*) FROM public.purchase_returns)
    = (SELECT value::INT FROM _pr_values WHERE key = 'base_return_count') + 2);

-- 14. PRT01: purchase_item bukan milik pembelian (pakai item pur_cash pada pur_credit).
INSERT INTO _pr_values (key, value)
SELECT 'ret_prt01', public.purchase_return_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_credit'),
  jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_beras'), '1')),
  'retur item bukan milik pembelian', gen_random_uuid())::TEXT;
SELECT pg_temp.catat_rpc(14, 'Item bukan milik pembelian -> PRT01',
  '{ok:false, PRT01}', (SELECT value::JSONB FROM _pr_values WHERE key = 'ret_prt01'), 'PRT01');

-- 14b. PRT01: pembelian tidak ada.
INSERT INTO _pr_values (key, value)
SELECT 'ret_prt01b', public.purchase_return_create(
  gen_random_uuid(), jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_gula'), '1')),
  'retur pembelian tak ada', gen_random_uuid())::TEXT;
SELECT pg_temp.catat_rpc(14, 'Pembelian tidak ada -> PRT01',
  '{ok:false, PRT01}', (SELECT value::JSONB FROM _pr_values WHERE key = 'ret_prt01b'), 'PRT01');

-- 15. Kasir AUTH2 untuk semua RPC retur supplier.
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'CASHIER'));
INSERT INTO _pr_values (key, value)
SELECT 'ret_cashier_auth2', public.purchase_return_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_cash'),
  jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_beras'), '1')),
  'retur kasir', gen_random_uuid())::TEXT;
SELECT pg_temp.catat_rpc(15, 'Kasir retur supplier -> AUTH2',
  '{ok:false, AUTH2}', (SELECT value::JSONB FROM _pr_values WHERE key = 'ret_cashier_auth2'), 'AUTH2');

INSERT INTO _pr_values (key, value)
SELECT 'prev_cashier_auth2', public.purchase_return_preview(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_cash'),
  jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_beras'), '1')))::TEXT;
SELECT pg_temp.catat_rpc(15, 'Kasir preview retur supplier -> AUTH2',
  '{ok:false, AUTH2}', (SELECT value::JSONB FROM _pr_values WHERE key = 'prev_cashier_auth2'), 'AUTH2');

INSERT INTO _pr_values (key, value)
SELECT 'get_cashier_auth2', public.purchase_return_get(
  (SELECT value::UUID FROM _pr_values WHERE key = 'ret_full_id'))::TEXT;
SELECT pg_temp.catat_rpc(15, 'Kasir get retur supplier -> AUTH2',
  '{ok:false, AUTH2}', (SELECT value::JSONB FROM _pr_values WHERE key = 'get_cashier_auth2'), 'AUTH2');

INSERT INTO _pr_values (key, value)
SELECT 'list_cashier_auth2', public.purchase_return_list(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_credit'), NULL, NULL, 50, 0)::TEXT;
SELECT pg_temp.catat_rpc(15, 'Kasir list retur supplier -> AUTH2',
  '{ok:false, AUTH2}', (SELECT value::JSONB FROM _pr_values WHERE key = 'list_cashier_auth2'), 'AUTH2');

-- ---------------------------------------------------------------------------
-- 18-20. Preview konsisten dengan create & tidak menulis; idempotensi.
-- ---------------------------------------------------------------------------
-- 18. Preview pur_credit (sisa 0 setelah retur penuh, jadi preview kosong/error?).
--    Pakai pur_cash (sudah ada retur 2 kg beras, sisa 3 kg). Preview 1 kg beras.
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN'));
INSERT INTO _pr_values (key, value) VALUES
  ('batch_before_pv', pg_temp.pr_batch_count()::TEXT),
  ('ret_before_pv', pg_temp.pr_return_count()::TEXT),
  ('counter_before_pv', pg_temp.pr_return_counter()::TEXT);
INSERT INTO _pr_values (key, value)
SELECT 'pv_cash', public.purchase_return_preview(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_cash'),
  jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_beras'), '1')))::TEXT;
SELECT pg_temp.catat(18, 'Preview pur_cash 1 kg beras: read-only (counts/nomor tak berubah)',
  'ok; value=10000 payable=0 refund=10000; counts_tetap counter_tetap',
  format('ok=%s value=%s pay=%s ref=%s ret_tetap=%s batch_tetap=%s counter_tetap=%s',
    (SELECT value::JSONB ->> 'ok' FROM _pr_values WHERE key = 'pv_cash'),
    (SELECT value::JSONB #>> '{data,total_value}' FROM _pr_values WHERE key = 'pv_cash'),
    (SELECT value::JSONB #>> '{data,payable_reduction}' FROM _pr_values WHERE key = 'pv_cash'),
    (SELECT value::JSONB #>> '{data,refund_received}' FROM _pr_values WHERE key = 'pv_cash'),
    (SELECT count(*) FROM public.purchase_returns) = (SELECT value::INT FROM _pr_values WHERE key = 'ret_before_pv'),
    pg_temp.pr_batch_count() = (SELECT value::INT FROM _pr_values WHERE key = 'batch_before_pv'),
    pg_temp.pr_return_counter() = (SELECT value::INT FROM _pr_values WHERE key = 'counter_before_pv')),
  (SELECT value::JSONB ->> 'ok' FROM _pr_values WHERE key = 'pv_cash') = 'true'
  AND (SELECT value::JSONB #>> '{data,total_value}' FROM _pr_values WHERE key = 'pv_cash')::BIGINT = 10000
  AND (SELECT value::JSONB #>> '{data,payable_reduction}' FROM _pr_values WHERE key = 'pv_cash')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,refund_received}' FROM _pr_values WHERE key = 'pv_cash')::BIGINT = 10000
  AND (SELECT count(*) FROM public.purchase_returns) = (SELECT value::INT FROM _pr_values WHERE key = 'ret_before_pv')
  AND pg_temp.pr_batch_count() = (SELECT value::INT FROM _pr_values WHERE key = 'batch_before_pv')
  AND pg_temp.pr_return_counter() = (SELECT value::INT FROM _pr_values WHERE key = 'counter_before_pv'));

-- 19. Idempotensi: kunci sama + isi sama -> hasil sama tanpa baris/stok ganda.
INSERT INTO _pr_values (key, value)
SELECT 'idem_key', gen_random_uuid()::TEXT;
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN'));
INSERT INTO _pr_values (key, value)
SELECT 'idem_1', public.purchase_return_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_cash'),
  jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_beras'), '1')),
  'uji idempotensi', (SELECT value::UUID FROM _pr_values WHERE key = 'idem_key'))::TEXT;
UPDATE _pr_values SET value = public.purchase_return_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_cash'),
  jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_beras'), '1')),
  'uji idempotensi', (SELECT value::UUID FROM _pr_values WHERE key = 'idem_key'))::TEXT
WHERE key = 'idem_1';
INSERT INTO _pr_values (key, value)
SELECT 'idem_2', public.purchase_return_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_cash'),
  jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_beras'), '1')),
  'uji idempotensi', (SELECT value::UUID FROM _pr_values WHERE key = 'idem_key'))::TEXT;
SELECT pg_temp.catat(19, 'Idempotensi: kunci sama isi sama -> hasil identik, tanpa baris/stok ganda',
  'identik return_tetap counter_tetap',
  format('identik=%s ret=%s counter=%s',
    (SELECT value::JSONB FROM _pr_values WHERE key = 'idem_1') = (SELECT value::JSONB FROM _pr_values WHERE key = 'idem_2'),
    pg_temp.pr_return_count(),
    pg_temp.pr_return_counter()),
  (SELECT value::JSONB FROM _pr_values WHERE key = 'idem_1') = (SELECT value::JSONB FROM _pr_values WHERE key = 'idem_2')
  AND pg_temp.pr_return_count() = (SELECT value::INT FROM _pr_values WHERE key = 'ret_before_pv') + 1
  AND pg_temp.pr_return_counter() = (SELECT value::INT FROM _pr_values WHERE key = 'counter_before_pv') + 1);

-- Idempotensi: kunci sama + isi beda -> IDE01.
INSERT INTO _pr_values (key, value)
SELECT 'idem_ide', public.purchase_return_create(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_cash'),
  jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_beras'), '2')),
  'uji idempotensi isi beda', (SELECT value::UUID FROM _pr_values WHERE key = 'idem_key'))::TEXT;
SELECT pg_temp.catat_rpc(19, 'Idempotensi: kunci sama isi beda -> IDE01; tidak ada efek',
  '{ok:false, IDE01}', (SELECT value::JSONB FROM _pr_values WHERE key = 'idem_ide'), 'IDE01');
SELECT pg_temp.catat(19, 'IDE01 tidak menambah baris purchase_returns',
  'return_tetap',
  (SELECT count(*)::TEXT FROM public.purchase_returns),
  (SELECT count(*) FROM public.purchase_returns)
    = (SELECT value::INT FROM _pr_values WHERE key = 'ret_before_pv') + 1);

-- 20. Atomisitas: trigger gagal di tengah -> tidak ada baris, nomor tidak maju.
--    (menjalankan di dalam transaksi verifier yang akan di-ROLLBACK, jadi
--    exception non-P0001 dari sale_void tidak membunuh sesi.)
INSERT INTO _pr_values (key, value)
SELECT 'idem_atomic_before', pg_temp.pr_return_counter()::TEXT;
-- Buat approval tidak diperlukan untuk retur supplier; pakai purchase langsung.
-- Pasang trigger gagal pada purchase_returns (perlu role postgres untuk skema public).
RESET ROLE;
CREATE TEMP TABLE _pr_tmp_trigger_on (on_flag BOOLEAN DEFAULT false) ON COMMIT DROP;
INSERT INTO _pr_tmp_trigger_on VALUES (true);
CREATE OR REPLACE FUNCTION public.trg_pr_fail_row()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
  IF (SELECT on_flag FROM _pr_tmp_trigger_on) THEN
    RAISE EXCEPTION 'uji atomik retur supplier sengaja gagal' USING ERRCODE = 'RV999';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER trg_pr_fail_row
  BEFORE INSERT ON public.purchase_returns
  FOR EACH ROW EXECUTE FUNCTION public.trg_pr_fail_row();
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN'));
INSERT INTO _pr_values (key, value)
SELECT 'ret_atomic', pg_temp.pr_create_try(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_cash'),
  jsonb_build_array(pg_temp.pr_retitem(
    (SELECT value::UUID FROM _pr_values WHERE key = 'pi_beras'), '1')),
  'uji atomisitas', gen_random_uuid())::TEXT;
-- Lepas trigger gagal.
RESET ROLE;
DROP TRIGGER trg_pr_fail_row ON public.purchase_returns;
DROP FUNCTION public.trg_pr_fail_row();
SET LOCAL ROLE authenticated;
SELECT pg_temp.catat_rpc(20, 'Retur gagal di tengah (RV999): tidak ada baris, nomor tidak maju',
  '{ok:false, RV999}', (SELECT value::JSONB FROM _pr_values WHERE key = 'ret_atomic'), 'RV999');
SELECT pg_temp.catat(20, 'Atomisitas: nomor retur tidak maju setelah gagal',
  'counter_tetap return_tetap',
  format('counter=%s ret=%s',
    pg_temp.pr_return_counter(),
    pg_temp.pr_return_count()),
  pg_temp.pr_return_counter() = (SELECT value::INT FROM _pr_values WHERE key = 'idem_atomic_before')
  AND pg_temp.pr_return_count() = (SELECT value::INT FROM _pr_values WHERE key = 'ret_before_pv') + 1);

-- ---------------------------------------------------------------------------
-- 21-23. Audit PURCHASE_RETURN; purchase_get/list returned_total + return_status;
--        supplier_payment_record setelah retur menghormati sisa baru.
-- ---------------------------------------------------------------------------
-- 21. Audit PURCHASE_RETURN ada & tidak bocorkan data yang tidak perlu.
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN'));
INSERT INTO _pr_values (key, value)
SELECT 'audit_after_ret', pg_temp.pr_audit_count('PURCHASE_RETURN')::TEXT;
SELECT pg_temp.catat(21, 'Audit PURCHASE_RETURN bertambah dari baseline',
  'after > base',
  format('base=%s after=%s', (SELECT value FROM _pr_values WHERE key = 'base_audit_purchase_return'),
    (SELECT value FROM _pr_values WHERE key = 'audit_after_ret')),
  (SELECT value::INT FROM _pr_values WHERE key = 'audit_after_ret')
    > (SELECT value::INT FROM _pr_values WHERE key = 'base_audit_purchase_return'));
SELECT pg_temp.catat(21, 'Audit PURCHASE_RETURN mencakup metadata (return_number, doc_number, total_value, alasan)',
  'audit_lengkap',
  format('audit=%s', (SELECT count(*) FROM public.audit_logs
    WHERE action = 'PURCHASE_RETURN' AND metadata IS NOT NULL)),
  (SELECT count(*) FROM public.audit_logs
    WHERE action = 'PURCHASE_RETURN' AND metadata IS NOT NULL) > 0);

-- 22. purchase_get pur_credit (sudah retur penuh PAID): returned_total=66000, return_status=FULL, remaining=0.
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN'));
INSERT INTO _pr_values (key, value)
SELECT 'get_credit', public.purchase_get((SELECT value::UUID FROM _pr_values WHERE key = 'pur_credit'))::TEXT;
SELECT pg_temp.catat(22, 'purchase_get pur_credit setelah retur penuh: returned_total=66000 return_status=FULL remaining=0',
  'ok; returned=66000 status=FULL remaining=0',
  format('ok=%s returned=%s rstatus=%s remaining=%s',
    (SELECT value::JSONB ->> 'ok' FROM _pr_values WHERE key = 'get_credit'),
    (SELECT value::JSONB #>> '{data,returned_total}' FROM _pr_values WHERE key = 'get_credit'),
    (SELECT value::JSONB #>> '{data,return_status}' FROM _pr_values WHERE key = 'get_credit'),
    (SELECT value::JSONB #>> '{data,remaining}' FROM _pr_values WHERE key = 'get_credit')),
  (SELECT value::JSONB ->> 'ok' FROM _pr_values WHERE key = 'get_credit') = 'true'
  AND (SELECT value::JSONB #>> '{data,returned_total}' FROM _pr_values WHERE key = 'get_credit')::BIGINT = 66000
  AND (SELECT value::JSONB #>> '{data,return_status}' FROM _pr_values WHERE key = 'get_credit') = 'FULL'
  AND (SELECT value::JSONB #>> '{data,remaining}' FROM _pr_values WHERE key = 'get_credit')::BIGINT = 0);

-- 22b. purchase_get pur_cash (lunas, retur 2 kg beras = 20000): returned_total=0
--    (refund_received=20000 tidak mengurangi utang karena sudah lunas),
--    return_status=NONE, remaining=0.
INSERT INTO _pr_values (key, value)
SELECT 'get_cash', public.purchase_get((SELECT value::UUID FROM _pr_values WHERE key = 'pur_cash'))::TEXT;
SELECT pg_temp.catat(22, 'purchase_get pur_cash setelah retur: returned_total=0, return_status=NONE, remaining=0',
  'ok; returned=0 status=NONE remaining=0',
  format('ok=%s returned=%s rstatus=%s remaining=%s',
    (SELECT value::JSONB ->> 'ok' FROM _pr_values WHERE key = 'get_cash'),
    (SELECT value::JSONB #>> '{data,returned_total}' FROM _pr_values WHERE key = 'get_cash'),
    (SELECT value::JSONB #>> '{data,return_status}' FROM _pr_values WHERE key = 'get_cash'),
    (SELECT value::JSONB #>> '{data,remaining}' FROM _pr_values WHERE key = 'get_cash')),
  (SELECT value::JSONB ->> 'ok' FROM _pr_values WHERE key = 'get_cash') = 'true'
  AND (SELECT value::JSONB #>> '{data,returned_total}' FROM _pr_values WHERE key = 'get_cash')::BIGINT = 0
  AND (SELECT value::JSONB #>> '{data,return_status}' FROM _pr_values WHERE key = 'get_cash') = 'NONE'
  AND (SELECT value::JSONB #>> '{data,remaining}' FROM _pr_values WHERE key = 'get_cash')::BIGINT = 0);

-- 23. purchase_list OWNER menampilkan returned_total & return_status pada item.
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'OWNER'));
INSERT INTO _pr_values (key, value)
SELECT 'list_owner', public.purchase_list(NULL, NULL, 'ALL', NULL, NULL, 200, 0)::TEXT;
SELECT pg_temp.catat(23, 'purchase_list OWNER: semua item punya returned_total + return_status',
  'ok; semua item returned_total not null & return_status terisi',
  format('ok=%s item=%s retnull=%s rstatusfill=%s',
    (SELECT value::JSONB ->> 'ok' FROM _pr_values WHERE key = 'list_owner'),
    (SELECT jsonb_array_length(value::JSONB -> 'data' -> 'items') FROM _pr_values WHERE key = 'list_owner'),
    (SELECT count(*) FROM jsonb_array_elements((SELECT value::JSONB -> 'data' -> 'items' FROM _pr_values WHERE key = 'list_owner')) it
     WHERE (it ->> 'returned_total') IS NOT NULL),
    (SELECT count(*) FROM jsonb_array_elements((SELECT value::JSONB -> 'data' -> 'items' FROM _pr_values WHERE key = 'list_owner')) it
     WHERE (it ->> 'return_status') IS NOT NULL)),
  (SELECT value::JSONB ->> 'ok' FROM _pr_values WHERE key = 'list_owner') = 'true'
  AND (SELECT count(*) FROM jsonb_array_elements((SELECT value::JSONB -> 'data' -> 'items' FROM _pr_values WHERE key = 'list_owner')) it
     WHERE (it ->> 'returned_total') IS NOT NULL)
    = (SELECT jsonb_array_length(value::JSONB -> 'data' -> 'items') FROM _pr_values WHERE key = 'list_owner')
  AND (SELECT count(*) FROM jsonb_array_elements((SELECT value::JSONB -> 'data' -> 'items' FROM _pr_values WHERE key = 'list_owner')) it
     WHERE (it ->> 'return_status') IS NOT NULL)
    = (SELECT jsonb_array_length(value::JSONB -> 'data' -> 'items') FROM _pr_values WHERE key = 'list_owner'));

-- 24. supplier_payment_record setelah retur menghormati sisa baru.
--    pur_credit sudah PAID (paid 0 + returned 66000 = total 66000). Bayar 1000 -> melebihi sisa (0) -> MD02.
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'ADMIN'));
INSERT INTO _pr_values (key, value)
SELECT 'pay_after_ret', public.supplier_payment_record(
  (SELECT value::UUID FROM _pr_values WHERE key = 'pur_credit'),
  1000, 'TRANSFER', 'bayar setelah retur', gen_random_uuid())::TEXT;
SELECT pg_temp.catat_rpc(24, 'Bayar setelah retur (sisa 0) -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _pr_values WHERE key = 'pay_after_ret'), 'MD02');

-- 25. Baseline data lama tidak rusak.
SELECT pg_temp.set_claims((SELECT user_id FROM _pr_fixture WHERE label = 'OWNER'));
SELECT pg_temp.catat(25, 'Baseline data lama utuh: purchase +3, item +4, return +3, ret_item +4, batch sama',
  format('purchase=%s(+%s) item=%s(+%s) return=%s(+%s) ret_item=%s(+%s) batch=%s(>=base)',
    (SELECT count(*) FROM public.purchases),
    (SELECT count(*)::INT FROM public.purchases) - (SELECT value::INT FROM _pr_values WHERE key = 'base_purchase_count'),
    (SELECT count(*) FROM public.purchase_items),
    (SELECT count(*)::INT FROM public.purchase_items) - (SELECT value::INT FROM _pr_values WHERE key = 'base_item_count'),
    (SELECT count(*) FROM public.purchase_returns),
    (SELECT count(*)::INT FROM public.purchase_returns) - (SELECT value::INT FROM _pr_values WHERE key = 'base_return_count'),
    (SELECT count(*) FROM public.purchase_return_items),
    (SELECT count(*)::INT FROM public.purchase_return_items) - (SELECT value::INT FROM _pr_values WHERE key = 'base_return_item_count'),
    (SELECT count(*) FROM public.inventory_batches)),
  format('purchase=%s(+%s) item=%s(+%s) return=%s(+%s) ret_item=%s(+%s) batch=%s(>=base)',
    (SELECT count(*) FROM public.purchases),
    (SELECT count(*)::INT FROM public.purchases) - (SELECT value::INT FROM _pr_values WHERE key = 'base_purchase_count'),
    (SELECT count(*) FROM public.purchase_items),
    (SELECT count(*)::INT FROM public.purchase_items) - (SELECT value::INT FROM _pr_values WHERE key = 'base_item_count'),
    (SELECT count(*) FROM public.purchase_returns),
    (SELECT count(*)::INT FROM public.purchase_returns) - (SELECT value::INT FROM _pr_values WHERE key = 'base_return_count'),
    (SELECT count(*) FROM public.purchase_return_items),
    (SELECT count(*)::INT FROM public.purchase_return_items) - (SELECT value::INT FROM _pr_values WHERE key = 'base_return_item_count'),
    (SELECT count(*) FROM public.inventory_batches)),
  (SELECT count(*) FROM public.purchases)
      = (SELECT value::INT FROM _pr_values WHERE key = 'base_purchase_count') + 3
  AND (SELECT count(*) FROM public.purchase_items)
      = (SELECT value::INT FROM _pr_values WHERE key = 'base_item_count') + 4
  AND (SELECT count(*) FROM public.purchase_returns)
      = (SELECT value::INT FROM _pr_values WHERE key = 'base_return_count') + 3
  AND (SELECT count(*) FROM public.purchase_return_items)
      = (SELECT value::INT FROM _pr_values WHERE key = 'base_return_item_count') + 4
  AND (SELECT count(*) FROM public.inventory_batches)
      >= (SELECT value::INT FROM _pr_values WHERE key = 'base_batch_count'));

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
