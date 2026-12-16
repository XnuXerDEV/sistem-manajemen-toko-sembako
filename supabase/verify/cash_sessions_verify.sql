-- ============================================================================
-- supabase/verify/cash_sessions_verify.sql
-- Tahap 7b: verifikasi sesi kas harian, arus kas laci, dan blind count.
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- PIN contoh di file ini adalah PIN uji sekali pakai di dalam transaksi yang
-- di-ROLLBACK, bukan PIN nyata. PIN/hash tidak pernah ditulis ke audit_logs
-- atau hasil RPC (diperiksa khusus di sini).
-- Sesi kas lama di database berisi dinormalkan aman di dalam transaksi uji
-- (OPEN -> COUNTED(0/0/0) -> CLOSED lewat GUC resmi sebagai postgres, dan
-- kredensial fixture dikosongkan) — semuanya pulih saat ROLLBACK akhir.
-- Batas float dan jeda PIN terkunci diuji tanpa menunggu nyata dengan
-- memajukan pin_locked_until sebagai postgres (pola 7a).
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
CREATE TEMP TABLE _cs_fixture (
  label TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _cs_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _cs_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE ON _cs_values TO authenticated;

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
CREATE OR REPLACE FUNCTION pg_temp.cs_attempts(p_user UUID)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE((SELECT pin_failed_attempts FROM public.user_credentials WHERE user_id = p_user), 0)
$$;
CREATE OR REPLACE FUNCTION pg_temp.cs_audit_count(p_action TEXT, p_entity_id TEXT DEFAULT NULL)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.audit_logs
  WHERE action = p_action AND (p_entity_id IS NULL OR entity_id = p_entity_id)
$$;
CREATE OR REPLACE FUNCTION pg_temp.cs_audit_leak(p_sample TEXT)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.audit_logs
  WHERE (COALESCE(old_values::TEXT, '') || COALESCE(new_values::TEXT, '')
      || COALESCE(reason, '') || COALESCE(metadata::TEXT, '')) LIKE '%' || p_sample || '%'
$$;
CREATE OR REPLACE FUNCTION pg_temp.cs_balance(p_session UUID)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT public.fn_cash_session_balance(p_session)
$$;
CREATE OR REPLACE FUNCTION pg_temp.cs_movement_count(p_session UUID)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.cash_movements WHERE cash_session_id = p_session
$$;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.set_claims(UUID, INTEGER) TO authenticated;
CREATE OR REPLACE FUNCTION pg_temp.cs_open_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.cash_sessions WHERE status IN ('OPEN', 'COUNTED')
$$;
CREATE OR REPLACE FUNCTION pg_temp.cs_has_pin(p_user UUID)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT EXISTS (SELECT 1 FROM public.user_credentials WHERE user_id = p_user AND pin_hash IS NOT NULL)
$$;
GRANT EXECUTE ON FUNCTION pg_temp.cs_attempts(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.cs_audit_count(TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.cs_audit_leak(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.cs_balance(UUID) TO authenticated;
CREATE OR REPLACE FUNCTION pg_temp.cs_movement_ok(p_id UUID, p_kind TEXT, p_amount BIGINT, p_category TEXT)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT EXISTS (SELECT 1 FROM public.cash_movements
    WHERE id = p_id AND kind = p_kind AND amount = p_amount
      AND category IS NOT DISTINCT FROM p_category)
$$;
CREATE OR REPLACE FUNCTION pg_temp.cs_fixture_active_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.profiles p
  JOIN _cs_fixture f ON f.user_id = p.user_id
  WHERE f.label IN ('OWNER', 'ADMIN', 'CASHIER') AND p.is_active
$$;
GRANT EXECUTE ON FUNCTION pg_temp.cs_open_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.cs_has_pin(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.cs_movement_ok(UUID, TEXT, BIGINT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.cs_fixture_active_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.cs_movement_count(UUID) TO authenticated;

-- ---------------------------------------------------------------------------
-- Struktur, RLS, ACL, tanpa grant tulis.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(1, 'Tiga tabel kas + partial unique index satu sesi terbuka',
  '3 tabel; uq_cash_sessions_single_open ada', q.aktual, q.ok)
FROM (
  SELECT format('tabel=%s index_partial=%s',
    (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND c.relname IN ('cash_sessions', 'cash_movements', 'cash_counts')),
    (SELECT pg_get_indexdef('public.uq_cash_sessions_single_open'::regclass))) AS aktual,
    (SELECT count(*) = 3 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND c.relname IN ('cash_sessions', 'cash_movements', 'cash_counts'))
    AND pg_get_indexdef('public.uq_cash_sessions_single_open'::regclass) LIKE '%WHERE%'
    AND pg_get_indexdef('public.uq_cash_sessions_single_open'::regclass) LIKE '%OPEN%'
    AND pg_get_indexdef('public.uq_cash_sessions_single_open'::regclass) LIKE '%COUNTED%' AS ok
) q;

SELECT pg_temp.catat(2, 'RLS ENABLE+FORCE ketiga tabel kas',
  'semua true', q.aktual, q.ok)
FROM (
  SELECT format('sessions=%s/%s movements=%s/%s counts=%s/%s',
    (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.cash_sessions'::regclass),
    (SELECT relforcerowsecurity FROM pg_class WHERE oid = 'public.cash_sessions'::regclass),
    (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.cash_movements'::regclass),
    (SELECT relforcerowsecurity FROM pg_class WHERE oid = 'public.cash_movements'::regclass),
    (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.cash_counts'::regclass),
    (SELECT relforcerowsecurity FROM pg_class WHERE oid = 'public.cash_counts'::regclass)) AS aktual,
    (SELECT bool_and(relrowsecurity AND relforcerowsecurity) FROM pg_class
      WHERE oid IN ('public.cash_sessions'::regclass, 'public.cash_movements'::regclass,
                    'public.cash_counts'::regclass)) AS ok
) q;

SELECT pg_temp.catat(3, 'Tanpa hak tulis langsung; SELECT authenticated ada',
  'write=0 select=3', q.aktual, q.ok)
FROM (
  SELECT format('write=%s select=%s',
    (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('cash_sessions', 'cash_movements', 'cash_counts')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE')),
    (SELECT count(DISTINCT table_name) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('cash_sessions', 'cash_movements', 'cash_counts')
        AND g.grantee = 'authenticated' AND g.privilege_type = 'SELECT')) AS aktual,
    NOT EXISTS (SELECT 1 FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('cash_sessions', 'cash_movements', 'cash_counts')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE'))
    AND (SELECT count(DISTINCT table_name) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('cash_sessions', 'cash_movements', 'cash_counts')
        AND g.grantee = 'authenticated' AND g.privilege_type = 'SELECT') = 3 AS ok
) q;

SELECT pg_temp.catat(4, 'ACL: 8 RPC authenticated; 2 fungsi internal tanpa authenticated',
  'rpc=8 internal=2', q.aktual, q.ok)
FROM (
  SELECT format('rpc=%s internal=%s',
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('cash_session_open', 'cash_session_current', 'cash_session_get',
          'cash_session_list', 'cash_expense_record', 'cash_float_add',
          'cash_count_submit', 'cash_session_close')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')),
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('fn_cash_session_balance', 'fn_cash_movement_post')
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE'))) AS aktual,
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('cash_session_open', 'cash_session_current', 'cash_session_get',
          'cash_session_list', 'cash_expense_record', 'cash_float_add',
          'cash_count_submit', 'cash_session_close')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 8
    AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('fn_cash_session_balance', 'fn_cash_movement_post')
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 2 AS ok
) q;

-- ---------------------------------------------------------------------------
-- Fixture pengguna: OWNER/ADMIN/CASHIER dipakai ulang bila sudah ada (sistem
-- hanya mengenal satu OWNER dan satu ADMIN), CASHIER2 tanpa PIN, CASHIER3
-- untuk uji tampil sesi orang lain. Kredensial fixture dikosongkan di dalam
-- transaksi uji agar alur pin_set teruji dari keadaan tanpa PIN.
-- ---------------------------------------------------------------------------
DO $fixtures$
DECLARE
  v_label TEXT;
  v_uid UUID;
  v_role_id UUID;
  v_role TEXT;
BEGIN
  FOREACH v_label IN ARRAY ARRAY['OWNER', 'ADMIN', 'CASHIER', 'CASHIER2', 'CASHIER3'] LOOP
    v_role := CASE WHEN v_label LIKE 'CASHIER%' THEN 'CASHIER' ELSE v_label END;
    IF v_label IN ('OWNER', 'ADMIN', 'CASHIER') THEN
      SELECT user_id INTO v_uid FROM public.profiles
      WHERE role_code = v_role ORDER BY user_id LIMIT 1;
    END IF;
    IF v_uid IS NULL THEN
      v_uid := gen_random_uuid();
      INSERT INTO auth.users (id, email, created_at, updated_at)
      VALUES (v_uid, 'cs7b-' || lower(v_label) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Tahap 7b ' || v_label, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _cs_fixture VALUES (v_label, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

UPDATE public.user_credentials
SET pin_hash = NULL, pin_failed_attempts = 0, pin_locked_until = NULL, pin_updated_at = NULL
WHERE user_id IN (SELECT user_id FROM _cs_fixture);

-- Normalisasi sesi kas lama (DB berisi): tutup lewat jalur GUC resmi sebagai
-- postgres di dalam transaksi uji; OPEN dinormalkan ke hitungan 0/0/0 dulu.
DO $normalize$
DECLARE
  v_s RECORD;
  v_owner UUID := (SELECT user_id FROM _cs_fixture WHERE label = 'OWNER');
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
$normalize$;

INSERT INTO _cs_values (key, value) VALUES ('prefix', 'cs7b-' || replace(gen_random_uuid()::TEXT, '-', ''));

-- Sesi kasir fixture untuk kasir utama (device session, bukan cash session).
-- Sesi kasir ACTIVE lama di DB berisi dicabut dulu di dalam transaksi uji.
UPDATE public.cashier_session_guard SET active_session_id = NULL WHERE id = true;
UPDATE public.cashier_sessions
SET status = 'REVOKED', ended_at = clock_timestamp(), revocation_reason = 'verifier 7b'
WHERE status = 'ACTIVE';
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
DO $cashier_fixture$
DECLARE
  v_open JSONB;
BEGIN
  v_open := public.cashier_session_open(
    'cs7b-device-' || substr(gen_random_uuid()::TEXT, 1, 8), 'Verify 7b', 'ua', 'sql');
  IF v_open->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture sesi kasir gagal: %', v_open;
  END IF;
  INSERT INTO _cs_values (key, value) VALUES
    ('k_cashier_session', v_open #>> '{data,session_id}'),
    ('k_epoch', v_open #>> '{data,epoch}');
END;
$cashier_fixture$;

-- PIN fixture lewat pin_set dengan login password terbaru (pola 7a).
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'), 0);
INSERT INTO _cs_values (key, value)
SELECT 'pin_owner', j::TEXT FROM (SELECT public.pin_set('684210', NULL) AS j) q;
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'ADMIN'), 0);
INSERT INTO _cs_values (key, value)
SELECT 'pin_admin', j::TEXT FROM (SELECT public.pin_set('572936', NULL) AS j) q;
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'), 0);
INSERT INTO _cs_values (key, value)
SELECT 'pin_cashier', j::TEXT FROM (SELECT public.pin_set('915374', NULL) AS j) q;
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER3'), 0);
INSERT INTO _cs_values (key, value)
SELECT 'pin_cashier3', j::TEXT FROM (SELECT public.pin_set('864207', NULL) AS j) q;

INSERT INTO _cs_values (key, value)
SELECT 'base_cash_difference_audits', pg_temp.cs_audit_count('CASH_DIFFERENCE')::TEXT;

SELECT pg_temp.catat(5, 'Fixture: 3 peran aktif, PIN terpasang, tanpa sesi terbuka tersisa',
  'aktif=3 pin=4 terbuka=0', q.aktual, q.ok)
FROM (
  SELECT format('aktif=%s pin=%s terbuka=%s',
    pg_temp.cs_fixture_active_count(),
    (SELECT count(*) FROM _cs_fixture f
      WHERE f.label IN ('OWNER', 'ADMIN', 'CASHIER', 'CASHIER3')
        AND pg_temp.cs_has_pin(f.user_id)),
    pg_temp.cs_open_count()) AS aktual,
    pg_temp.cs_fixture_active_count() = 3
    AND (SELECT count(*) FROM _cs_fixture f
      WHERE f.label IN ('OWNER', 'ADMIN', 'CASHIER', 'CASHIER3')
        AND pg_temp.cs_has_pin(f.user_id)) = 4
    AND pg_temp.cs_open_count() = 0 AS ok
) q;

-- ---------------------------------------------------------------------------
-- Buka sesi: tanpa sesi kasir, epoch salah, PIN salah, belum punya PIN, kunci.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_no_cashier_session', public.cash_session_open(
  '915374', 1000, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(6, 'Kasir buka tanpa p_cashier_session_id ditolak',
  '{ok:false, MD02}', q.aktual, q.ok)
FROM (
  SELECT (SELECT value FROM _cs_values WHERE key = 'r_no_cashier_session') AS aktual,
    (SELECT value::JSONB ->> 'code' FROM _cs_values WHERE key = 'r_no_cashier_session') IN ('MD02', 'SES02', 'ARG01') AS ok
) q;

INSERT INTO _cs_values (key, value)
SELECT 'r_stale_epoch', public.cash_session_open(
  '915374', 1000, gen_random_uuid(),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch') + 999)::TEXT;
SELECT pg_temp.catat_rpc(7, 'Kasir buka dengan epoch usang ditolak SES02',
  '{ok:false, SES02}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_stale_epoch'), 'SES02');

INSERT INTO _cs_values (key, value)
SELECT 'att_before_wrong1', pg_temp.cs_attempts(
  (SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'))::TEXT;
INSERT INTO _cs_values (key, value)
SELECT 'r_wrong_pin1', public.cash_session_open(
  '909090', 1000, gen_random_uuid(),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(8, 'Buka dengan PIN salah -> MD02 PIN salah; penghitung naik tersimpan',
  '{ok:false, MD02} attempts+1', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_wrong_pin1'), 'MD02')
;
INSERT INTO _cs_values (key, value)
SELECT 'att_after_wrong1', pg_temp.cs_attempts(
  (SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'))::TEXT;
SELECT pg_temp.catat(9, 'Penghitung PIN kasir naik tersimpan setelah buka gagal',
  'attempts = before+1',
  format('before=%s after=%s',
    (SELECT value FROM _cs_values WHERE key = 'att_before_wrong1'),
    (SELECT value FROM _cs_values WHERE key = 'att_after_wrong1')),
  (SELECT value::INT FROM _cs_values WHERE key = 'att_after_wrong1')
    = (SELECT value::INT FROM _cs_values WHERE key = 'att_before_wrong1') + 1
  AND (SELECT value::JSONB #>> '{message}' FROM _cs_values WHERE key = 'r_wrong_pin1') = 'PIN salah.');

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER2'));
INSERT INTO _cs_values (key, value)
SELECT 'r_no_pin', public.cash_session_open(
  '909090', 1000, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(10, 'Buka tanpa PIN terdaftar -> MD02 Buat PIN terlebih dahulu',
  'message=Buat PIN terlebih dahulu.',
  (SELECT value::JSONB #>> '{message}' FROM _cs_values WHERE key = 'r_no_pin'),
  (SELECT value::JSONB ->> 'code' FROM _cs_values WHERE key = 'r_no_pin') = 'MD02'
  AND (SELECT value::JSONB #>> '{message}' FROM _cs_values WHERE key = 'r_no_pin') = 'Buat PIN terlebih dahulu.');

-- Tiga kegagalan lagi (total 4) -> jeda 15 detik terkunci (pola 7a).
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
DO $lock_setup$
DECLARE
  v_i INTEGER;
BEGIN
  FOR v_i IN 1..3 LOOP
    PERFORM public.cash_session_open(
      '909090', 1000, gen_random_uuid(),
      (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
      (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch'));
  END LOOP;
END;
$lock_setup$;
INSERT INTO _cs_values (key, value)
SELECT 'r_locked', public.cash_session_open(
  '915374', 1000, gen_random_uuid(),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(11, 'PIN benar selama terkunci ditolak MD02 PIN terkunci',
  'message LIKE PIN terkunci.%',
  (SELECT value::JSONB #>> '{message}' FROM _cs_values WHERE key = 'r_locked'),
  (SELECT value::JSONB ->> 'code' FROM _cs_values WHERE key = 'r_locked') = 'MD02'
  AND (SELECT value::JSONB #>> '{message}' FROM _cs_values WHERE key = 'r_locked') LIKE 'PIN terkunci.%');

RESET ROLE;
UPDATE public.user_credentials
SET pin_locked_until = clock_timestamp() - interval '1 second'
WHERE user_id = (SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER');
SET LOCAL ROLE authenticated;

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_float_too_big', public.cash_session_open(
  '684210', 100000001, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(12, 'Float awal melebihi batas 100000000 -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_float_too_big'), 'MD02');

-- Buka sah oleh kasir dengan float 100000.
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value) VALUES ('k_open1', gen_random_uuid()::TEXT);
INSERT INTO _cs_values (key, value)
SELECT 'r_open1', public.cash_session_open(
  '915374', 100000, (SELECT value::UUID FROM _cs_values WHERE key = 'k_open1'),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _cs_values (key, value)
SELECT 's1', value::JSONB #>> '{data,cash_session_id}'
FROM (SELECT value::JSONB AS value FROM _cs_values WHERE key = 'r_open1') x;
SELECT pg_temp.catat(13, 'Kasir buka sesi dengan float 100000; tanpa kunci saldo',
  'ok=true; data tanpa balance/expected/counted/difference',
  (SELECT value FROM _cs_values WHERE key = 'r_open1'),
  (SELECT value::JSONB ->> 'ok' FROM _cs_values WHERE key = 'r_open1') = 'true'
  AND NOT ((SELECT value::JSONB -> 'data' FROM _cs_values WHERE key = 'r_open1')
        ?| ARRAY['balance', 'expected_amount', 'counted_amount', 'difference', 'total_amount']));

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_open_second', public.cash_session_open(
  '684210', 0, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(14, 'Buka kedua saat sesi terbuka -> CSH01 berisi id sesi terbuka tanpa saldo',
  'CSH01; error.cash_session_id=s1',
  (SELECT value FROM _cs_values WHERE key = 'r_open_second'),
  (SELECT value::JSONB ->> 'code' FROM _cs_values WHERE key = 'r_open_second') = 'CSH01'
  AND COALESCE((SELECT value::JSONB #>> '{error,cash_session_id}' FROM _cs_values WHERE key = 'r_open_second'),
               (SELECT value::JSONB #>> '{data,cash_session_id}' FROM _cs_values WHERE key = 'r_open_second'))
      = (SELECT value FROM _cs_values WHERE key = 's1')
  AND (SELECT value::JSONB #>> '{error,message}' FROM _cs_values WHERE key = 'r_open_second') = 'Sesi kas masih terbuka.');

-- ---------------------------------------------------------------------------
-- Blind count selama OPEN: current/get untuk kasir, admin, owner.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_current_open', public.cash_session_current()::TEXT;
SELECT pg_temp.catat(15, 'current (kasir) OPEN tanpa kunci saldo/total/expected',
  'session ada; movement_count=1; tanpa expected/counted/difference/balance',
  (SELECT value FROM _cs_values WHERE key = 'r_current_open'),
  (SELECT value::JSONB ->> 'ok' FROM _cs_values WHERE key = 'r_current_open') = 'true'
  AND (SELECT value::JSONB #>> '{data,session,cash_session_id}' FROM _cs_values WHERE key = 'r_current_open')
      = (SELECT value FROM _cs_values WHERE key = 's1')
  AND (SELECT value::JSONB #>> '{data,session,movement_count}' FROM _cs_values WHERE key = 'r_current_open') = '1'
  AND NOT ((SELECT value::JSONB FROM _cs_values WHERE key = 'r_current_open')::TEXT
        ~ '"(balance|expected_amount|counted_amount|difference|total_amount)"'));

INSERT INTO _cs_values (key, value)
SELECT 'r_get_open_cashier', public.cash_session_get(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'))::TEXT;
SELECT pg_temp.catat(16, 'get (kasir) OPEN: daftar pergerakan ada, tanpa saldo/expected',
  'movements[0]=OPENING_FLOAT 100000; tanpa kunci hasil',
  (SELECT value FROM _cs_values WHERE key = 'r_get_open_cashier'),
  (SELECT value::JSONB #>> '{data,movements,0,kind}' FROM _cs_values WHERE key = 'r_get_open_cashier') = 'OPENING_FLOAT'
  AND (SELECT value::JSONB #>> '{data,movements,0,amount}' FROM _cs_values WHERE key = 'r_get_open_cashier') = '100000'
  AND NOT ((SELECT value::JSONB -> 'data' FROM _cs_values WHERE key = 'r_get_open_cashier')
        ?| ARRAY['balance', 'expected_amount', 'counted_amount', 'difference', 'total_amount']));

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'ADMIN'));
INSERT INTO _cs_values (key, value)
SELECT 'r_get_open_admin', public.cash_session_get(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'))::TEXT;
SELECT pg_temp.catat(17, 'get (admin) OPEN blind: tanpa expected/counted/difference',
  'tanpa kunci hasil',
  (SELECT value FROM _cs_values WHERE key = 'r_get_open_admin'),
  (SELECT value::JSONB ->> 'ok' FROM _cs_values WHERE key = 'r_get_open_admin') = 'true'
  AND NOT ((SELECT value::JSONB -> 'data' FROM _cs_values WHERE key = 'r_get_open_admin')
        ?| ARRAY['expected_amount', 'counted_amount', 'difference', 'balance']));

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_get_open_owner', public.cash_session_get(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'))::TEXT;
SELECT pg_temp.catat(18, 'get (owner) OPEN blind: tanpa expected/counted/difference',
  'tanpa kunci hasil',
  (SELECT value FROM _cs_values WHERE key = 'r_get_open_owner'),
  (SELECT value::JSONB ->> 'ok' FROM _cs_values WHERE key = 'r_get_open_owner') = 'true'
  AND NOT ((SELECT value::JSONB -> 'data' FROM _cs_values WHERE key = 'r_get_open_owner')
        ?| ARRAY['expected_amount', 'counted_amount', 'difference', 'balance']));

-- ---------------------------------------------------------------------------
-- Pengeluaran laci: persetujuan kasir (APR01/APR04/sah/APR02), owner tanpa
-- approval, CSH02 melebihi saldo.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_exp_no_approval', public.cash_expense_record(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 10000, 'OPERASIONAL',
  'Beli plastik kresek', NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(19, 'Pengeluaran kasir tanpa approval -> APR01',
  '{ok:false, APR01}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_exp_no_approval'), 'APR01');

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value)
SELECT 'appr_bad_amount', value::JSONB #>> '{data,approval_id}'
FROM (SELECT public.approval_grant(
  (SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'), '684210', 'CASH_EXPENSE',
  jsonb_build_object('op', 'CASH_EXPENSE',
    'cash_session_id', (SELECT value::UUID FROM _cs_values WHERE key = 's1'),
    'category', 'OPERASIONAL', 'note_hash', md5('Beli plastik kresek')),
  9999, NULL) AS value) x;
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_exp_bad_amount', public.cash_expense_record(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 10000, 'OPERASIONAL',
  'Beli plastik kresek', (SELECT value::UUID FROM _cs_values WHERE key = 'appr_bad_amount'),
  gen_random_uuid(),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(20, 'Approval nominal beda pada pengeluaran kasir -> APR04',
  '{ok:false, APR04}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_exp_bad_amount'), 'APR04');

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value)
SELECT 'appr_bad_subject', value::JSONB #>> '{data,approval_id}'
FROM (SELECT public.approval_grant(
  (SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'), '684210', 'CASH_EXPENSE',
  jsonb_build_object('op', 'CASH_EXPENSE',
    'cash_session_id', (SELECT value::UUID FROM _cs_values WHERE key = 's1'),
    'category', 'OPERASIONAL', 'note_hash', md5('Beli plastik kresek')),
  10000, NULL) AS value) x;
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_exp_bad_subject', public.cash_expense_record(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 10000, 'BELANJA_KECIL',
  'Beli plastik kresek', (SELECT value::UUID FROM _cs_values WHERE key = 'appr_bad_subject'),
  gen_random_uuid(),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(21, 'Approval subjek beda pada pengeluaran kasir -> APR04',
  '{ok:false, APR04}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_exp_bad_subject'), 'APR04');

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value)
SELECT 'appr_exp_ok', value::JSONB #>> '{data,approval_id}'
FROM (SELECT public.approval_grant(
  (SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'), '684210', 'CASH_EXPENSE',
  jsonb_build_object('op', 'CASH_EXPENSE',
    'cash_session_id', (SELECT value::UUID FROM _cs_values WHERE key = 's1'),
    'category', 'OPERASIONAL', 'note_hash', md5('Beli plastik kresek')),
  10000, NULL) AS value) x;
INSERT INTO _cs_values (key, value) VALUES ('k_exp1', gen_random_uuid()::TEXT);
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_exp_ok', public.cash_expense_record(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 10000, 'OPERASIONAL',
  'Beli plastik kresek', (SELECT value::UUID FROM _cs_values WHERE key = 'appr_exp_ok'),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_exp1'),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _cs_values (key, value)
SELECT 'exp1_movement', value::JSONB #>> '{data,movement_id}'
FROM (SELECT value::JSONB AS value FROM _cs_values WHERE key = 'r_exp_ok') x;
SELECT pg_temp.catat(22, 'Pengeluaran kasir dengan approval sah sukses',
  'ok=true; movement EXPENSE 10000 OPERASIONAL tersimpan',
  (SELECT value FROM _cs_values WHERE key = 'r_exp_ok'),
  (SELECT value::JSONB ->> 'ok' FROM _cs_values WHERE key = 'r_exp_ok') = 'true'
  AND pg_temp.cs_movement_ok((SELECT value::UUID FROM _cs_values WHERE key = 'exp1_movement'),
        'EXPENSE', 10000, 'OPERASIONAL'));

INSERT INTO _cs_values (key, value)
SELECT 'r_exp_reuse', public.cash_expense_record(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 3000, 'OPERASIONAL',
  'Beli es batu', (SELECT value::UUID FROM _cs_values WHERE key = 'appr_exp_ok'),
  gen_random_uuid(),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(23, 'Approval dipakai ulang -> APR02',
  '{ok:false, APR02}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_exp_reuse'), 'APR02');

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_exp_owner', public.cash_expense_record(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 5000, 'LAINNYA',
  'Bayar parkir toko', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(24, 'Pengeluaran OWNER tanpa approval sukses',
  '{ok:true}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_exp_owner'));

INSERT INTO _cs_values (key, value)
SELECT 'r_exp_over', public.cash_expense_record(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 85001, 'OPERASIONAL',
  'Belanja melebihi laci', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(25, 'Pengeluaran melebihi saldo -> CSH02 tanpa angka saldo',
  'CSH02 message=Saldo kas laci tidak cukup.',
  (SELECT value FROM _cs_values WHERE key = 'r_exp_over'),
  (SELECT value::JSONB ->> 'code' FROM _cs_values WHERE key = 'r_exp_over') = 'CSH02'
  AND (SELECT value::JSONB #>> '{message}' FROM _cs_values WHERE key = 'r_exp_over') = 'Saldo kas laci tidak cukup.'
  AND pg_temp.cs_balance((SELECT value::UUID FROM _cs_values WHERE key = 's1')) = 85000);

-- ---------------------------------------------------------------------------
-- Tambah modal: selalu wajib approval CASH_SESSION (semua peran).
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_float_cashier_no_appr', public.cash_float_add(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 2000, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(26, 'Float add kasir tanpa approval -> APR01',
  '{ok:false, APR01}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_float_cashier_no_appr'), 'APR01');

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_float_owner_no_appr', public.cash_float_add(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 20000, NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(27, 'Float add OWNER tanpa approval -> APR01 (selalu wajib)',
  '{ok:false, APR01}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_float_owner_no_appr'), 'APR01');

INSERT INTO _cs_values (key, value)
SELECT 'appr_float_bad', value::JSONB #>> '{data,approval_id}'
FROM (SELECT public.approval_grant(
  (SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'), '684210', 'CASH_SESSION',
  jsonb_build_object('op', 'FLOAT_ADDITION',
    'cash_session_id', (SELECT value::UUID FROM _cs_values WHERE key = 's1')),
  1, NULL) AS value) x;
INSERT INTO _cs_values (key, value)
SELECT 'r_float_bad_amount', public.cash_float_add(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 20000,
  (SELECT value::UUID FROM _cs_values WHERE key = 'appr_float_bad'),
  gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(28, 'Float add approval nominal beda -> APR04',
  '{ok:false, APR04}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_float_bad_amount'), 'APR04');

INSERT INTO _cs_values (key, value)
SELECT 'appr_float_owner', value::JSONB #>> '{data,approval_id}'
FROM (SELECT public.approval_grant(
  (SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'), '684210', 'CASH_SESSION',
  jsonb_build_object('op', 'FLOAT_ADDITION',
    'cash_session_id', (SELECT value::UUID FROM _cs_values WHERE key = 's1')),
  20000, NULL) AS value) x;
INSERT INTO _cs_values (key, value)
SELECT 'r_float_owner_ok', public.cash_float_add(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 20000,
  (SELECT value::UUID FROM _cs_values WHERE key = 'appr_float_owner'),
  gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(29, 'Float add OWNER dengan approval sah -> ok',
  '{ok:true}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_float_owner_ok'));

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value)
SELECT 'appr_float_cashier', value::JSONB #>> '{data,approval_id}'
FROM (SELECT public.approval_grant(
  (SELECT user_id FROM _cs_fixture WHERE label = 'ADMIN'), '572936', 'CASH_SESSION',
  jsonb_build_object('op', 'FLOAT_ADDITION',
    'cash_session_id', (SELECT value::UUID FROM _cs_values WHERE key = 's1')),
  5000, NULL) AS value) x;
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_float_cashier_ok', public.cash_float_add(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 5000,
  (SELECT value::UUID FROM _cs_values WHERE key = 'appr_float_cashier'),
  gen_random_uuid(),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(30, 'Float add kasir dengan approval sah -> ok',
  '{ok:true}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_float_cashier_ok'));

SELECT pg_temp.catat(31, 'Saldo = float - pengeluaran + tambah modal',
  '100000-10000-5000+20000+5000=110000',
  pg_temp.cs_balance((SELECT value::UUID FROM _cs_values WHERE key = 's1'))::TEXT,
  pg_temp.cs_balance((SELECT value::UUID FROM _cs_values WHERE key = 's1')) = 110000);

-- Idempotensi replay pengeluaran kasir (approval sudah terpakai, replay aman).
INSERT INTO _cs_values (key, value)
SELECT 'mov_count_before_replay',
  pg_temp.cs_movement_count((SELECT value::UUID FROM _cs_values WHERE key = 's1'))::TEXT;
INSERT INTO _cs_values (key, value)
SELECT 'r_exp_replay', public.cash_expense_record(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 10000, 'OPERASIONAL',
  'Beli plastik kresek', (SELECT value::UUID FROM _cs_values WHERE key = 'appr_exp_ok'),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_exp1'),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(32, 'Replay idempoten pengeluaran: hasil sama, tanpa movement ganda',
  'movement_id sama; jumlah movement tetap',
  (SELECT value FROM _cs_values WHERE key = 'r_exp_replay'),
  (SELECT value::JSONB #>> '{data,movement_id}' FROM _cs_values WHERE key = 'r_exp_replay')
      = (SELECT value FROM _cs_values WHERE key = 'exp1_movement')
  AND pg_temp.cs_movement_count((SELECT value::UUID FROM _cs_values WHERE key = 's1'))
      = (SELECT value::INT FROM _cs_values WHERE key = 'mov_count_before_replay'));

INSERT INTO _cs_values (key, value)
SELECT 'r_exp_idem_conflict', public.cash_expense_record(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 1234, 'OPERASIONAL',
  'Beli plastik kresek', (SELECT value::UUID FROM _cs_values WHERE key = 'appr_exp_ok'),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_exp1'),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(33, 'Key sama payload beda -> IDE01 (kontrak helper existing)',
  '{ok:false, IDE01}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_exp_idem_conflict'), 'IDE01');

-- ---------------------------------------------------------------------------
-- Blind count langkah 1: denominasi cocok, close sebelum hitung, hitung sah.
-- ---------------------------------------------------------------------------
INSERT INTO _cs_values (key, value)
SELECT 'r_count_bad_denom', public.cash_count_submit(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 99999,
  '{"100000":1}'::JSONB, gen_random_uuid(),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(34, 'Denominasi tidak sama dengan hitungan -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_count_bad_denom'), 'MD02');

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_close_open', public.cash_session_close(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), '684210', NULL,
  gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(35, 'Tutup sebelum hitung -> CSH05',
  '{ok:false, CSH05}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_close_open'), 'CSH05');

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_count_no_session', public.cash_count_submit(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 110000, NULL,
  gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(36, 'Hitung kasir tanpa sesi kasir ditolak',
  '{ok:false, MD02}', (SELECT value FROM _cs_values WHERE key = 'r_count_no_session'),
  (SELECT value::JSONB ->> 'code' FROM _cs_values WHERE key = 'r_count_no_session') IN ('MD02', 'SES02'));

INSERT INTO _cs_values (key, value)
SELECT 'r_count_stale', public.cash_count_submit(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 110000, NULL,
  gen_random_uuid(),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch') + 999)::TEXT;
SELECT pg_temp.catat_rpc(37, 'Hitung kasir epoch usang -> SES02',
  '{ok:false, SES02}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_count_stale'), 'SES02');

INSERT INTO _cs_values (key, value) VALUES ('k_count1', gen_random_uuid()::TEXT);
INSERT INTO _cs_values (key, value)
SELECT 'r_count_ok', public.cash_count_submit(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 109000,
  '{"100000":1,"5000":1,"2000":2}'::JSONB,
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_count1'),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(38, 'Hitung terkunci: expected 110000, selisih -1000, needs_reason',
  'expected=110000 diff=-1000 needs_reason=true counted_by=kasir',
  (SELECT value FROM _cs_values WHERE key = 'r_count_ok'),
  (SELECT value::JSONB #>> '{data,expected_amount}' FROM _cs_values WHERE key = 'r_count_ok') = '110000'
  AND (SELECT value::JSONB #>> '{data,counted_amount}' FROM _cs_values WHERE key = 'r_count_ok') = '109000'
  AND (SELECT value::JSONB #>> '{data,difference}' FROM _cs_values WHERE key = 'r_count_ok') = '-1000'
  AND (SELECT value::JSONB #>> '{data,needs_reason}' FROM _cs_values WHERE key = 'r_count_ok') = 'true'
  AND (SELECT value::JSONB #>> '{data,counted_by}' FROM _cs_values WHERE key = 'r_count_ok')
      = (SELECT user_id::TEXT FROM _cs_fixture WHERE label = 'CASHIER'));

INSERT INTO _cs_values (key, value)
SELECT 'r_get_counted', public.cash_session_get(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'))::TEXT;
SELECT pg_temp.catat(39, 'Sesudah COUNTED get menampilkan expected/counted/difference',
  'expected=110000 counted=109000 diff=-1000',
  (SELECT value FROM _cs_values WHERE key = 'r_get_counted'),
  (SELECT value::JSONB #>> '{data,expected_amount}' FROM _cs_values WHERE key = 'r_get_counted') = '110000'
  AND (SELECT value::JSONB #>> '{data,counted_amount}' FROM _cs_values WHERE key = 'r_get_counted') = '109000'
  AND (SELECT value::JSONB #>> '{data,difference}' FROM _cs_values WHERE key = 'r_get_counted') = '-1000');

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_count_twice', public.cash_count_submit(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 110000, NULL,
  gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(40, 'Hitungan kedua -> CSH04',
  '{ok:false, CSH04}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_count_twice'), 'CSH04');

INSERT INTO _cs_values (key, value)
SELECT 'r_exp_after_count', public.cash_expense_record(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 1000, 'OPERASIONAL',
  'Belanja setelah hitung', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(41, 'Pergerakan sesudah COUNTED -> CSH03',
  '{ok:false, CSH03}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_exp_after_count'), 'CSH03');

INSERT INTO _cs_values (key, value)
SELECT 'appr_float_counted', value::JSONB #>> '{data,approval_id}'
FROM (SELECT public.approval_grant(
  (SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'), '684210', 'CASH_SESSION',
  jsonb_build_object('op', 'FLOAT_ADDITION',
    'cash_session_id', (SELECT value::UUID FROM _cs_values WHERE key = 's1')),
  1000, NULL) AS value) x;
INSERT INTO _cs_values (key, value)
SELECT 'r_float_after_count', public.cash_float_add(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), 1000,
  (SELECT value::UUID FROM _cs_values WHERE key = 'appr_float_counted'),
  gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(42, 'Float add sesudah COUNTED -> CSH03',
  '{ok:false, CSH03}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_float_after_count'), 'CSH03');

-- ---------------------------------------------------------------------------
-- Blind count langkah 2: tutup (alasan selisih, PIN salah tersimpan, audit).
-- ---------------------------------------------------------------------------
INSERT INTO _cs_values (key, value)
SELECT 'r_close_no_reason', public.cash_session_close(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), '684210', NULL,
  gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(43, 'Selisih tanpa alasan -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_close_no_reason'), 'MD02');

INSERT INTO _cs_values (key, value)
SELECT 'att_owner_before', pg_temp.cs_attempts(
  (SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'))::TEXT;
INSERT INTO _cs_values (key, value)
SELECT 'r_close_wrong_pin', public.cash_session_close(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), '909090',
  'Selisih kurang seribu', gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(44, 'Tutup PIN salah -> MD02; penghitung owner naik tersimpan',
  'MD02 PIN salah.; attempts=before+1',
  (SELECT value FROM _cs_values WHERE key = 'r_close_wrong_pin'),
  (SELECT value::JSONB #>> '{message}' FROM _cs_values WHERE key = 'r_close_wrong_pin') = 'PIN salah.'
  AND pg_temp.cs_attempts((SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'))
      = (SELECT value::INT FROM _cs_values WHERE key = 'att_owner_before') + 1);

INSERT INTO _cs_values (key, value) VALUES ('k_close1', gen_random_uuid()::TEXT);
INSERT INTO _cs_values (key, value)
SELECT 'r_close_ok', public.cash_session_close(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'), '684210',
  'Selisih kurang seribu',
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_close1'), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(45, 'Tutup dengan alasan selisih -> ok CLOSED',
  '{ok:true, CLOSED}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_close_ok'));

SELECT pg_temp.catat(46, 'Audit CASH_DIFFERENCE bertambah tepat satu untuk sesi ini',
  'baseline+1',
  format('baseline=%s now=%s',
    (SELECT value FROM _cs_values WHERE key = 'base_cash_difference_audits'),
    pg_temp.cs_audit_count('CASH_DIFFERENCE', (SELECT value FROM _cs_values WHERE key = 's1'))),
  pg_temp.cs_audit_count('CASH_DIFFERENCE')
      = (SELECT value::INT FROM _cs_values WHERE key = 'base_cash_difference_audits') + 1);

-- ---------------------------------------------------------------------------
-- Visibilitas get sesudah CLOSED; daftar hanya OWNER/ADMIN.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER3'));
INSERT INTO _cs_values (key, value)
SELECT 'r_get_closed_other', public.cash_session_get(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'))::TEXT;
SELECT pg_temp.catat_rpc(47, 'Kasir lain melihat sesi tertutup orang -> AUTH2',
  '{ok:false, AUTH2}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_get_closed_other'), 'AUTH2');

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_get_closed_own', public.cash_session_get(
  (SELECT value::UUID FROM _cs_values WHERE key = 's1'))::TEXT;
SELECT pg_temp.catat(48, 'Kasir pembuka melihat sesi tertutup miliknya terakhir',
  'ok=true diff=-1000',
  (SELECT value FROM _cs_values WHERE key = 'r_get_closed_own'),
  (SELECT value::JSONB ->> 'ok' FROM _cs_values WHERE key = 'r_get_closed_own') = 'true'
  AND (SELECT value::JSONB #>> '{data,difference}' FROM _cs_values WHERE key = 'r_get_closed_own') = '-1000');

INSERT INTO _cs_values (key, value)
SELECT 'r_list_cashier', public.cash_session_list(50, 0, NULL)::TEXT;
SELECT pg_temp.catat_rpc(49, 'Daftar sesi sebagai kasir -> AUTH2',
  '{ok:false, AUTH2}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_list_cashier'), 'AUTH2');

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'ADMIN'));
INSERT INTO _cs_values (key, value)
SELECT 'r_list_admin', public.cash_session_list(50, 0, 'CLOSED')::TEXT;
SELECT pg_temp.catat(50, 'Daftar admin memuat sesi CLOSED dengan hasil lengkap',
  'ada s1 diff=-1000',
  (SELECT value FROM _cs_values WHERE key = 'r_list_admin'),
  EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB #> '{data,items}' FROM _cs_values WHERE key = 'r_list_admin')) item
    WHERE item ->> 'cash_session_id' = (SELECT value FROM _cs_values WHERE key = 's1')
      AND item ->> 'difference' = '-1000'));

-- ---------------------------------------------------------------------------
-- Append-only dan guard kolom hasil.
-- ---------------------------------------------------------------------------
RESET ROLE;
DO $append_only$
DECLARE
  v_ok BOOLEAN := true;
BEGIN
  BEGIN
    UPDATE public.cash_movements SET amount = 1
    WHERE cash_session_id = (SELECT value::UUID FROM _cs_values WHERE key = 's1');
    v_ok := false;
  EXCEPTION WHEN others THEN NULL;
  END;
  BEGIN
    DELETE FROM public.cash_movements
    WHERE cash_session_id = (SELECT value::UUID FROM _cs_values WHERE key = 's1');
    v_ok := false;
  EXCEPTION WHEN others THEN NULL;
  END;
  BEGIN
    UPDATE public.cash_counts SET counted_amount = 1
    WHERE cash_session_id = (SELECT value::UUID FROM _cs_values WHERE key = 's1');
    v_ok := false;
  EXCEPTION WHEN others THEN NULL;
  END;
  BEGIN
    DELETE FROM public.cash_counts
    WHERE cash_session_id = (SELECT value::UUID FROM _cs_values WHERE key = 's1');
    v_ok := false;
  EXCEPTION WHEN others THEN NULL;
  END;
  PERFORM pg_temp.catat(51, 'Movement & hitungan append-only (UPDATE/DELETE ditolak)',
    'semua ditolak guard', v_ok, v_ok);
END;
$append_only$;

DO $guard_check$
DECLARE
  v_ok BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.cash_sessions SET counted_amount = 1
    WHERE id = (SELECT value::UUID FROM _cs_values WHERE key = 's1');
  EXCEPTION WHEN others THEN v_ok := true;
  END;
  PERFORM pg_temp.catat(52, 'UPDATE kolom hasil sesi langsung tanpa GUC ditolak guard',
    'ditolak', v_ok, v_ok);
END;
$guard_check$;

SET LOCAL ROLE authenticated;

-- ---------------------------------------------------------------------------
-- Sesi kedua: kasir tanpa sesi kasir ditolak; selisih 0 tanpa audit selisih.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_open2', public.cash_session_open(
  '684210', 0, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _cs_values (key, value)
SELECT 's2', value::JSONB #>> '{data,cash_session_id}'
FROM (SELECT value::JSONB AS value FROM _cs_values WHERE key = 'r_open2') x;
SELECT pg_temp.catat_rpc(53, 'Sesudah CLOSED sesi baru bisa dibuka (float 0)',
  '{ok:true}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_open2'));

INSERT INTO _cs_values (key, value)
SELECT 'appr_exp_no_session', value::JSONB #>> '{data,approval_id}'
FROM (SELECT public.approval_grant(
  (SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'), '684210', 'CASH_EXPENSE',
  jsonb_build_object('op', 'CASH_EXPENSE',
    'cash_session_id', (SELECT value::UUID FROM _cs_values WHERE key = 's2'),
    'category', 'OPERASIONAL', 'note_hash', md5('Beli lakban')),
  1000, NULL) AS value) x;
SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'CASHIER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_exp_no_cashier_session', public.cash_expense_record(
  (SELECT value::UUID FROM _cs_values WHERE key = 's2'), 1000, 'OPERASIONAL',
  'Beli lakban', (SELECT value::UUID FROM _cs_values WHERE key = 'appr_exp_no_session'),
  gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(54, 'Pengeluaran kasir tanpa sesi kasir ditolak',
  '{ok:false, MD02}', (SELECT value FROM _cs_values WHERE key = 'r_exp_no_cashier_session'),
  (SELECT value::JSONB ->> 'code' FROM _cs_values WHERE key = 'r_exp_no_cashier_session') IN ('MD02', 'SES02'));

INSERT INTO _cs_values (key, value)
SELECT 'r_exp_stale_epoch', public.cash_expense_record(
  (SELECT value::UUID FROM _cs_values WHERE key = 's2'), 1000, 'OPERASIONAL',
  'Beli lakban', (SELECT value::UUID FROM _cs_values WHERE key = 'appr_exp_no_session'),
  gen_random_uuid(),
  (SELECT value::UUID FROM _cs_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _cs_values WHERE key = 'k_epoch') + 999)::TEXT;
SELECT pg_temp.catat_rpc(55, 'Pengeluaran kasir epoch usang -> SES02',
  '{ok:false, SES02}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_exp_stale_epoch'), 'SES02');

SELECT pg_temp.set_claims((SELECT user_id FROM _cs_fixture WHERE label = 'OWNER'));
INSERT INTO _cs_values (key, value)
SELECT 'r_count2_ok', public.cash_count_submit(
  (SELECT value::UUID FROM _cs_values WHERE key = 's2'), 0, NULL,
  gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(56, 'Hitung sesi kedua selisih 0 -> needs_reason false',
  'diff=0 needs_reason=false',
  (SELECT value FROM _cs_values WHERE key = 'r_count2_ok'),
  (SELECT value::JSONB #>> '{data,difference}' FROM _cs_values WHERE key = 'r_count2_ok') = '0'
  AND (SELECT value::JSONB #>> '{data,needs_reason}' FROM _cs_values WHERE key = 'r_count2_ok') = 'false');

INSERT INTO _cs_values (key, value)
SELECT 'r_close2_ok', public.cash_session_close(
  (SELECT value::UUID FROM _cs_values WHERE key = 's2'), '684210', NULL,
  gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(57, 'Tutup selisih 0 tanpa alasan -> ok',
  '{ok:true}', (SELECT value::JSONB FROM _cs_values WHERE key = 'r_close2_ok'));

SELECT pg_temp.catat(58, 'Selisih 0 tidak menulis audit CASH_DIFFERENCE tambahan',
  'total tetap baseline+1',
  pg_temp.cs_audit_count('CASH_DIFFERENCE')::TEXT,
  pg_temp.cs_audit_count('CASH_DIFFERENCE')
    = (SELECT value::INT FROM _cs_values WHERE key = 'base_cash_difference_audits') + 1);

INSERT INTO _cs_values (key, value)
SELECT 'r_current_empty', public.cash_session_current()::TEXT;
SELECT pg_temp.catat(59, 'Current tanpa sesi terbuka -> session null',
  'session=NULL',
  (SELECT value FROM _cs_values WHERE key = 'r_current_empty'),
  jsonb_typeof((SELECT value::JSONB #> '{data,session}' FROM _cs_values WHERE key = 'r_current_empty')) = 'null');

-- Diperbarui pada 7c-2: tabel sales kini ADA (checkout), jadi maksud semula
-- "float bukan omzet" kini dibuktikan dengan tidak adanya baris sales untuk
-- sesi float ini (float tetap movement OPENING_FLOAT, bukan pendapatan).
SELECT pg_temp.catat(60, 'Float bukan omzet: tak ada penjualan untuk sesi float; OPENING_FLOAT movement ada',
  'sales_for_session=0; s1 punya 1 OPENING_FLOAT',
  format('sales_for_session=%s opening=%s',
    (SELECT count(*) FROM public.sales
      WHERE cash_session_id = (SELECT value::UUID FROM _cs_values WHERE key = 's1')),
    (SELECT count(*) FROM public.cash_movements
      WHERE cash_session_id = (SELECT value::UUID FROM _cs_values WHERE key = 's1')
        AND kind = 'OPENING_FLOAT')),
  (SELECT count(*) FROM public.sales
    WHERE cash_session_id = (SELECT value::UUID FROM _cs_values WHERE key = 's1')) = 0
  AND (SELECT count(*) FROM public.cash_movements
        WHERE cash_session_id = (SELECT value::UUID FROM _cs_values WHERE key = 's1')
          AND kind = 'OPENING_FLOAT') = 1);

-- ---------------------------------------------------------------------------
-- AUTH1 untuk kedelapan RPC tanpa login; kebocoran PIN di audit dan hasil.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims(NULL);
SELECT set_config('request.jwt.claims', '', true);
SELECT pg_temp.catat_rpc(61, 'Tanpa login cash_session_open -> AUTH1', '{ok:false, AUTH1}',
  public.cash_session_open('684210', 0, gen_random_uuid(), NULL, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(62, 'Tanpa login cash_session_current -> AUTH1', '{ok:false, AUTH1}',
  public.cash_session_current(), 'AUTH1');
SELECT pg_temp.catat_rpc(63, 'Tanpa login cash_session_get -> AUTH1', '{ok:false, AUTH1}',
  public.cash_session_get(gen_random_uuid()), 'AUTH1');
SELECT pg_temp.catat_rpc(64, 'Tanpa login cash_session_list -> AUTH1', '{ok:false, AUTH1}',
  public.cash_session_list(10, 0, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(65, 'Tanpa login cash_expense_record -> AUTH1', '{ok:false, AUTH1}',
  public.cash_expense_record(gen_random_uuid(), 1, 'LAINNYA', 'catatan cukup', NULL, gen_random_uuid(), NULL, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(66, 'Tanpa login cash_float_add -> AUTH1', '{ok:false, AUTH1}',
  public.cash_float_add(gen_random_uuid(), 1, NULL, gen_random_uuid(), NULL, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(67, 'Tanpa login cash_count_submit -> AUTH1', '{ok:false, AUTH1}',
  public.cash_count_submit(gen_random_uuid(), 0, NULL, gen_random_uuid(), NULL, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(68, 'Tanpa login cash_session_close -> AUTH1', '{ok:false, AUTH1}',
  public.cash_session_close(gen_random_uuid(), '684210', NULL, gen_random_uuid(), NULL, NULL), 'AUTH1');

RESET ROLE;

SELECT pg_temp.catat(69, 'Tidak ada PIN contoh di audit_logs mana pun',
  'leak=0 untuk 4 PIN fixture',
  format('owner=%s admin=%s kasir=%s kasir3=%s',
    pg_temp.cs_audit_leak('684210'), pg_temp.cs_audit_leak('572936'),
    pg_temp.cs_audit_leak('915374'), pg_temp.cs_audit_leak('864207')),
  pg_temp.cs_audit_leak('684210') = 0 AND pg_temp.cs_audit_leak('572936') = 0
  AND pg_temp.cs_audit_leak('915374') = 0 AND pg_temp.cs_audit_leak('864207') = 0);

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
