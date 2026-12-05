-- ============================================================================
-- foundation_rpc_ses02_audit.test.sql
-- Pengujian keputusan final pemilik: AUDIT SES02 SETIAP PERCOBAAN.
--   - Setiap percobaan yang mendeteksi anomali fencing menghasilkan audit
--     DENIED (action CASHIER_SESSION_FENCING_DENIED), TANPA deduplikasi:
--     percobaan berulang pada kondisi anomali yang sama menghasilkan beberapa
--     baris audit (satu per percobaan).
--   - Audit terkomit: respons {ok:false}, bukan RAISE, sehingga baris audit
--     bertahan setelah COMMIT dan terlihat oleh transaksi/koneksi berikutnya.
--   - Sesi yang sudah berakhir tetap ditolak SES02 dan tetap diaudit.
--   - Assert sukses TIDAK menghasilkan audit (tidak ada audit semu);
--     SES01 (tidak ada sesi aktif) tetap tanpa audit.
--
-- Dijalankan pada PostgreSQL LOKAL (database disposable) sebagai postgres:
--   psql -v ON_ERROR_STOP=1 -f supabase/tests/foundation_rpc_ses02_audit.test.sql
--
-- JALUR PEMANGGILAN (mengikuti hak eksekusi yang sesungguhnya):
--   cashier_session_open / cashier_session_validate
--       -> sebagai authenticated (RPC pengguna).
--   cashier_session_assert_active
--       -> sebagai kode server (pemilik fungsi) dengan klaim pengguna.
--          RPC ini hanya boleh dipanggil service_role; authenticated DITOLAK
--          (dibuktikan terpisah di foundation_rpc_sessions.test.sql Skenario 14
--          dan foundation_rpc_privileges.test.sql).
--
-- Tahan-jalankan-ulang: audit_logs bersifat append-only (tidak bisa dibersihkan),
-- sehingga id aktor dibuat acak pada setiap eksekusi dan epoch dihitung relatif
-- terhadap keadaan guard saat mulai. Test ini membersihkan guard miliknya di akhir.
-- ============================================================================

SELECT set_config('test.ses02.actor', gen_random_uuid()::text, false);

-- ---------------------------------------------------------------------------
-- FIXTURE: 1 kasir uji (id acak per eksekusi)
-- ---------------------------------------------------------------------------
BEGIN;

INSERT INTO auth.users (id, email, created_at, updated_at) VALUES (
  current_setting('test.ses02.actor')::uuid,
  'uji-ses02-' || current_setting('test.ses02.actor') || '@example.test',
  now(), now());

INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active) VALUES (
  current_setting('test.ses02.actor')::uuid,
  (SELECT id FROM public.roles WHERE code = 'CASHIER'),
  'CASHIER', 'Kasir Uji SES02', true);

COMMIT;

-- ---------------------------------------------------------------------------
-- PRAKONDISI: guard kosong. Catat epoch awal.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_active UUID;
BEGIN
  SELECT active_session_id INTO v_active
  FROM public.cashier_session_guard WHERE id = true;

  IF v_active IS NOT NULL THEN
    RAISE EXCEPTION 'Prakondisi gagal: masih ada sesi aktif (%)', v_active;
  END IF;
END $$;

SELECT set_config('test.ses02.epoch0',
  (SELECT current_epoch::text FROM public.cashier_session_guard WHERE id = true), false);

-- ---------------------------------------------------------------------------
-- SETUP: buka sesi A. Epoch harus epoch0 + 1.
-- ---------------------------------------------------------------------------
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.ses02.actor') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_open('dev-ses02', 'Ses02 Device', 'ua', 'uji');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR (v_res->'data'->>'epoch')::bigint
        IS DISTINCT FROM current_setting('test.ses02.epoch0')::bigint + 1 THEN
    RAISE EXCEPTION 'Setup gagal: buka sesi tidak sesuai, dapat %', v_res;
  END IF;
END $$;

COMMIT;

SELECT set_config('test.ses02.sid',
  (SELECT id::text FROM public.cashier_sessions
   WHERE user_id = current_setting('test.ses02.actor')::uuid AND status = 'ACTIVE'),
  false);

DO $$
BEGIN
  IF current_setting('test.ses02.sid') = '' THEN
    RAISE EXCEPTION 'Setup gagal: sesi aktif tidak ditemukan di database';
  END IF;

  IF (SELECT active_session_id::text FROM public.cashier_session_guard WHERE id = true)
       IS DISTINCT FROM current_setting('test.ses02.sid') THEN
    RAISE EXCEPTION 'Setup gagal: guard tidak menunjuk sesi uji';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- PERCOBAAN 1: epoch SALAH (klaim epoch0 + 2, aktual epoch0 + 1)
--   -> {ok:false, SES02} dengan code di level atas DAN di error bersarang
--   -> audit FENCING_DENIED (detection epoch_mismatch) terkomit = 1
-- ---------------------------------------------------------------------------
BEGIN;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.ses02.actor') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_assert_active(
    current_setting('test.ses02.sid')::uuid,
    current_setting('test.ses02.epoch0')::bigint + 2);

  IF v_res->>'ok' IS DISTINCT FROM 'false'
     OR v_res->>'code' IS DISTINCT FROM 'SES02'
     OR v_res->'error'->>'code' IS DISTINCT FROM 'SES02'
     OR v_res->>'message' IS NULL THEN
    RAISE EXCEPTION 'Percobaan 1 gagal: diharapkan {ok:false, code SES02 (datar + bersarang)}, dapat %', v_res;
  END IF;
END $$;

COMMIT;

DO $$
DECLARE
  v_n INTEGER;
BEGIN
  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_FENCING_DENIED'
    AND outcome = 'DENIED'
    AND actor_user_id = current_setting('test.ses02.actor')::uuid
    AND metadata->>'detection' = 'epoch_mismatch';

  IF v_n IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'Percobaan 1 gagal: audit epoch_mismatch=% (seharusnya 1, terkomit setelah COMMIT)', v_n;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- PERCOBAAN 2: kondisi anomali yang SAMA dicoba lagi
--   -> audit BARU (tanpa dedup): total epoch_mismatch = 2
-- ---------------------------------------------------------------------------
BEGIN;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.ses02.actor') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_assert_active(
    current_setting('test.ses02.sid')::uuid,
    current_setting('test.ses02.epoch0')::bigint + 2);

  IF v_res->>'ok' IS DISTINCT FROM 'false'
     OR v_res->>'code' IS DISTINCT FROM 'SES02' THEN
    RAISE EXCEPTION 'Percobaan 2 gagal: diharapkan {ok:false, SES02}, dapat %', v_res;
  END IF;
END $$;

COMMIT;

DO $$
DECLARE
  v_n INTEGER;
BEGIN
  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_FENCING_DENIED'
    AND outcome = 'DENIED'
    AND actor_user_id = current_setting('test.ses02.actor')::uuid
    AND metadata->>'detection' = 'epoch_mismatch';

  IF v_n IS DISTINCT FROM 2 THEN
    RAISE EXCEPTION 'Percobaan 2 gagal: audit epoch_mismatch=% (seharusnya 2 - tanpa dedup)', v_n;
  END IF;

  -- Penolakan SES02 tidak boleh mengubah status sesi.
  IF (SELECT status FROM public.cashier_sessions
      WHERE id = current_setting('test.ses02.sid')::uuid) IS DISTINCT FROM 'ACTIVE' THEN
    RAISE EXCEPTION 'Percobaan 2 gagal: sesi berubah status padahal jalur SES02 tidak boleh mengubah sesi';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- PERCOBAAN 3: assert SUKSES (epoch benar)
--   -> {ok:true} dan TIDAK menambah audit
-- ---------------------------------------------------------------------------
BEGIN;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.ses02.actor') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_assert_active(
    current_setting('test.ses02.sid')::uuid,
    current_setting('test.ses02.epoch0')::bigint + 1);

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'session_id'
        IS DISTINCT FROM current_setting('test.ses02.sid') THEN
    RAISE EXCEPTION 'Percobaan 3 gagal: seharusnya sukses, dapat %', v_res;
  END IF;
END $$;

COMMIT;

DO $$
DECLARE
  v_n INTEGER;
BEGIN
  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_FENCING_DENIED'
    AND actor_user_id = current_setting('test.ses02.actor')::uuid;

  IF v_n IS DISTINCT FROM 2 THEN
    RAISE EXCEPTION 'Percobaan 3 gagal: assert sukses menambah audit (total=%, seharusnya 2)', v_n;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- PERCOBAAN 4: validate() pada sesi ACTIVE milik sendiri yang tidak lagi
-- ditunjuk guard (anomali). Simulasi: penunjuk guard dikosongkan langsung.
--   -> {ok:false, SES02} + audit guard_mismatch + sesi di-EXPIRED-kan
-- ---------------------------------------------------------------------------
UPDATE public.cashier_session_guard SET active_session_id = NULL WHERE id = true;

BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.ses02.actor') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_validate();

  IF v_res->>'ok' IS DISTINCT FROM 'false'
     OR v_res->>'code' IS DISTINCT FROM 'SES02' THEN
    RAISE EXCEPTION 'Percobaan 4 gagal: diharapkan {ok:false, SES02}, dapat %', v_res;
  END IF;
END $$;

COMMIT;

DO $$
DECLARE
  v_status TEXT;
  v_n INTEGER;
  v_exp INTEGER;
BEGIN
  SELECT status INTO v_status FROM public.cashier_sessions
  WHERE id = current_setting('test.ses02.sid')::uuid;

  IF v_status IS DISTINCT FROM 'EXPIRED' THEN
    RAISE EXCEPTION 'Percobaan 4 gagal: status sesi=% (seharusnya EXPIRED)', v_status;
  END IF;

  IF (SELECT active_session_id FROM public.cashier_session_guard WHERE id = true) IS NOT NULL THEN
    RAISE EXCEPTION 'Percobaan 4 gagal: guard tidak kosong setelah perbaikan';
  END IF;

  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_FENCING_DENIED'
    AND outcome = 'DENIED'
    AND actor_user_id = current_setting('test.ses02.actor')::uuid
    AND metadata->>'detection' = 'guard_mismatch';

  IF v_n IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'Percobaan 4 gagal: audit guard_mismatch=% (seharusnya 1)', v_n;
  END IF;

  SELECT count(*) INTO v_exp
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_EXPIRE'
    AND outcome = 'SUCCESS'
    AND actor_user_id = current_setting('test.ses02.actor')::uuid;

  IF v_exp IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'Percobaan 4 gagal: audit EXPIRE=% (seharusnya 1)', v_exp;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- SETUP sesi B (epoch0 + 2), lalu ditutup langsung (guard masih menunjuknya)
-- ---------------------------------------------------------------------------
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.ses02.actor') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_open('dev-ses02', 'Ses02 Device', 'ua', 'uji');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR (v_res->'data'->>'epoch')::bigint
        IS DISTINCT FROM current_setting('test.ses02.epoch0')::bigint + 2 THEN
    RAISE EXCEPTION 'Setup sesi B gagal: dapat %', v_res;
  END IF;
END $$;

COMMIT;

SELECT set_config('test.ses02.sid',
  (SELECT id::text FROM public.cashier_sessions
   WHERE user_id = current_setting('test.ses02.actor')::uuid AND status = 'ACTIVE'),
  false);

UPDATE public.cashier_sessions
SET status = 'CLOSED', ended_at = now(), ended_by = current_setting('test.ses02.actor')::uuid
WHERE id = current_setting('test.ses02.sid')::uuid;

-- ---------------------------------------------------------------------------
-- PERCOBAAN 5: sesi sudah berakhir
--   -> assert tetap SES02 + audit session_not_active
--   -> validate() adalah SES01 dan TIDAK menambah audit
-- ---------------------------------------------------------------------------
BEGIN;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.ses02.actor') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_assert_active(
    current_setting('test.ses02.sid')::uuid,
    current_setting('test.ses02.epoch0')::bigint + 2);

  IF v_res->>'ok' IS DISTINCT FROM 'false'
     OR v_res->>'code' IS DISTINCT FROM 'SES02' THEN
    RAISE EXCEPTION 'Percobaan 5 gagal: sesi berakhir tetap SES02, dapat %', v_res;
  END IF;
END $$;

COMMIT;

BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.ses02.actor') || '"}', true);

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.cashier_session_validate();
  RAISE EXCEPTION 'Percobaan 5 gagal: tanpa sesi aktif seharusnya SES01';
EXCEPTION
  WHEN SQLSTATE 'SES01' THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Percobaan 5 gagal: diharapkan SES01, diterima % (%)', v_state, SQLERRM;
END $$;

ROLLBACK;

DO $$
DECLARE
  v_n INTEGER;
  v_na INTEGER;
BEGIN
  SELECT count(*) INTO v_na
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_FENCING_DENIED'
    AND actor_user_id = current_setting('test.ses02.actor')::uuid
    AND metadata->>'detection' = 'session_not_active';

  IF v_na IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'Percobaan 5 gagal: audit session_not_active=% (seharusnya 1)', v_na;
  END IF;

  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_FENCING_DENIED'
    AND actor_user_id = current_setting('test.ses02.actor')::uuid;

  IF v_n IS DISTINCT FROM 4 THEN
    RAISE EXCEPTION 'Percobaan 5 gagal: total audit=% (seharusnya 4; SES01 tidak boleh menambah audit)', v_n;
  END IF;
END $$;

-- Bersihkan penunjuk guard milik test ini
UPDATE public.cashier_session_guard SET active_session_id = NULL WHERE id = true;

-- ---------------------------------------------------------------------------
-- PERCOBAAN 6: id sesi TIDAK DIKENAL (probe)
--   -> SES02 + audit dengan session_id NULL (aman terhadap FK)
-- ---------------------------------------------------------------------------
BEGIN;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.ses02.actor') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_assert_active(
    '99999999-9999-9999-9999-999999999999'::uuid, 1);

  IF v_res->>'ok' IS DISTINCT FROM 'false'
     OR v_res->>'code' IS DISTINCT FROM 'SES02' THEN
    RAISE EXCEPTION 'Percobaan 6 gagal: diharapkan {ok:false, SES02}, dapat %', v_res;
  END IF;
END $$;

COMMIT;

DO $$
DECLARE
  v_n INTEGER;
  v_total INTEGER;
BEGIN
  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_FENCING_DENIED'
    AND outcome = 'DENIED'
    AND actor_user_id = current_setting('test.ses02.actor')::uuid
    AND session_id IS NULL
    AND entity_id = '99999999-9999-9999-9999-999999999999'
    AND metadata->>'detection' = 'session_not_found';

  IF v_n IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'Percobaan 6 gagal: audit session_not_found=% (seharusnya 1)', v_n;
  END IF;

  SELECT count(*) INTO v_total
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_FENCING_DENIED'
    AND outcome = 'DENIED'
    AND actor_user_id = current_setting('test.ses02.actor')::uuid;

  IF v_total IS DISTINCT FROM 5 THEN
    RAISE EXCEPTION 'Verifikasi akhir gagal: total audit FENCING_DENIED=% (seharusnya 5)', v_total;
  END IF;

  IF (SELECT active_session_id FROM public.cashier_session_guard WHERE id = true) IS NOT NULL THEN
    RAISE EXCEPTION 'Verifikasi akhir gagal: guard tidak bersih';
  END IF;
END $$;

-- Id aktor untuk verifikasi dari koneksi lain:
SELECT current_setting('test.ses02.actor') AS ses02_actor;
