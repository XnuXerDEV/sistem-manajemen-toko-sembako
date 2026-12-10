-- ============================================================================
-- supabase/verify/foundation_verify.sql
-- Verifikasi perilaku fondasi di SQL Editor Supabase (development).
-- READ-ONLY terhadap data permanen: seluruh kerja dibungkus BEGIN ... ROLLBACK.
-- Hasil akhir: satu tabel (pemeriksaan, hasil_diharapkan, hasil_aktual, lulus).
--
-- Acuan tiap kelompok pemeriksaan disebut di komentar blok.
--   PRD Sistem Manajemen Toko Sembako v0.4
--   TDD Sistem Manajemen Toko Sembako v1.1
--     Tahap 3 = migration 20261203193501..03
--     Tahap 4 = migration 20261203210001..02, 20261204180000, 20261205100000, 20261205110000,
--                20261205120000 (autentikasi ulang Force Takeover),
--                20261210152000 (Force Takeover mengosongkan kursi)
--
-- Jalankan SELURUH skrip sekali jalan di SQL Editor sebagai role postgres.
-- Fixture pengguna dan profil dibuat secara independen di dalam transaksi ini
-- dan di-ROLLBACK secara otomatis di akhir.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut              INTEGER PRIMARY KEY,
  pemeriksaan       TEXT NOT NULL,
  hasil_diharapkan  TEXT NOT NULL,
  hasil_aktual      TEXT,
  lulus             BOOLEAN
) ON COMMIT DROP;

CREATE OR REPLACE FUNCTION pg_temp.catat(
  p_urut INTEGER, p_nama TEXT, p_harap TEXT, p_aktual TEXT, p_lulus BOOLEAN
) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO _verifikasi VALUES (p_urut, p_nama, p_harap, p_aktual, p_lulus);
END $$;

-- ----------------------------------------------------------------------------
-- 1. RLS aktif + dipaksa di semua tabel schema public
--    Acuan: TDD v1.1 Tahap 3 (20261203193503) — default-deny, FORCE RLS.
--    PRD v0.4: data operasional tidak boleh dibaca tanpa kebijakan.
-- ----------------------------------------------------------------------------
INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT
  10,
  'RLS ENABLE + FORCE pada semua tabel public',
  '0 tabel tanpa relrowsecurity atau tanpa relforcerowsecurity',
  COALESCE(string_agg(c.relname, ', ' ORDER BY c.relname), '(tidak ada)'),
  count(*) FILTER (WHERE NOT c.relrowsecurity OR NOT c.relforcerowsecurity) = 0
    AND count(*) > 0
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind = 'r';

-- ----------------------------------------------------------------------------
-- 2. Partial unique index: satu OWNER, satu ADMIN, satu sesi kasir ACTIVE
--    Acuan: TDD v1.1 Tahap 3 (20261203193501).
--    PRD v0.4: maksimal 1 pemilik, 1 admin, 1 sesi kasir aktif global.
-- ----------------------------------------------------------------------------
INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT
  20,
  'Partial unique index uq_profiles_single_owner',
  'UNIQUE, predikat (role_code = ''OWNER''::text)',
  i.indexdef,
  i.indexdef ILIKE '%UNIQUE%'
    AND i.indexdef ILIKE '%WHERE (role_code = ''OWNER''::text)%'
FROM pg_indexes i
WHERE i.schemaname = 'public' AND i.indexname = 'uq_profiles_single_owner';

INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT
  21,
  'Partial unique index uq_profiles_single_admin',
  'UNIQUE, predikat (role_code = ''ADMIN''::text)',
  i.indexdef,
  i.indexdef ILIKE '%UNIQUE%'
    AND i.indexdef ILIKE '%WHERE (role_code = ''ADMIN''::text)%'
FROM pg_indexes i
WHERE i.schemaname = 'public' AND i.indexname = 'uq_profiles_single_admin';

INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT
  22,
  'Partial unique index uq_cashier_sessions_single_active',
  'UNIQUE, predikat (status = ''ACTIVE''::text)',
  i.indexdef,
  i.indexdef ILIKE '%UNIQUE%'
    AND i.indexdef ILIKE '%WHERE (status = ''ACTIVE''::text)%'
FROM pg_indexes i
WHERE i.schemaname = 'public' AND i.indexname = 'uq_cashier_sessions_single_active';

-- Penolakan perilaku: OWNER kedua, ADMIN kedua, sesi ACTIVE kedua.
-- Fixture user mandiri di dalam transaksi (aman jika DB sudah ada OWNER/ADMIN)
DO $idx$
DECLARE
  v_u1   UUID := gen_random_uuid();
  v_u2   UUID := gen_random_uuid();
  v_u3   UUID := gen_random_uuid();
  v_r_owner UUID;
  v_r_admin UUID;
  v_has_owner BOOLEAN;
  v_has_admin BOOLEAN;
  v_msg  TEXT;
BEGIN
  INSERT INTO auth.users (id, email, created_at, updated_at) VALUES
    (v_u1, 'verify-user-1@test.local', now(), now()),
    (v_u2, 'verify-user-2@test.local', now(), now()),
    (v_u3, 'verify-user-3@test.local', now(), now());

  SELECT id INTO v_r_owner FROM public.roles WHERE code = 'OWNER';
  SELECT id INTO v_r_admin FROM public.roles WHERE code = 'ADMIN';

  SELECT EXISTS (SELECT 1 FROM public.profiles WHERE role_code = 'OWNER') INTO v_has_owner;
  SELECT EXISTS (SELECT 1 FROM public.profiles WHERE role_code = 'ADMIN') INTO v_has_admin;

  -- Uji 1: Penolakan OWNER kedua
  IF v_has_owner THEN
    BEGIN
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name)
      VALUES (v_u1, v_r_owner, 'OWNER', 'Verifikasi Owner 2');
      PERFORM pg_temp.catat(23, 'Penolakan profil OWNER kedua',
        'unique_violation (uq_profiles_single_owner)', 'INSERT lolos', false);
    EXCEPTION WHEN unique_violation THEN
      PERFORM pg_temp.catat(23, 'Penolakan profil OWNER kedua',
        'unique_violation (uq_profiles_single_owner)', SQLERRM, true);
    END;
  ELSE
    INSERT INTO public.profiles (user_id, role_id, role_code, full_name)
    VALUES (v_u1, v_r_owner, 'OWNER', 'Verifikasi Owner 1');

    BEGIN
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name)
      VALUES (v_u2, v_r_owner, 'OWNER', 'Verifikasi Owner 2');
      PERFORM pg_temp.catat(23, 'Penolakan profil OWNER kedua',
        'unique_violation (uq_profiles_single_owner)', 'INSERT lolos', false);
    EXCEPTION WHEN unique_violation THEN
      PERFORM pg_temp.catat(23, 'Penolakan profil OWNER kedua',
        'unique_violation (uq_profiles_single_owner)', SQLERRM, true);
    END;
  END IF;

  -- Uji 2: Penolakan ADMIN kedua
  IF v_has_admin THEN
    BEGIN
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name)
      VALUES (v_u2, v_r_admin, 'ADMIN', 'Verifikasi Admin 2');
      PERFORM pg_temp.catat(24, 'Penolakan profil ADMIN kedua',
        'unique_violation (uq_profiles_single_admin)', 'INSERT lolos', false);
    EXCEPTION WHEN unique_violation THEN
      PERFORM pg_temp.catat(24, 'Penolakan profil ADMIN kedua',
        'unique_violation (uq_profiles_single_admin)', SQLERRM, true);
    END;
  ELSE
    INSERT INTO public.profiles (user_id, role_id, role_code, full_name)
    VALUES (v_u2, v_r_admin, 'ADMIN', 'Verifikasi Admin 1');

    BEGIN
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name)
      VALUES (v_u3, v_r_admin, 'ADMIN', 'Verifikasi Admin 2');
      PERFORM pg_temp.catat(24, 'Penolakan profil ADMIN kedua',
        'unique_violation (uq_profiles_single_admin)', 'INSERT lolos', false);
    EXCEPTION WHEN unique_violation THEN
      PERFORM pg_temp.catat(24, 'Penolakan profil ADMIN kedua',
        'unique_violation (uq_profiles_single_admin)', SQLERRM, true);
    END;
  END IF;

  -- Uji 3: Penolakan Sesi Kasir ACTIVE kedua
  BEGIN
    INSERT INTO public.cashier_sessions (user_id, epoch, status, expires_at)
    VALUES (v_u1, 990001, 'ACTIVE', now() + interval '1 hour');
    INSERT INTO public.cashier_sessions (user_id, epoch, status, expires_at)
    VALUES (v_u2, 990002, 'ACTIVE', now() + interval '1 hour');
    PERFORM pg_temp.catat(25, 'Penolakan sesi kasir ACTIVE kedua',
      'unique_violation (uq_cashier_sessions_single_active)', 'INSERT lolos', false);
  EXCEPTION WHEN unique_violation THEN
    PERFORM pg_temp.catat(25, 'Penolakan sesi kasir ACTIVE kedua',
      'unique_violation (uq_cashier_sessions_single_active)', SQLERRM, true);
  END;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT;
  PERFORM pg_temp.catat(23, 'Penolakan OWNER/ADMIN/sesi kedua',
    'unique_violation pada ketiga indeks', 'ERROR: ' || v_msg, false);
END $idx$;

-- ----------------------------------------------------------------------------
-- 3-4. Idempotensi + kontrak {ok} + audit DENIED
--    Acuan: TDD v1.1 Tahap 4.
--      - key+hash sama -> replay respons lama (20261204180000)
--      - hash beda -> {ok:false, code:IDE01} dan audit DENIED terkomit
--        bersama transaksi (bukan RAISE), action IDEMPOTENCY_ANOMALY
--      - kontrak datar code+message plus objek error (20261205100000,
--        keputusan pemilik 2026-12-05)
-- ----------------------------------------------------------------------------
DO $idem$
DECLARE
  v_uid   UUID := gen_random_uuid();
  v_key   UUID := 'b1000000-0000-0000-0000-000000000001';
  v_res   JSONB;
  v_state TEXT;
  v_msg   TEXT;
  v_n     INTEGER;
BEGIN
  INSERT INTO auth.users (id, email, created_at, updated_at)
  VALUES (v_uid, 'verify-idem@test.local', now(), now());

  INSERT INTO public.profiles (user_id, role_id, role_code, full_name)
  SELECT v_uid, id, 'CASHIER', 'Kasir Idempotensi' FROM public.roles WHERE code = 'CASHIER';

  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_uid)::text, true);

  v_res := public.api_idempotency_reserve('verify.scope', v_key, 'hash-sama');
  PERFORM pg_temp.catat(30, 'Kontrak sukses reserve pertama {ok:true, data.result}',
    '{ok:true, data.result=RESERVED}', v_res::text,
    v_res->>'ok' = 'true' AND v_res->'data'->>'result' = 'RESERVED');

  v_res := public.api_idempotency_complete('verify.scope', v_key, 200, '{"ref":"lama"}'::jsonb);
  PERFORM pg_temp.catat(31, 'Kontrak sukses complete {ok:true, data.result}',
    '{ok:true, data.result=COMPLETED}', v_res::text,
    v_res->>'ok' = 'true' AND v_res->'data'->>'result' = 'COMPLETED');

  v_res := public.api_idempotency_reserve('verify.scope', v_key, 'hash-sama');
  PERFORM pg_temp.catat(32, 'Idempotensi: key sama + hash sama mengembalikan hasil lama',
    '{ok:true, result=REPLAYED, response_body.ref=lama}', v_res::text,
    v_res->>'ok' = 'true'
      AND v_res->'data'->>'result' = 'REPLAYED'
      AND v_res->'data'->'response_body'->>'ref' = 'lama');

  v_res := public.api_idempotency_reserve('verify.scope', v_key, 'hash-beda');
  PERFORM pg_temp.catat(33, 'Idempotensi: hash beda ditolak, kontrak {ok:false}',
    '{ok:false, code=IDE01, message terisi, error.code=IDE01}', v_res::text,
    v_res->>'ok' = 'false'
      AND v_res->>'code' = 'IDE01'
      AND length(COALESCE(v_res->>'message', '')) > 0
      AND v_res->'error'->>'code' = 'IDE01');

  SELECT count(*) INTO v_n FROM public.audit_logs
  WHERE action = 'IDEMPOTENCY_ANOMALY' AND outcome = 'DENIED'
    AND actor_user_id = v_uid;
  PERFORM pg_temp.catat(34, 'Audit DENIED tercatat pada anomali payload (IDE01)',
    '>=1 baris audit_logs action=IDEMPOTENCY_ANOMALY outcome=DENIED',
    'jumlah=' || v_n, v_n >= 1);

  PERFORM public.api_idempotency_reserve('verify.scope', v_key, 'hash-beda-2');
  SELECT count(*) INTO v_n FROM public.audit_logs
  WHERE action = 'IDEMPOTENCY_ANOMALY' AND outcome = 'DENIED'
    AND actor_user_id = v_uid;
  PERFORM pg_temp.catat(35, 'Audit DENIED tiap percobaan anomali (tanpa deduplikasi)',
    '2 baris IDEMPOTENCY_ANOMALY/DENIED untuk 2 percobaan',
    'jumlah=' || v_n, v_n = 2);

EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  PERFORM pg_temp.catat(30, 'Idempotensi replay + IDE01 + audit',
    'REPLAYED lalu {ok:false, code:IDE01} + audit DENIED',
    v_state || ': ' || v_msg, false);
END $idem$;

-- ----------------------------------------------------------------------------
-- 4b. Kontrak {ok:false} + audit DENIED pada penolakan sesi & AUTH1 recover
--    Acuan: TDD v1.1 Tahap 4 + keputusan pemilik 2026-12-05
-- ----------------------------------------------------------------------------
DO $ses$
DECLARE
  v_non_cashier_uid UUID;
  v_cashier_uid     UUID := gen_random_uuid();
  v_res             JSONB;
  v_n               INTEGER;
  v_state           TEXT;
  v_msg             TEXT;
BEGIN
  -- Cari atau buat profil non-CASHIER (OWNER/ADMIN) untuk uji AUTH2
  SELECT user_id INTO v_non_cashier_uid
  FROM public.profiles
  WHERE role_code IN ('OWNER', 'ADMIN')
  LIMIT 1;

  IF v_non_cashier_uid IS NULL THEN
    v_non_cashier_uid := gen_random_uuid();
    INSERT INTO auth.users (id, email, created_at, updated_at)
    VALUES (v_non_cashier_uid, 'verify-admin@test.local', now(), now());

    INSERT INTO public.profiles (user_id, role_id, role_code, full_name)
    SELECT v_non_cashier_uid, id, 'ADMIN', 'Verifikasi Admin'
    FROM public.roles WHERE code = 'ADMIN';
  END IF;

  -- Buat user CASHIER fixture
  INSERT INTO auth.users (id, email, created_at, updated_at)
  VALUES (v_cashier_uid, 'verify-cashier@test.local', now(), now());

  INSERT INTO public.profiles (user_id, role_id, role_code, full_name)
  SELECT v_cashier_uid, id, 'CASHIER', 'Verifikasi Kasir'
  FROM public.roles WHERE code = 'CASHIER';

  -- Uji 40: AUTH2 open oleh non-CASHIER
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_non_cashier_uid)::text, true);

  v_res := public.cashier_session_open('verify-device-auth2', 'Verify', 'ua', 'sql');
  PERFORM pg_temp.catat(40, 'Kontrak {ok:false} saat role ditolak (AUTH2, open)',
    '{ok:false, code=AUTH2, error.code=AUTH2}', v_res::text,
    v_res->>'ok' = 'false'
      AND v_res->>'code' = 'AUTH2'
      AND v_res->'error'->>'code' = 'AUTH2');

  -- Uji 41: Audit DENIED open oleh non-CASHIER
  SELECT count(*) INTO v_n FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_OPEN' AND outcome = 'DENIED'
    AND actor_user_id = v_non_cashier_uid;
  PERFORM pg_temp.catat(41, 'Audit DENIED pada percobaan open oleh non-CASHIER',
    '>=1 baris CASHIER_SESSION_OPEN/DENIED', 'jumlah=' || v_n, v_n >= 1);

  -- Uji 42 & 43: SES02 fencing & audit per percobaan oleh CASHIER
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_cashier_uid)::text, true);

  v_res := public.cashier_session_assert_active(gen_random_uuid(), 1);
  PERFORM pg_temp.catat(42, 'Kontrak {ok:false} fencing SES02 (sesi tidak ada)',
    '{ok:false, code=SES02}', v_res::text,
    v_res->>'ok' = 'false' AND v_res->>'code' = 'SES02');

  PERFORM public.cashier_session_assert_active(gen_random_uuid(), 1);
  SELECT count(*) INTO v_n FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_FENCING_DENIED' AND outcome = 'DENIED'
    AND actor_user_id = v_cashier_uid;
  PERFORM pg_temp.catat(43, 'Audit DENIED tiap percobaan fencing SES02 (tanpa dedup)',
    '2 baris CASHIER_SESSION_FENCING_DENIED/DENIED untuk 2 percobaan',
    'jumlah=' || v_n, v_n = 2);

EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  PERFORM pg_temp.catat(40, 'Kontrak penolakan sesi + audit DENIED',
    '{ok:false} + audit DENIED tiap percobaan',
    v_state || ': ' || v_msg, false);
END $ses$;

-- Uji 44: cashier_session_recover tanpa auth.uid() menolak dengan AUTH1
DO $rec_auth1$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM set_config('request.jwt.claims', '', true);
  PERFORM public.cashier_session_recover('uji tanpa login');
  PERFORM pg_temp.catat(44, 'cashier_session_recover tanpa auth.uid() menolak dengan AUTH1',
    'SQLSTATE AUTH1 thrown', 'Lolos tanpa exception', false);
EXCEPTION WHEN SQLSTATE 'AUTH1' THEN
  PERFORM pg_temp.catat(44, 'cashier_session_recover tanpa auth.uid() menolak dengan AUTH1',
    'SQLSTATE AUTH1 thrown', 'AUTH1: ' || SQLERRM, true);
WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
  PERFORM pg_temp.catat(44, 'cashier_session_recover tanpa auth.uid() menolak dengan AUTH1',
    'SQLSTATE AUTH1 thrown', v_state || ': ' || SQLERRM, false);
END $rec_auth1$;

-- ----------------------------------------------------------------------------
-- 5. Hak akses anon, authenticated, service_role & Kebijakan RLS
--    Acuan: TDD v1.1 Tahap 3 (20261203193503) dan Tahap 4
-- ----------------------------------------------------------------------------

-- 5a. anon: tidak ada hak tabel apa pun di public
INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT
  50,
  'anon tanpa hak tabel di schema public',
  '0 tabel dengan SELECT/INSERT/UPDATE/DELETE untuk anon',
  COALESCE(string_agg(c.relname, ', ' ORDER BY c.relname), '(tidak ada)'),
  count(*) = 0
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind = 'r'
  AND (
    has_table_privilege('anon', c.oid, 'SELECT')
    OR has_table_privilege('anon', c.oid, 'INSERT')
    OR has_table_privilege('anon', c.oid, 'UPDATE')
    OR has_table_privilege('anon', c.oid, 'DELETE')
  );

-- 5b. authenticated: SELECT saja pada tabel baca-terbatas, nol pada server-only
INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT
  51,
  'authenticated: SELECT tanpa mutasi pada tabel baca-terbatas',
  'roles, profiles, devices, cashier_sessions, audit_logs, system_settings: SELECT=true, tulis=false',
  string_agg(format('%s sel=%s ins=%s upd=%s del=%s', c.relname,
    has_table_privilege('authenticated', c.oid, 'SELECT'),
    has_table_privilege('authenticated', c.oid, 'INSERT'),
    has_table_privilege('authenticated', c.oid, 'UPDATE'),
    has_table_privilege('authenticated', c.oid, 'DELETE')), '; '),
  bool_and(
    has_table_privilege('authenticated', c.oid, 'SELECT')
    AND NOT has_table_privilege('authenticated', c.oid, 'INSERT')
    AND NOT has_table_privilege('authenticated', c.oid, 'UPDATE')
    AND NOT has_table_privilege('authenticated', c.oid, 'DELETE')
  )
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind = 'r'
  AND c.relname IN ('roles','profiles','devices','cashier_sessions','audit_logs','system_settings');

INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT
  52,
  'authenticated: nol hak pada tabel server-only',
  'user_credentials, cashier_session_guard, api_idempotency: semua false',
  string_agg(format('%s sel=%s ins=%s', c.relname,
    has_table_privilege('authenticated', c.oid, 'SELECT'),
    has_table_privilege('authenticated', c.oid, 'INSERT')), '; '),
  bool_and(
    NOT has_table_privilege('authenticated', c.oid, 'SELECT')
    AND NOT has_table_privilege('authenticated', c.oid, 'INSERT')
    AND NOT has_table_privilege('authenticated', c.oid, 'UPDATE')
    AND NOT has_table_privilege('authenticated', c.oid, 'DELETE')
  )
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind = 'r'
  AND c.relname IN ('user_credentials','cashier_session_guard','api_idempotency');

-- 5c. service_role / anon privilege pada RPC
INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT 53, 'service_role boleh EXECUTE bootstrap_first_owner',
  'true',
  has_function_privilege('service_role',
    'public.bootstrap_first_owner(uuid, text)', 'EXECUTE')::text,
  has_function_privilege('service_role',
    'public.bootstrap_first_owner(uuid, text)', 'EXECUTE');

INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT 54, 'anon dan authenticated TIDAK boleh EXECUTE bootstrap_first_owner',
  'anon=false, authenticated=false',
  format('anon=%s, authenticated=%s',
    has_function_privilege('anon', 'public.bootstrap_first_owner(uuid, text)', 'EXECUTE'),
    has_function_privilege('authenticated', 'public.bootstrap_first_owner(uuid, text)', 'EXECUTE')),
  NOT has_function_privilege('anon', 'public.bootstrap_first_owner(uuid, text)', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'public.bootstrap_first_owner(uuid, text)', 'EXECUTE');

INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT
  55,
  'RPC user-facing: EXECUTE untuk authenticated, tidak untuk anon',
  'open, validate, release, force_takeover, recover: authenticated=true, anon=false',
  string_agg(format('%s auth=%s anon=%s', p.proname,
    has_function_privilege('authenticated', p.oid, 'EXECUTE'),
    has_function_privilege('anon', p.oid, 'EXECUTE')), '; '),
  bool_and(
    has_function_privilege('authenticated', p.oid, 'EXECUTE')
    AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
  )
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
    'cashier_session_open','cashier_session_validate','cashier_session_release',
    'cashier_session_force_takeover','cashier_session_recover'
  );

INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT 56, 'cashier_session_assert_active: hanya service_role',
  'service_role=true, authenticated=false, anon=false',
  format('service_role=%s, authenticated=%s, anon=%s',
    has_function_privilege('service_role', 'public.cashier_session_assert_active(uuid, bigint)', 'EXECUTE'),
    has_function_privilege('authenticated', 'public.cashier_session_assert_active(uuid, bigint)', 'EXECUTE'),
    has_function_privilege('anon', 'public.cashier_session_assert_active(uuid, bigint)', 'EXECUTE')),
  has_function_privilege('service_role', 'public.cashier_session_assert_active(uuid, bigint)', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'public.cashier_session_assert_active(uuid, bigint)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.cashier_session_assert_active(uuid, bigint)', 'EXECUTE');

INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT
  57,
  'Helper internal tanpa EXECUTE untuk anon, authenticated, service_role',
  'semua false',
  string_agg(format('%s sr=%s auth=%s anon=%s', p.proname,
    has_function_privilege('service_role', p.oid, 'EXECUTE'),
    has_function_privilege('authenticated', p.oid, 'EXECUTE'),
    has_function_privilege('anon', p.oid, 'EXECUTE')), '; '),
  bool_and(
    NOT has_function_privilege('service_role', p.oid, 'EXECUTE')
    AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
    AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
  )
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
    'fn_foundation_audit_write','fn_foundation_result_ok','fn_foundation_result_deny',
    'fn_cashier_session_create','fn_cashier_session_expire',
    'api_idempotency_reserve','api_idempotency_complete',
    'fn_auth_recent_password_login'
  );

-- 5d. Pemeriksaan spesifik RLS audit_logs: hanya OWNER/ADMIN (is_owner_or_admin)
INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT 58, 'Policy RLS audit_logs_select_manager membatasi SELECT ke OWNER/ADMIN',
  'qual memanggil is_owner_or_admin()',
  pol.qual::text,
  pol.qual::text ILIKE '%is_owner_or_admin()%'
FROM pg_policies pol
WHERE pol.schemaname = 'public'
  AND pol.tablename = 'audit_logs'
  AND pol.policyname = 'audit_logs_select_manager';

-- 5e. Pemeriksaan perbaikan spesifik cashier_session_recover (REVOKE dari anon)
INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT 59, 'cashier_session_recover REVOKE dari anon',
  'anon EXECUTE = false',
  has_function_privilege('anon', 'public.cashier_session_recover(text)', 'EXECUTE')::text,
  NOT has_function_privilege('anon', 'public.cashier_session_recover(text)', 'EXECUTE');

-- ----------------------------------------------------------------------------
-- 6. Force Takeover wajib autentikasi ulang password (AUTH3)
--    Acuan: PRD v0.4 Bagian 3.4, TDD v1.1 Bagian 5 langkah 7 dan Bagian 10,
--    migration 20261205120000. Klaim "amr" JWT disimulasikan lewat
--    request.jwt.claims; semua perubahan ikut di-ROLLBACK.
-- ----------------------------------------------------------------------------
DO $reauth$
DECLARE
  v_uid   UUID;
  v_res   JSONB;
  v_now   BIGINT := floor(extract(epoch FROM now()))::BIGINT;
  v_n     INTEGER;
  v_msg   TEXT;
  v_epoch_before BIGINT;
  v_guard_session UUID;
  v_actor_sessions INTEGER;
BEGIN
  SELECT user_id INTO v_uid
  FROM public.profiles
  WHERE role_code IN ('OWNER', 'ADMIN') AND is_active = true
  LIMIT 1;

  IF v_uid IS NULL THEN
    v_uid := gen_random_uuid();
    INSERT INTO auth.users (id, email, created_at, updated_at)
    VALUES (v_uid, 'verify-reauth-admin@test.local', now(), now());
    INSERT INTO public.profiles (user_id, role_id, role_code, full_name)
    SELECT v_uid, id, 'ADMIN', 'Verifikasi Reauth Admin'
    FROM public.roles WHERE code = 'ADMIN';
  END IF;

  -- Uji 60: tanpa klaim amr -> AUTH3
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', v_uid)::text, true);
  v_res := public.cashier_session_force_takeover(
    'verifikasi reauth', 'verify-device-reauth', 'Verify', 'ua', 'sql');
  PERFORM pg_temp.catat(60, 'Force Takeover tanpa klaim amr ditolak (AUTH3)',
    '{ok:false, code=AUTH3}', v_res::text,
    v_res->>'ok' = 'false' AND v_res->>'code' = 'AUTH3');

  -- Uji 61: login password lebih dari 5 menit lalu -> AUTH3
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', v_uid, 'amr', jsonb_build_array(
      jsonb_build_object('method', 'password', 'timestamp', v_now - 301)))::text, true);
  v_res := public.cashier_session_force_takeover(
    'verifikasi reauth', 'verify-device-reauth', 'Verify', 'ua', 'sql');
  PERFORM pg_temp.catat(61, 'Force Takeover dengan login password > 5 menit ditolak (AUTH3)',
    '{ok:false, code=AUTH3}', v_res::text,
    v_res->>'ok' = 'false' AND v_res->>'code' = 'AUTH3');

  -- Uji 62: audit DENIED untuk dua penolakan di atas
  SELECT count(*) INTO v_n FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_TAKEOVER' AND outcome = 'DENIED'
    AND actor_user_id = v_uid
    AND reason = 'Autentikasi ulang password diperlukan sebelum Force Takeover';
  PERFORM pg_temp.catat(62, 'Audit DENIED tiap penolakan AUTH3',
    '>=2 baris CASHIER_SESSION_TAKEOVER/DENIED', 'jumlah=' || v_n, v_n >= 2);

  -- Uji 63: login password 30 detik lalu -> berhasil
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', v_uid, 'amr', jsonb_build_array(
      jsonb_build_object('method', 'password', 'timestamp', v_now - 30)))::text, true);
  SELECT current_epoch INTO v_epoch_before
  FROM public.cashier_session_guard WHERE id = true;
  v_res := public.cashier_session_force_takeover(
    'verifikasi reauth', 'verify-device-reauth', 'Verify', 'ua', 'sql');
  SELECT active_session_id INTO v_guard_session
  FROM public.cashier_session_guard WHERE id = true;
  SELECT count(*) INTO v_actor_sessions
  FROM public.cashier_sessions
  WHERE user_id = v_uid AND status = 'ACTIVE';
  PERFORM pg_temp.catat(63, 'Force Takeover tanpa sesi baru untuk pelaku',
    '{ok:true, guard=NULL, tidak ada sesi ACTIVE pelaku, epoch naik 1}',
    v_res::text,
    v_res->>'ok' = 'true'
      AND v_res->'data'->>'epoch' = (v_epoch_before + 1)::text
      AND v_guard_session IS NULL
      AND v_actor_sessions = 0);

  PERFORM set_config('request.jwt.claims', '', true);
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT;
  PERFORM pg_temp.catat(60, 'Blok uji autentikasi ulang Force Takeover',
    'tanpa exception', 'EXCEPTION: ' || v_msg, false);
END $reauth$;

-- ----------------------------------------------------------------------------
-- 7. Force Takeover mencabut sesi lama dan mengosongkan kursi kasir.
--    Uji OWNER, ADMIN, CASHIER, alasan wajib, fencing token lama, epoch,
--    guard, pembukaan ulang oleh CASHIER, dan audit sukses/penolakan.
-- ----------------------------------------------------------------------------
DO $takeover_flow$
DECLARE
  v_owner UUID;
  v_admin UUID;
  v_cashier UUID := gen_random_uuid();
  v_owner_role UUID;
  v_admin_role UUID;
  v_cashier_role UUID;
  v_now BIGINT := floor(extract(epoch FROM now()))::BIGINT;
  v_open JSONB;
  v_res JSONB;
  v_session_id UUID;
  v_session_epoch BIGINT;
  v_takeover_epoch BIGINT;
  v_epoch_before BIGINT;
  v_guard_session UUID;
  v_guard_epoch BIGINT;
  v_active_count INTEGER;
  v_actor_active_count INTEGER;
  v_audit_count INTEGER;
  v_ended_at TIMESTAMPTZ;
  v_ended_by UUID;
  v_state TEXT;
  v_msg TEXT;
  v_reason_owner TEXT := 'verify OWNER takeover';
  v_reason_admin TEXT := 'verify ADMIN takeover';
  v_device_prefix TEXT := 'verify-takeover-' || substr(gen_random_uuid()::text, 1, 8);
BEGIN
  SELECT user_id INTO v_owner
  FROM public.profiles
  WHERE role_code = 'OWNER' AND is_active = true
  LIMIT 1;
  IF v_owner IS NULL THEN
    v_owner := gen_random_uuid();
    INSERT INTO auth.users (id, email, created_at, updated_at)
    VALUES (v_owner, 'verify-takeover-owner@test.local', now(), now());
    SELECT id INTO v_owner_role FROM public.roles WHERE code = 'OWNER';
    INSERT INTO public.profiles (user_id, role_id, role_code, full_name)
    VALUES (v_owner, v_owner_role, 'OWNER', 'Verify Takeover Owner');
  END IF;

  SELECT user_id INTO v_admin
  FROM public.profiles
  WHERE role_code = 'ADMIN' AND is_active = true
  LIMIT 1;
  IF v_admin IS NULL THEN
    v_admin := gen_random_uuid();
    INSERT INTO auth.users (id, email, created_at, updated_at)
    VALUES (v_admin, 'verify-takeover-admin@test.local', now(), now());
    SELECT id INTO v_admin_role FROM public.roles WHERE code = 'ADMIN';
    INSERT INTO public.profiles (user_id, role_id, role_code, full_name)
    VALUES (v_admin, v_admin_role, 'ADMIN', 'Verify Takeover Admin');
  END IF;

  SELECT id INTO v_cashier_role FROM public.roles WHERE code = 'CASHIER';
  INSERT INTO auth.users (id, email, created_at, updated_at)
  VALUES (v_cashier, 'verify-takeover-cashier@test.local', now(), now());
  INSERT INTO public.profiles (user_id, role_id, role_code, full_name)
  VALUES (v_cashier, v_cashier_role, 'CASHIER', 'Verify Takeover Cashier');

  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', v_cashier)::text, true);
  v_open := public.cashier_session_open(
    v_device_prefix || '-old', 'Verify old', 'ua', 'sql'
  );
  v_session_id := (v_open #>> '{data,session_id}')::UUID;
  v_session_epoch := (v_open #>> '{data,epoch}')::BIGINT;
  IF v_open->>'ok' IS DISTINCT FROM 'true' OR v_session_id IS NULL THEN
    RAISE EXCEPTION 'Fixture pembukaan sesi kasir gagal: %', v_open;
  END IF;

  SELECT current_epoch INTO v_epoch_before
  FROM public.cashier_session_guard WHERE id = true;
  UPDATE public.cashier_session_guard
  SET active_session_id = NULL
  WHERE id = true;
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', v_owner, 'amr', jsonb_build_array(
      jsonb_build_object('method', 'password', 'timestamp', v_now)))::text, true);
  v_res := public.cashier_session_force_takeover(
    v_reason_owner, v_device_prefix || '-owner', 'Verify', 'ua', 'sql'
  );
  v_takeover_epoch := (v_res #>> '{data,epoch}')::BIGINT;

  SELECT status, ended_at, ended_by, revocation_reason
  INTO v_state, v_ended_at, v_ended_by, v_msg
  FROM public.cashier_sessions WHERE id = v_session_id;
  SELECT active_session_id, current_epoch
  INTO v_guard_session, v_guard_epoch
  FROM public.cashier_session_guard WHERE id = true;
  SELECT count(*) INTO v_active_count
  FROM public.cashier_sessions WHERE status = 'ACTIVE';
  SELECT count(*) INTO v_actor_active_count
  FROM public.cashier_sessions WHERE user_id = v_owner AND status = 'ACTIVE';

  PERFORM pg_temp.catat(64, 'OWNER takeover mencabut sesi ACTIVE walau pointer guard kosong',
    'ok=true, revoked_session_id=sesi lama, epoch=epoch lama+1',
    v_res::text,
    v_res->>'ok' = 'true'
      AND v_res #>> '{data,revoked_session_id}' = v_session_id::text
      AND v_takeover_epoch = v_session_epoch + 1);
  PERFORM pg_temp.catat(65, 'Sesi lama REVOKED dengan pelaku dan alasan',
    'status=REVOKED, ended_by=OWNER, reason tersimpan',
    'status=' || COALESCE(v_state, 'NULL')
      || ', ended_at=' || COALESCE(v_ended_at::text, 'NULL')
      || ', ended_by=' || COALESCE(v_ended_by::text, 'NULL')
      || ', reason=' || COALESCE(v_msg, 'NULL'),
    v_state = 'REVOKED'
      AND v_ended_at IS NOT NULL
      AND v_ended_by = v_owner
      AND v_msg = v_reason_owner);
  PERFORM pg_temp.catat(66, 'OWNER takeover mengosongkan guard tanpa sesi ACTIVE',
    'guard.active_session_id=NULL, tidak ada sesi ACTIVE, sesi pelaku tidak dibuat',
    'guard=' || COALESCE(v_guard_session::text, 'NULL')
      || ', epoch=' || v_guard_epoch || ', active=' || v_active_count,
    v_guard_session IS NULL
      AND v_guard_epoch = v_takeover_epoch
      AND v_active_count = 0
      AND v_actor_active_count = 0);

  SELECT count(*) INTO v_audit_count
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_TAKEOVER'
    AND outcome = 'SUCCESS'
    AND actor_user_id = v_owner
    AND session_id = v_session_id
    AND entity_id = v_session_id::text
    AND reason = v_reason_owner
    AND metadata->>'epoch_before' = v_epoch_before::text
    AND metadata->>'epoch_after' = v_takeover_epoch::text
    AND metadata->>'revoked_session_id' = v_session_id::text;
  PERFORM pg_temp.catat(67, 'Audit OWNER takeover memuat aktor, alasan, sesi, dan epoch',
    '>=1 baris audit dengan semua nilai takeover',
    'jumlah=' || v_audit_count, v_audit_count >= 1);

  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', v_cashier)::text, true);
  v_res := public.cashier_session_assert_active(v_session_id, v_session_epoch);
  PERFORM pg_temp.catat(68, 'Fencing menolak token sesi kasir lama',
    '{ok:false, code=SES02}', v_res::text,
    v_res->>'ok' = 'false' AND v_res->>'code' = 'SES02');

  v_open := public.cashier_session_open(
    v_device_prefix || '-new', 'Verify new', 'ua', 'sql'
  );
  v_session_id := (v_open #>> '{data,session_id}')::UUID;
  v_session_epoch := (v_open #>> '{data,epoch}')::BIGINT;
  SELECT active_session_id, current_epoch
  INTO v_guard_session, v_guard_epoch
  FROM public.cashier_session_guard WHERE id = true;
  PERFORM pg_temp.catat(69, 'CASHIER dapat membuka sesi setelah takeover',
    'ok=true, epoch naik lagi, guard menunjuk sesi baru',
    v_open::text,
    v_open->>'ok' = 'true'
      AND v_session_epoch = v_takeover_epoch + 1
      AND v_guard_session = v_session_id
      AND v_guard_epoch = v_session_epoch);

  v_epoch_before := v_guard_epoch;
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', v_admin, 'amr', jsonb_build_array(
      jsonb_build_object('method', 'password', 'timestamp', v_now)))::text, true);
  v_res := public.cashier_session_force_takeover(
    v_reason_admin, v_device_prefix || '-admin', 'Verify', 'ua', 'sql'
  );
  v_takeover_epoch := (v_res #>> '{data,epoch}')::BIGINT;
  SELECT status, ended_at, ended_by, revocation_reason
  INTO v_state, v_ended_at, v_ended_by, v_msg
  FROM public.cashier_sessions WHERE id = v_session_id;
  SELECT active_session_id, current_epoch
  INTO v_guard_session, v_guard_epoch
  FROM public.cashier_session_guard WHERE id = true;
  SELECT count(*) INTO v_active_count
  FROM public.cashier_sessions WHERE status = 'ACTIVE';
  SELECT count(*) INTO v_actor_active_count
  FROM public.cashier_sessions WHERE user_id = v_admin AND status = 'ACTIVE';
  PERFORM pg_temp.catat(70, 'ADMIN takeover berhasil dan mengosongkan kursi',
    'ok=true, revoked_session_id=sesi kasir, epoch naik, guard=NULL, tanpa sesi ADMIN',
    v_res::text,
    v_res->>'ok' = 'true'
      AND v_res #>> '{data,revoked_session_id}' = v_session_id::text
      AND v_takeover_epoch = v_session_epoch + 1
      AND v_state = 'REVOKED'
      AND v_ended_at IS NOT NULL
      AND v_ended_by = v_admin
      AND v_msg = v_reason_admin
      AND v_guard_session IS NULL
      AND v_guard_epoch = v_takeover_epoch
      AND v_active_count = 0
      AND v_actor_active_count = 0);

  SELECT count(*) INTO v_audit_count
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_TAKEOVER'
    AND outcome = 'SUCCESS'
    AND actor_user_id = v_admin
    AND session_id = v_session_id
    AND entity_id = v_session_id::text
    AND reason = v_reason_admin
    AND metadata->>'epoch_before' = v_epoch_before::text
    AND metadata->>'epoch_after' = v_takeover_epoch::text
    AND metadata->>'revoked_session_id' = v_session_id::text;
  PERFORM pg_temp.catat(71, 'Audit ADMIN takeover memuat aktor, alasan, sesi, dan epoch',
    '>=1 baris audit dengan semua nilai takeover',
    'jumlah=' || v_audit_count, v_audit_count >= 1);

  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', v_cashier, 'amr', jsonb_build_array(
      jsonb_build_object('method', 'password', 'timestamp', v_now)))::text, true);
  v_res := public.cashier_session_force_takeover(
    'verify cashier denied', v_device_prefix || '-denied', 'Verify', 'ua', 'sql'
  );
  SELECT count(*) INTO v_audit_count
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_TAKEOVER'
    AND outcome = 'DENIED'
    AND actor_user_id = v_cashier
    AND reason = 'Hanya OWNER atau ADMIN yang boleh melakukan Force Takeover';
  PERFORM pg_temp.catat(72, 'CASHIER ditolak AUTH2 dan tercatat DENIED',
    '{ok:false, code=AUTH2} + audit DENIED',
    v_res::text || '; audit=' || v_audit_count,
    v_res->>'ok' = 'false' AND v_res->>'code' = 'AUTH2' AND v_audit_count >= 1);

  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', v_owner, 'amr', jsonb_build_array(
      jsonb_build_object('method', 'password', 'timestamp', v_now)))::text, true);
  BEGIN
    PERFORM public.cashier_session_force_takeover(
      NULL, v_device_prefix || '-no-reason', 'Verify', 'ua', 'sql'
    );
    PERFORM pg_temp.catat(73, 'Force Takeover tanpa alasan ditolak',
      'SQLSTATE ARG01', 'Lolos tanpa exception', false);
  EXCEPTION WHEN SQLSTATE 'ARG01' THEN
    PERFORM pg_temp.catat(73, 'Force Takeover tanpa alasan ditolak',
      'SQLSTATE ARG01', 'ARG01: ' || SQLERRM, true);
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
    PERFORM pg_temp.catat(73, 'Force Takeover tanpa alasan ditolak',
      'SQLSTATE ARG01', v_state || ': ' || v_msg, false);
  END;

  SELECT current_epoch INTO v_epoch_before
  FROM public.cashier_session_guard WHERE id = true;
  v_res := public.cashier_session_force_takeover(
    'verify takeover tanpa sesi aktif', v_device_prefix || '-empty', 'Verify', 'ua', 'sql'
  );
  v_takeover_epoch := (v_res #>> '{data,epoch}')::BIGINT;
  SELECT active_session_id, current_epoch
  INTO v_guard_session, v_guard_epoch
  FROM public.cashier_session_guard WHERE id = true;
  SELECT count(*) INTO v_active_count
  FROM public.cashier_sessions WHERE status = 'ACTIVE';
  SELECT count(*) INTO v_actor_active_count
  FROM public.cashier_sessions WHERE user_id = v_owner AND status = 'ACTIVE';
  PERFORM pg_temp.catat(74, 'Takeover tanpa sesi aktif tidak membuat sesi pelaku',
    'ok=true, revoked_session_id=NULL, epoch naik 1, guard=NULL, tanpa sesi ACTIVE',
    v_res::text,
    v_res->>'ok' = 'true'
      AND v_res #> '{data,revoked_session_id}' = 'null'::jsonb
      AND v_takeover_epoch = v_epoch_before + 1
      AND v_guard_session IS NULL
      AND v_guard_epoch = v_takeover_epoch
      AND v_active_count = 0
      AND v_actor_active_count = 0);

  SELECT count(*) INTO v_audit_count
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_TAKEOVER'
    AND outcome = 'SUCCESS'
    AND actor_user_id = v_owner
    AND session_id IS NULL
    AND entity_id IS NULL
    AND reason = 'verify takeover tanpa sesi aktif'
    AND metadata->>'epoch_before' = v_epoch_before::text
    AND metadata->>'epoch_after' = v_takeover_epoch::text
    AND metadata->'revoked_session_id' = 'null'::jsonb;
  PERFORM pg_temp.catat(75, 'Audit takeover tanpa sesi aktif mencatat aktor, alasan, dan epoch',
    '>=1 baris audit dengan sesi dicabut NULL dan epoch sebelum/sesudah',
    'jumlah=' || v_audit_count, v_audit_count >= 1);

  PERFORM set_config('request.jwt.claims', '', true);
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  PERFORM pg_temp.catat(98, 'Blok uji Force Takeover',
    'seluruh uji takeover berjalan tanpa exception',
    v_state || ': ' || v_msg, false);
END $takeover_flow$;

-- Ringkasan jumlah gagal
INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT 99, 'RINGKASAN',
  '0 pemeriksaan gagal',
  count(*) FILTER (WHERE NOT lulus) || ' gagal dari ' || count(*),
  count(*) FILTER (WHERE NOT lulus) = 0
FROM _verifikasi;

SELECT pemeriksaan, hasil_diharapkan, hasil_aktual, lulus
FROM _verifikasi
ORDER BY urut;

ROLLBACK;
