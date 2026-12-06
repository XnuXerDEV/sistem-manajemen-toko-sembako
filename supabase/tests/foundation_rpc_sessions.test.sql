-- ============================================================================
-- foundation_rpc_sessions.test.sql
-- Pengujian RPC sesi kasir & fencing token epoch dengan structured JSONB result.
-- Dijalankan pada stack PostgreSQL LOKAL sebagai postgres.
-- Skenario:
--   1.  Kasir A buka sesi pertama          -> {ok:true, epoch 1} + guard + audit
--   2.  Tanpa konteks autentikasi          -> AUTH1
--   3.  Kasir B buka saat ada sesi aktif   -> SES04
--   4.  Kasir A validate                   -> {ok:true, epoch 1}
--   5.  Kasir B coba Force Takeover        -> {ok:false, AUTH2} + audit DENIED
--   6.  Admin takeover tanpa alasan        -> ARG01
--   6b. Admin takeover tanpa klaim amr     -> {ok:false, AUTH3} + audit DENIED, sesi lama tetap
--   6c. Admin takeover, login > 5 menit    -> {ok:false, AUTH3}
--   6d. Admin takeover, amr bukan password -> {ok:false, AUTH3}
--   7.  Admin takeover dengan alasan       -> {ok:true} + sesi lama REVOKED + sesi baru
--       (login password baru saja, klaim amr segar)
--   8.  Klien lama assert_active           -> {ok:false, SES02} + audit DENIED
--   9.  Klien baru assert_active           -> {ok:true} (epoch 2)
--   10. Kasir A validate setelah revoked   -> SES01
--   11. Admin release sesi sendiri         -> {ok:true} + CLOSED + guard kosong
--   12. Admin validate setelah release     -> SES01
--   13. Kadaluarsa malas                   -> {ok:false, SES03} + status EXPIRED + audit komit
--   14. authenticated ditolak memanggil    -> insufficient_privilege
--       assert_active & helper internal
-- ============================================================================

BEGIN;


-- ---------------------------------------------------------------------------
-- FIXTURE: kasir A, kasir B, admin, owner
-- ---------------------------------------------------------------------------
INSERT INTO auth.users (id, email, created_at, updated_at) VALUES
  ('a0000000-0000-0000-0000-0000000000a1', 'uji-kasir-a@example.test', now(), now()),
  ('a0000000-0000-0000-0000-0000000000a2', 'uji-kasir-b@example.test', now(), now()),
  ('a0000000-0000-0000-0000-0000000000ad', 'uji-admin@example.test',   now(), now()),
  ('a0000000-0000-0000-0000-0000000000f1', 'uji-owner@example.test',   now(), now());

INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active) VALUES
  ('a0000000-0000-0000-0000-0000000000a1',
   (SELECT id FROM public.roles WHERE code = 'CASHIER'), 'CASHIER', 'Kasir Uji A', true),
  ('a0000000-0000-0000-0000-0000000000a2',
   (SELECT id FROM public.roles WHERE code = 'CASHIER'), 'CASHIER', 'Kasir Uji B', true),
  ('a0000000-0000-0000-0000-0000000000ad',
   (SELECT id FROM public.roles WHERE code = 'ADMIN'), 'ADMIN', 'Admin Uji', true),
  ('a0000000-0000-0000-0000-0000000000f1',
   (SELECT id FROM public.roles WHERE code = 'OWNER'), 'OWNER', 'Owner Uji', true);

-- ---------------------------------------------------------------------------
-- Skenario 1: Kasir A buka sesi pertama -> {ok:true, epoch 1}
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000a1"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_open('test-device-a', 'Kasir 1', 'ua-uji', 'uji');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'epoch' IS DISTINCT FROM '1'
     OR v_res->'data'->>'session_id' IS NULL THEN
    RAISE EXCEPTION 'Skenario 1 gagal: buka sesi pertama tidak sesuai, dapat %', v_res;
  END IF;
END $$;

RESET ROLE;

DO $$
DECLARE
  v_epoch BIGINT;
  v_active UUID;
  v_by UUID;
  v_open INTEGER;
BEGIN
  SELECT current_epoch, active_session_id, updated_by
  INTO v_epoch, v_active, v_by
  FROM public.cashier_session_guard WHERE id = true;

  IF v_epoch IS DISTINCT FROM 1
     OR v_active IS NULL
     OR v_by IS DISTINCT FROM 'a0000000-0000-0000-0000-0000000000a1' THEN
    RAISE EXCEPTION 'Skenario 1 gagal: guard tidak sesuai (epoch=%)', v_epoch;
  END IF;

  SELECT count(*) INTO v_open
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_OPEN' AND outcome = 'SUCCESS';

  IF v_open < 1 THEN
    RAISE EXCEPTION 'Skenario 1 gagal: audit buka sesi tidak terekam';
  END IF;
END $$;


-- ---------------------------------------------------------------------------
-- Skenario 2: Tanpa konteks autentikasi -> AUTH1
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '', true);

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.cashier_session_open('test-device-x', 'Anon', NULL, NULL);
  RAISE EXCEPTION 'Skenario 2 gagal: seharusnya AUTH1';
EXCEPTION
  WHEN SQLSTATE 'AUTH1' THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 2 gagal: diharapkan AUTH1, diterima % (%)', v_state, SQLERRM;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 3: Kasir B buka saat ada sesi aktif -> SES04
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000a2"}', true);

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.cashier_session_open('test-device-b', 'Kasir 2', NULL, NULL);
  RAISE EXCEPTION 'Skenario 3 gagal: seharusnya SES04';
EXCEPTION
  WHEN SQLSTATE 'SES04' THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 3 gagal: diharapkan SES04, diterima % (%)', v_state, SQLERRM;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 4: Kasir A validate -> {ok:true, epoch 1}
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000a1"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_validate();

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'epoch' IS DISTINCT FROM '1'
     OR (v_res->'data'->>'seconds_remaining')::bigint <= 0 THEN
    RAISE EXCEPTION 'Skenario 4 gagal: hasil validate tidak sesuai, dapat %', v_res;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 5: Kasir B coba Force Takeover -> {ok:false, AUTH2} + audit DENIED
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000a2"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_force_takeover(
    'percobaan tidak sah', 'test-device-b', 'Kasir 2', NULL, NULL);

  IF v_res->>'ok' IS DISTINCT FROM 'false'
     OR v_res->'error'->>'code' IS DISTINCT FROM 'AUTH2' THEN
    RAISE EXCEPTION 'Skenario 5 gagal: diharapkan {ok:false, AUTH2}, dapat %', v_res;
  END IF;
END $$;

RESET ROLE;

DO $$
DECLARE
  v_n INTEGER;
BEGIN
  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_TAKEOVER' AND outcome = 'DENIED';

  IF v_n < 1 THEN
    RAISE EXCEPTION 'Skenario 5 gagal: audit percobaan tidak sah tidak terekam';
  END IF;
END $$;


-- ---------------------------------------------------------------------------
-- Skenario 6: Admin takeover tanpa alasan -> ARG01
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000ad"}', true);

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.cashier_session_force_takeover(
    '   ', 'test-device-admin', 'Kasir Admin', NULL, NULL);
  RAISE EXCEPTION 'Skenario 6 gagal: seharusnya ARG01';
EXCEPTION
  WHEN SQLSTATE 'ARG01' THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 6 gagal: diharapkan ARG01, diterima % (%)', v_state, SQLERRM;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 6b-6d: autentikasi ulang wajib (AUTH3)
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_res JSONB;
  v_now BIGINT := floor(extract(epoch FROM now()))::BIGINT;
  v_case RECORD;
BEGIN
  FOR v_case IN
    SELECT * FROM (VALUES
      ('6b', '{"sub":"a0000000-0000-0000-0000-0000000000ad"}'::jsonb),
      ('6c', jsonb_build_object('sub','a0000000-0000-0000-0000-0000000000ad',
               'amr', jsonb_build_array(jsonb_build_object('method','password','timestamp', v_now - 301)))),
      ('6d', jsonb_build_object('sub','a0000000-0000-0000-0000-0000000000ad',
               'amr', jsonb_build_array(jsonb_build_object('method','otp','timestamp', v_now))))
    ) AS t(label, claims)
  LOOP
    PERFORM set_config('request.jwt.claims', v_case.claims::text, true);
    v_res := public.cashier_session_force_takeover(
      'Sesi kasir tertinggal terbuka di akhir hari',
      'test-device-admin', 'Kasir Admin', 'ua-uji', 'uji');

    IF v_res->>'ok' IS DISTINCT FROM 'false'
       OR v_res->>'code' IS DISTINCT FROM 'AUTH3'
       OR v_res->'error'->>'code' IS DISTINCT FROM 'AUTH3' THEN
      RAISE EXCEPTION 'Skenario % gagal: diharapkan {ok:false, AUTH3}, dapat %', v_case.label, v_res;
    END IF;
  END LOOP;
END $$;

RESET ROLE;

DO $$
DECLARE
  v_n INTEGER;
  v_status TEXT;
BEGIN
  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_TAKEOVER' AND outcome = 'DENIED'
    AND actor_user_id = 'a0000000-0000-0000-0000-0000000000ad';

  IF v_n < 3 THEN
    RAISE EXCEPTION 'Skenario 6b-6d gagal: audit DENIED AUTH3 kurang dari 3 (dapat %)', v_n;
  END IF;

  SELECT status INTO v_status
  FROM public.cashier_sessions
  WHERE user_id = 'a0000000-0000-0000-0000-0000000000a1' AND epoch = 1;

  IF v_status IS DISTINCT FROM 'ACTIVE' THEN
    RAISE EXCEPTION 'Skenario 6b-6d gagal: sesi kasir A seharusnya tetap ACTIVE, dapat %', v_status;
  END IF;
END $$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object(
    'sub', 'a0000000-0000-0000-0000-0000000000ad',
    'amr', jsonb_build_array(jsonb_build_object(
      'method', 'password',
      'timestamp', floor(extract(epoch FROM now()))::BIGINT - 30))
  )::text, true);

-- ---------------------------------------------------------------------------
-- Skenario 7: Admin takeover dengan alasan -> {ok:true} + revoke + sesi baru (epoch 2)
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_force_takeover(
    'Sesi kasir tertinggal terbuka di akhir hari',
    'test-device-admin', 'Kasir Admin', 'ua-uji', 'uji');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR (v_res->'data'->'session'->>'epoch') IS DISTINCT FROM '2'
     OR (v_res->'data'->'session'->>'session_id') IS NULL THEN
    RAISE EXCEPTION 'Skenario 7 gagal: hasil takeover tidak sesuai, dapat %', v_res;
  END IF;
END $$;

RESET ROLE;

DO $$
DECLARE
  v_status TEXT;
  v_reason TEXT;
  v_epoch BIGINT;
  v_active UUID;
  v_owner UUID;
  v_n INTEGER;
BEGIN
  SELECT status, revocation_reason INTO v_status, v_reason
  FROM public.cashier_sessions
  WHERE user_id = 'a0000000-0000-0000-0000-0000000000a1' AND epoch = 1;

  IF v_status IS DISTINCT FROM 'REVOKED'
     OR v_reason IS DISTINCT FROM 'Sesi kasir tertinggal terbuka di akhir hari' THEN
    RAISE EXCEPTION 'Skenario 7 gagal: sesi lama tidak REVOKED (% / %)', v_status, v_reason;
  END IF;

  SELECT current_epoch, active_session_id INTO v_epoch, v_active
  FROM public.cashier_session_guard WHERE id = true;

  IF v_epoch IS DISTINCT FROM 2 OR v_active IS NULL THEN
    RAISE EXCEPTION 'Skenario 7 gagal: guard tidak sesuai (epoch=%)', v_epoch;
  END IF;

  SELECT user_id INTO v_owner FROM public.cashier_sessions WHERE id = v_active;

  IF v_owner IS DISTINCT FROM 'a0000000-0000-0000-0000-0000000000ad' THEN
    RAISE EXCEPTION 'Skenario 7 gagal: sesi baru bukan milik admin';
  END IF;

  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_TAKEOVER' AND outcome = 'SUCCESS';

  IF v_n < 1 THEN
    RAISE EXCEPTION 'Skenario 7 gagal: audit takeover tidak terekam';
  END IF;
END $$;


-- ---------------------------------------------------------------------------
-- Skenario 8: Klien lama (kasir A, epoch 1) assert_active
--   -> {ok:false, SES02} + audit FENCING_DENIED (keputusan final pemilik:
--      setiap percobaan anomali diaudit, tanpa dedup)
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000a1"}', true);

DO $$
DECLARE
  v_old UUID;
  v_res JSONB;
  v_before INTEGER;
  v_after INTEGER;
BEGIN
  SELECT id INTO v_old
  FROM public.cashier_sessions
  WHERE user_id = 'a0000000-0000-0000-0000-0000000000a1' AND epoch = 1;

  SELECT count(*) INTO v_before
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_FENCING_DENIED' AND outcome = 'DENIED';

  v_res := public.cashier_session_assert_active(v_old, 1);

  IF v_res->>'ok' IS DISTINCT FROM 'false'
     OR v_res->'error'->>'code' IS DISTINCT FROM 'SES02' THEN
    RAISE EXCEPTION 'Skenario 8 gagal: diharapkan {ok:false, SES02}, dapat %', v_res;
  END IF;

  SELECT count(*) INTO v_after
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_FENCING_DENIED' AND outcome = 'DENIED';

  IF v_after <= v_before THEN
    RAISE EXCEPTION 'Skenario 8 gagal: audit FENCING_DENIED tidak terekam';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 9: Klien baru (admin, epoch 2) assert_active -> {ok:true}
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000ad"}', true);

DO $$
DECLARE
  v_new UUID;
  v_res JSONB;
BEGIN
  SELECT id INTO v_new
  FROM public.cashier_sessions
  WHERE user_id = 'a0000000-0000-0000-0000-0000000000ad' AND epoch = 2;

  v_res := public.cashier_session_assert_active(v_new, 2);

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'session_id' IS DISTINCT FROM v_new::text
     OR v_res->'data'->>'epoch' IS DISTINCT FROM '2' THEN
    RAISE EXCEPTION 'Skenario 9 gagal: assert tidak sesuai, dapat %', v_res;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 10: Kasir A validate setelah sesinya direvoke -> SES01
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000a1"}', true);

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.cashier_session_validate();
  RAISE EXCEPTION 'Skenario 10 gagal: seharusnya SES01';
EXCEPTION
  WHEN SQLSTATE 'SES01' THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 10 gagal: diharapkan SES01, diterima % (%)', v_state, SQLERRM;
END $$;


-- ---------------------------------------------------------------------------
-- Skenario 11: Admin release sesi sendiri -> {ok:true} + CLOSED + guard kosong
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000ad"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_release();

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'status' IS DISTINCT FROM 'CLOSED'
     OR v_res->'data'->>'released_session_id' IS NULL THEN
    RAISE EXCEPTION 'Skenario 11 gagal: hasil release tidak sesuai, dapat %', v_res;
  END IF;
END $$;

RESET ROLE;

DO $$
DECLARE
  v_active UUID;
  v_closed TEXT;
  v_n INTEGER;
BEGIN
  SELECT active_session_id INTO v_active
  FROM public.cashier_session_guard WHERE id = true;

  IF v_active IS NOT NULL THEN
    RAISE EXCEPTION 'Skenario 11 gagal: guard masih menunjuk sesi aktif';
  END IF;

  SELECT status INTO v_closed
  FROM public.cashier_sessions
  WHERE user_id = 'a0000000-0000-0000-0000-0000000000ad' AND epoch = 2;

  IF v_closed IS DISTINCT FROM 'CLOSED' THEN
    RAISE EXCEPTION 'Skenario 11 gagal: status sesi=%', v_closed;
  END IF;

  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_RELEASE' AND outcome = 'SUCCESS';

  IF v_n < 1 THEN
    RAISE EXCEPTION 'Skenario 11 gagal: audit release tidak terekam';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 12: Admin validate setelah release -> SES01
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000ad"}', true);

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.cashier_session_validate();
  RAISE EXCEPTION 'Skenario 12 gagal: seharusnya SES01';
EXCEPTION
  WHEN SQLSTATE 'SES01' THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 12 gagal: diharapkan SES01, diterima % (%)', v_state, SQLERRM;
END $$;


-- ---------------------------------------------------------------------------
-- Skenario 13: Kadaluarsa malas -> {ok:false, SES03} + status EXPIRED + audit komit
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000a1"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_open('test-device-a', 'Kasir 1', 'ua-uji', 'uji');

  IF v_res->'data'->>'epoch' IS DISTINCT FROM '3' THEN
    RAISE EXCEPTION 'Skenario 13a gagal: epoch seharusnya 3, dapat %', v_res->'data'->>'epoch';
  END IF;
END $$;

RESET ROLE;

UPDATE public.cashier_sessions
SET started_at = now() - INTERVAL '25 hours',
    expires_at = now() - INTERVAL '1 hour'
WHERE user_id = 'a0000000-0000-0000-0000-0000000000a1' AND epoch = 3;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000a1"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_validate();

  IF v_res->>'ok' IS DISTINCT FROM 'false'
     OR v_res->'error'->>'code' IS DISTINCT FROM 'SES03' THEN
    RAISE EXCEPTION 'Skenario 13b gagal: diharapkan {ok:false, SES03}, dapat %', v_res;
  END IF;
END $$;

RESET ROLE;

DO $$
DECLARE
  v_status TEXT;
  v_active UUID;
  v_n INTEGER;
BEGIN
  SELECT status INTO v_status
  FROM public.cashier_sessions
  WHERE user_id = 'a0000000-0000-0000-0000-0000000000a1' AND epoch = 3;

  IF v_status IS DISTINCT FROM 'EXPIRED' THEN
    RAISE EXCEPTION 'Skenario 13 gagal: status=% (seharusnya EXPIRED)', v_status;
  END IF;

  SELECT active_session_id INTO v_active
  FROM public.cashier_session_guard WHERE id = true;

  IF v_active IS NOT NULL THEN
    RAISE EXCEPTION 'Skenario 13 gagal: guard masih menunjuk sesi aktif';
  END IF;

  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_EXPIRE' AND outcome = 'SUCCESS';

  IF v_n < 1 THEN
    RAISE EXCEPTION 'Skenario 13 gagal: audit kadaluarsa tidak terekam';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 14: authenticated DITOLAK memanggil assert_active & helper
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000a2"}', true);

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.cashier_session_assert_active(
    '00000000-0000-0000-0000-000000000000'::uuid, 1);
  RAISE EXCEPTION 'Skenario 14a gagal: authenticated seharusnya ditolak';
EXCEPTION
  WHEN INSUFFICIENT_PRIVILEGE THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 14a gagal: diharapkan insufficient_privilege, diterima % (%)', v_state, SQLERRM;
END $$;

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.fn_cashier_session_create(
    'a0000000-0000-0000-0000-0000000000a2'::uuid, 'dev-x', NULL, NULL, NULL);
  RAISE EXCEPTION 'Skenario 14b gagal: authenticated seharusnya ditolak';
EXCEPTION
  WHEN INSUFFICIENT_PRIVILEGE THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 14b gagal: diharapkan insufficient_privilege, diterima % (%)', v_state, SQLERRM;
END $$;

RESET ROLE;

ROLLBACK;
