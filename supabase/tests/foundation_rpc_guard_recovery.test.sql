-- ============================================================================
-- foundation_rpc_guard_recovery.test.sql
-- Pengujian keputusan final pemilik: PEMULIHAN GUARD (cashier_session_recover).
--   - Hanya OWNER/ADMIN (otorisasi dibaca dari tabel profiles di database).
--   - Alasan wajib.
--   - Tindakan tercatat di Audit Log (SUCCESS saat memulihkan, DENIED saat ditolak).
--   - Sesi lama TIDAK hidup kembali; epoch/fencing token tidak turun.
--   - Tidak bisa dipakai mengambil alih sesi AKTIF yang sehat tanpa jejak audit:
--     bila guard menunjuk sesi yang masih ACTIVE, recover tidak melakukan apa pun
--     (jalur pencabutan sesi aktif tetap Force Takeover, yang wajib bermethod
--     alasan + audit).
--
-- Dijalankan pada PostgreSQL LOKAL (database disposable) sebagai postgres:
--   psql -v ON_ERROR_STOP=1 -f supabase/tests/foundation_rpc_guard_recovery.test.sql
--
-- URUTAN TERHADAP TEST LAIN: test ini meng-COMMIT profil ADMIN/OWNER (aturan
-- bisnis: maksimal satu per peran). Jalankan test yang memakai ADMIN/OWNER di
-- dalam transaksinya (foundation_rpc_sessions, foundation_rpc_privileges)
-- SEBELUM test ini.
--
-- Tahan-jalankan-ulang: kasir dibuat acak per eksekusi; ADMIN/OWNER dipakai
-- ulang bila sudah ada (tidak bisa dihapus karena audit_logs append-only);
-- audit admin/owner diverifikasi dengan selisih sebelum-sesudah.
-- ============================================================================

SELECT set_config('test.rec.kasir',  gen_random_uuid()::text, false);
SELECT set_config('test.rec.kasir2', gen_random_uuid()::text, false);

SELECT set_config('test.rec.admin',
  COALESCE((SELECT user_id::text FROM public.profiles WHERE role_code = 'ADMIN' LIMIT 1),
           gen_random_uuid()::text), false);

SELECT set_config('test.rec.owner',
  COALESCE((SELECT user_id::text FROM public.profiles WHERE role_code = 'OWNER' LIMIT 1),
           gen_random_uuid()::text), false);

-- ---------------------------------------------------------------------------
-- FIXTURE
-- ---------------------------------------------------------------------------
BEGIN;

INSERT INTO auth.users (id, email, created_at, updated_at) VALUES
  (current_setting('test.rec.kasir')::uuid,
   'uji-rec-kasir-' || current_setting('test.rec.kasir') || '@example.test', now(), now()),
  (current_setting('test.rec.kasir2')::uuid,
   'uji-rec-kasir2-' || current_setting('test.rec.kasir2') || '@example.test', now(), now());

INSERT INTO auth.users (id, email, created_at, updated_at)
SELECT current_setting('test.rec.admin')::uuid, 'uji-rec-admin@example.test', now(), now()
WHERE NOT EXISTS (SELECT 1 FROM auth.users WHERE id = current_setting('test.rec.admin')::uuid);

INSERT INTO auth.users (id, email, created_at, updated_at)
SELECT current_setting('test.rec.owner')::uuid, 'uji-rec-owner@example.test', now(), now()
WHERE NOT EXISTS (SELECT 1 FROM auth.users WHERE id = current_setting('test.rec.owner')::uuid);

INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active) VALUES
  (current_setting('test.rec.kasir')::uuid,
   (SELECT id FROM public.roles WHERE code = 'CASHIER'), 'CASHIER', 'Kasir Uji Recover 1', true),
  (current_setting('test.rec.kasir2')::uuid,
   (SELECT id FROM public.roles WHERE code = 'CASHIER'), 'CASHIER', 'Kasir Uji Recover 2', true);

INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
SELECT current_setting('test.rec.admin')::uuid,
       (SELECT id FROM public.roles WHERE code = 'ADMIN'), 'ADMIN', 'Admin Uji Recover', true
WHERE NOT EXISTS (SELECT 1 FROM public.profiles WHERE user_id = current_setting('test.rec.admin')::uuid);

INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
SELECT current_setting('test.rec.owner')::uuid,
       (SELECT id FROM public.roles WHERE code = 'OWNER'), 'OWNER', 'Owner Uji Recover', true
WHERE NOT EXISTS (SELECT 1 FROM public.profiles WHERE user_id = current_setting('test.rec.owner')::uuid);

COMMIT;

-- ---------------------------------------------------------------------------
-- PRAKONDISI: guard kosong. Catat epoch awal dan jumlah audit RECOVER SUCCESS.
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

SELECT set_config('test.rec.epoch0',
  (SELECT current_epoch::text FROM public.cashier_session_guard WHERE id = true), false);

SELECT set_config('test.rec.admin_ok_before',
  (SELECT count(*)::text FROM public.audit_logs
   WHERE action = 'CASHIER_SESSION_RECOVER' AND outcome = 'SUCCESS'
     AND actor_user_id = current_setting('test.rec.admin')::uuid), false);

SELECT set_config('test.rec.owner_ok_before',
  (SELECT count(*)::text FROM public.audit_logs
   WHERE action = 'CASHIER_SESSION_RECOVER' AND outcome = 'SUCCESS'
     AND actor_user_id = current_setting('test.rec.owner')::uuid), false);

-- ---------------------------------------------------------------------------
-- LANGKAH 1: PENOLAKAN AKSES - CASHIER mencoba memulihkan
--   -> {ok:false, AUTH2} + audit RECOVER DENIED terkomit; guard tidak berubah
-- ---------------------------------------------------------------------------
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.rec.kasir') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_recover('kasir mencoba memulihkan');

  IF v_res->>'ok' IS DISTINCT FROM 'false'
     OR v_res->>'code' IS DISTINCT FROM 'AUTH2'
     OR v_res->'error'->>'code' IS DISTINCT FROM 'AUTH2' THEN
    RAISE EXCEPTION 'Langkah 1 gagal: diharapkan {ok:false, AUTH2}, dapat %', v_res;
  END IF;
END $$;

COMMIT;

DO $$
DECLARE
  v_n INTEGER;
BEGIN
  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_RECOVER' AND outcome = 'DENIED'
    AND actor_user_id = current_setting('test.rec.kasir')::uuid;

  IF v_n IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'Langkah 1 gagal: audit DENIED untuk kasir=% (seharusnya 1)', v_n;
  END IF;

  IF (SELECT active_session_id FROM public.cashier_session_guard WHERE id = true) IS NOT NULL THEN
    RAISE EXCEPTION 'Langkah 1 gagal: guard berubah padahal pemanggil ditolak';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- LANGKAH 2: PENOLAKAN AKSES - tanpa konteks login
--   -> AUTH1 (RAISE), tidak ada audit, tidak ada perubahan
-- ---------------------------------------------------------------------------
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '', true);

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.cashier_session_recover('tanpa login');
  RAISE EXCEPTION 'Langkah 2 gagal: seharusnya AUTH1';
EXCEPTION
  WHEN SQLSTATE 'AUTH1' THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Langkah 2 gagal: diharapkan AUTH1, diterima % (%)', v_state, SQLERRM;
END $$;

ROLLBACK;

-- ---------------------------------------------------------------------------
-- LANGKAH 3: ALASAN WAJIB - ADMIN tanpa alasan
--   -> ARG01 (RAISE), tidak ada audit RECOVER SUCCESS
-- ---------------------------------------------------------------------------
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.rec.admin') || '"}', true);

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.cashier_session_recover('   ');
  RAISE EXCEPTION 'Langkah 3 gagal: seharusnya ARG01';
EXCEPTION
  WHEN SQLSTATE 'ARG01' THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Langkah 3 gagal: diharapkan ARG01, diterima % (%)', v_state, SQLERRM;
END $$;

ROLLBACK;

DO $$
DECLARE
  v_n INTEGER;
BEGIN
  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_RECOVER' AND outcome = 'SUCCESS'
    AND actor_user_id = current_setting('test.rec.admin')::uuid;

  IF v_n::text IS DISTINCT FROM current_setting('test.rec.admin_ok_before') THEN
    RAISE EXCEPTION 'Langkah 3 gagal: alasan kosong masih menghasilkan tindakan/audit';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- LANGKAH 4: ADMIN recover saat tidak ada yang perlu dipulihkan
--   -> {ok:true, recovered:false}; tidak ada audit SUCCESS; guard tetap
-- ---------------------------------------------------------------------------
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.rec.admin') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_recover('tidak ada masalah');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'recovered' IS DISTINCT FROM 'false' THEN
    RAISE EXCEPTION 'Langkah 4 gagal: diharapkan {ok:true, recovered:false}, dapat %', v_res;
  END IF;
END $$;

COMMIT;

DO $$
DECLARE
  v_n INTEGER;
BEGIN
  IF (SELECT active_session_id FROM public.cashier_session_guard WHERE id = true) IS NOT NULL THEN
    RAISE EXCEPTION 'Langkah 4 gagal: guard berubah';
  END IF;

  IF (SELECT current_epoch FROM public.cashier_session_guard WHERE id = true)
       IS DISTINCT FROM current_setting('test.rec.epoch0')::bigint THEN
    RAISE EXCEPTION 'Langkah 4 gagal: epoch berubah';
  END IF;

  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_RECOVER' AND outcome = 'SUCCESS'
    AND actor_user_id = current_setting('test.rec.admin')::uuid;

  IF v_n::text IS DISTINCT FROM current_setting('test.rec.admin_ok_before') THEN
    RAISE EXCEPTION 'Langkah 4 gagal: tanpa pemulihan nyata tidak boleh ada audit SUCCESS';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- LANGKAH 5: kasir membuka sesi sehat (epoch0 + 1)
-- ---------------------------------------------------------------------------
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.rec.kasir') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_open('dev-rec-1', 'Recover Device 1', 'ua', 'uji');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR (v_res->'data'->>'epoch')::bigint
        IS DISTINCT FROM current_setting('test.rec.epoch0')::bigint + 1 THEN
    RAISE EXCEPTION 'Langkah 5 gagal: buka sesi tidak sesuai, dapat %', v_res;
  END IF;
END $$;

COMMIT;

SELECT set_config('test.rec.sid',
  (SELECT id::text FROM public.cashier_sessions
   WHERE user_id = current_setting('test.rec.kasir')::uuid AND status = 'ACTIVE'), false);

DO $$
BEGIN
  IF (SELECT active_session_id::text FROM public.cashier_session_guard WHERE id = true)
       IS DISTINCT FROM current_setting('test.rec.sid') THEN
    RAISE EXCEPTION 'Langkah 5 gagal: guard tidak menunjuk sesi kasir';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- LANGKAH 6: recover TIDAK boleh mencabut sesi AKTIF yang sehat
--   -> {ok:true, recovered:false}; guard, status sesi, dan akses kasir tetap
-- ---------------------------------------------------------------------------
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.rec.admin') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_recover('mencoba mencabut sesi sehat');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'recovered' IS DISTINCT FROM 'false'
     OR v_res->'data'->>'active_session_id'
        IS DISTINCT FROM current_setting('test.rec.sid') THEN
    RAISE EXCEPTION 'Langkah 6 gagal: sesi aktif tidak boleh dicabut oleh recover, dapat %', v_res;
  END IF;
END $$;

COMMIT;

DO $$
DECLARE
  v_n INTEGER;
BEGIN
  IF (SELECT active_session_id::text FROM public.cashier_session_guard WHERE id = true)
       IS DISTINCT FROM current_setting('test.rec.sid') THEN
    RAISE EXCEPTION 'Langkah 6 gagal: guard berubah oleh recover';
  END IF;

  IF (SELECT status FROM public.cashier_sessions WHERE id = current_setting('test.rec.sid')::uuid)
       IS DISTINCT FROM 'ACTIVE' THEN
    RAISE EXCEPTION 'Langkah 6 gagal: status sesi berubah oleh recover';
  END IF;

  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_RECOVER' AND outcome = 'SUCCESS'
    AND actor_user_id = current_setting('test.rec.admin')::uuid;

  IF v_n::text IS DISTINCT FROM current_setting('test.rec.admin_ok_before') THEN
    RAISE EXCEPTION 'Langkah 6 gagal: tidak boleh ada audit SUCCESS tanpa pemulihan';
  END IF;
END $$;

-- kasir masih dapat menggunakan sesinya (bukti sesi tidak dicabut)
BEGIN;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.rec.kasir') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_assert_active(
    current_setting('test.rec.sid')::uuid,
    current_setting('test.rec.epoch0')::bigint + 1);

  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Langkah 6 gagal: sesi kasir seharusnya tetap sah, dapat %', v_res;
  END IF;
END $$;

COMMIT;

-- ---------------------------------------------------------------------------
-- LANGKAH 7: kasir kedua terhalang (SES04) selama sesi sehat masih aktif
-- ---------------------------------------------------------------------------
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.rec.kasir2') || '"}', true);

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.cashier_session_open('dev-rec-2', 'Recover Device 2', 'ua', 'uji');
  RAISE EXCEPTION 'Langkah 7 gagal: seharusnya SES04';
EXCEPTION
  WHEN SQLSTATE 'SES04' THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Langkah 7 gagal: diharapkan SES04, diterima % (%)', v_state, SQLERRM;
END $$;

ROLLBACK;

-- ---------------------------------------------------------------------------
-- LANGKAH 8: SIMULASI GUARD MACET - sesi berakhir tetapi guard masih menunjuknya
-- ---------------------------------------------------------------------------
UPDATE public.cashier_sessions
SET status = 'CLOSED', ended_at = now(), ended_by = current_setting('test.rec.kasir')::uuid
WHERE id = current_setting('test.rec.sid')::uuid;

DO $$
BEGIN
  IF (SELECT active_session_id::text FROM public.cashier_session_guard WHERE id = true)
       IS DISTINCT FROM current_setting('test.rec.sid') THEN
    RAISE EXCEPTION 'Langkah 8 gagal: simulasi macet tidak terbentuk';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- LANGKAH 9: kondisi macet terbukti - kasir kedua masih terhalang (SES04)
-- ---------------------------------------------------------------------------
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.rec.kasir2') || '"}', true);

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.cashier_session_open('dev-rec-2', 'Recover Device 2', 'ua', 'uji');
  RAISE EXCEPTION 'Langkah 9 gagal: seharusnya SES04 saat guard macet';
EXCEPTION
  WHEN SQLSTATE 'SES04' THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Langkah 9 gagal: diharapkan SES04, diterima % (%)', v_state, SQLERRM;
END $$;

ROLLBACK;

-- ---------------------------------------------------------------------------
-- LANGKAH 10: PEMULIHAN BERHASIL - ADMIN dengan alasan
--   -> {ok:true, recovered:true}; guard kosong; epoch TIDAK berubah;
--      audit RECOVER SUCCESS terkomit
-- ---------------------------------------------------------------------------
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.rec.admin') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_recover('Guard menunjuk sesi yang sudah ditutup');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'recovered' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'recovered_session_id'
        IS DISTINCT FROM current_setting('test.rec.sid')
     OR (v_res->'data'->>'current_epoch')::bigint
        IS DISTINCT FROM current_setting('test.rec.epoch0')::bigint + 1 THEN
    RAISE EXCEPTION 'Langkah 10 gagal: pemulihan tidak sesuai, dapat %', v_res;
  END IF;
END $$;

COMMIT;

DO $$
DECLARE
  v_n INTEGER;
BEGIN
  IF (SELECT active_session_id FROM public.cashier_session_guard WHERE id = true) IS NOT NULL THEN
    RAISE EXCEPTION 'Langkah 10 gagal: guard tidak kosong setelah pemulihan';
  END IF;

  IF (SELECT current_epoch FROM public.cashier_session_guard WHERE id = true)
       IS DISTINCT FROM current_setting('test.rec.epoch0')::bigint + 1 THEN
    RAISE EXCEPTION 'Langkah 10 gagal: epoch berubah oleh pemulihan';
  END IF;

  IF (SELECT status FROM public.cashier_sessions WHERE id = current_setting('test.rec.sid')::uuid)
       IS DISTINCT FROM 'CLOSED' THEN
    RAISE EXCEPTION 'Langkah 10 gagal: status sesi lama berubah';
  END IF;

  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_RECOVER' AND outcome = 'SUCCESS'
    AND actor_user_id = current_setting('test.rec.admin')::uuid
    AND entity_id = current_setting('test.rec.sid')
    AND reason = 'Guard menunjuk sesi yang sudah ditutup';

  IF v_n < 1 THEN
    RAISE EXCEPTION 'Langkah 10 gagal: audit pemulihan tidak terekam (ditemukan %)', v_n;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- LANGKAH 11: SESI LAMA TIDAK HIDUP KEMBALI
--   validate -> SES01; assert -> {ok:false, SES02} + audit FENCING_DENIED
-- ---------------------------------------------------------------------------
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.rec.kasir') || '"}', true);

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.cashier_session_validate();
  RAISE EXCEPTION 'Langkah 11 gagal: sesi lama seharusnya tidak aktif (SES01)';
EXCEPTION
  WHEN SQLSTATE 'SES01' THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Langkah 11 gagal: diharapkan SES01, diterima % (%)', v_state, SQLERRM;
END $$;

ROLLBACK;

BEGIN;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.rec.kasir') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_assert_active(
    current_setting('test.rec.sid')::uuid,
    current_setting('test.rec.epoch0')::bigint + 1);

  IF v_res->>'ok' IS DISTINCT FROM 'false'
     OR v_res->>'code' IS DISTINCT FROM 'SES02' THEN
    RAISE EXCEPTION 'Langkah 11 gagal: token lama seharusnya SES02, dapat %', v_res;
  END IF;
END $$;

COMMIT;

DO $$
DECLARE
  v_n INTEGER;
BEGIN
  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_FENCING_DENIED' AND outcome = 'DENIED'
    AND actor_user_id = current_setting('test.rec.kasir')::uuid
    AND session_id = current_setting('test.rec.sid')::uuid;

  IF v_n IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'Langkah 11 gagal: audit penolakan token lama=% (seharusnya 1)', v_n;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- LANGKAH 12: FENCING TETAP AMAN - sesi baru mendapat epoch lebih tinggi
--   (epoch0 + 2), token lama tetap ditolak
-- ---------------------------------------------------------------------------
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.rec.kasir2') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_open('dev-rec-2', 'Recover Device 2', 'ua', 'uji');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR (v_res->'data'->>'epoch')::bigint
        IS DISTINCT FROM current_setting('test.rec.epoch0')::bigint + 2 THEN
    RAISE EXCEPTION 'Langkah 12 gagal: epoch sesi baru tidak lebih tinggi, dapat %', v_res;
  END IF;

  v_res := public.cashier_session_release();

  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Langkah 12 gagal: release sesi baru gagal, dapat %', v_res;
  END IF;
END $$;

COMMIT;

BEGIN;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.rec.kasir') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_assert_active(
    current_setting('test.rec.sid')::uuid,
    current_setting('test.rec.epoch0')::bigint + 2);

  IF v_res->>'ok' IS DISTINCT FROM 'false'
     OR v_res->>'code' IS DISTINCT FROM 'SES02' THEN
    RAISE EXCEPTION 'Langkah 12 gagal: token lama dengan epoch baru seharusnya SES02, dapat %', v_res;
  END IF;
END $$;

COMMIT;

DO $$
BEGIN
  IF (SELECT active_session_id FROM public.cashier_session_guard WHERE id = true) IS NOT NULL THEN
    RAISE EXCEPTION 'Langkah 12 gagal: guard tidak kosong setelah release';
  END IF;

  IF (SELECT current_epoch FROM public.cashier_session_guard WHERE id = true)
       IS DISTINCT FROM current_setting('test.rec.epoch0')::bigint + 2 THEN
    RAISE EXCEPTION 'Langkah 12 gagal: epoch guard tidak konsisten';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- LANGKAH 13: OWNER juga berwenang memulihkan
-- ---------------------------------------------------------------------------
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.rec.kasir') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_open('dev-rec-1', 'Recover Device 1', 'ua', 'uji');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR (v_res->'data'->>'epoch')::bigint
        IS DISTINCT FROM current_setting('test.rec.epoch0')::bigint + 3 THEN
    RAISE EXCEPTION 'Langkah 13 gagal: buka sesi tidak sesuai, dapat %', v_res;
  END IF;
END $$;

COMMIT;

UPDATE public.cashier_sessions
SET status = 'CLOSED', ended_at = now(), ended_by = current_setting('test.rec.kasir')::uuid
WHERE user_id = current_setting('test.rec.kasir')::uuid AND status = 'ACTIVE';

BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"' || current_setting('test.rec.owner') || '"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_recover('Pemulihan oleh pemilik');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'recovered' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Langkah 13 gagal: OWNER harus bisa memulihkan, dapat %', v_res;
  END IF;
END $$;

COMMIT;

DO $$
DECLARE
  v_n INTEGER;
BEGIN
  IF (SELECT active_session_id FROM public.cashier_session_guard WHERE id = true) IS NOT NULL THEN
    RAISE EXCEPTION 'Langkah 13 gagal: guard tidak kosong';
  END IF;

  IF (SELECT count(*) FROM public.cashier_sessions
      WHERE status = 'ACTIVE'
        AND user_id IN (current_setting('test.rec.kasir')::uuid, current_setting('test.rec.kasir2')::uuid)) <> 0 THEN
    RAISE EXCEPTION 'Langkah 13 gagal: masih ada sesi uji yang aktif';
  END IF;

  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_RECOVER' AND outcome = 'SUCCESS'
    AND actor_user_id = current_setting('test.rec.owner')::uuid
    AND reason = 'Pemulihan oleh pemilik';

  IF v_n < 1 THEN
    RAISE EXCEPTION 'Langkah 13 gagal: audit pemulihan OWNER tidak terekam (ditemukan %)', v_n;
  END IF;
END $$;

-- Id aktor untuk verifikasi dari koneksi lain:
SELECT current_setting('test.rec.kasir')  AS rec_kasir,
       current_setting('test.rec.kasir2') AS rec_kasir2,
       current_setting('test.rec.admin')  AS rec_admin,
       current_setting('test.rec.owner')  AS rec_owner;
