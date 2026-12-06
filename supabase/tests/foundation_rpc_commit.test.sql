-- ============================================================================
-- foundation_rpc_commit.test.sql
-- Pengujian komit changes ketika RPC mengembalikan {ok:false} vs RAISE.
-- Dijalankan pada stack PostgreSQL LOKAL sebagai postgres.
-- ============================================================================

BEGIN;
INSERT INTO auth.users (id, email, created_at, updated_at) VALUES
  ('c0000000-0000-0000-0000-0000000000c4', 'uji-commit@example.test', now(), now());

INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active) VALUES
  ('c0000000-0000-0000-0000-0000000000c4',
   (SELECT id FROM public.roles WHERE code = 'CASHIER'), 'CASHIER', 'Kasir Commit Uji', true);
COMMIT;


-- Skenario 1: validate pada sesi expired -> {ok:false, SES03} + expire + audit terkomit
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"c0000000-0000-0000-0000-0000000000c4"}', true);
SELECT public.cashier_session_open('dev-commit-1', 'Commit Device', 'ua', 'platform');
COMMIT;

BEGIN;
UPDATE public.cashier_sessions
SET started_at = now() - INTERVAL '25 hours',
    expires_at = now() - INTERVAL '1 hour'
WHERE user_id = 'c0000000-0000-0000-0000-0000000000c4' AND status = 'ACTIVE';
COMMIT;

BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"c0000000-0000-0000-0000-0000000000c4"}', true);
DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_validate();
  IF v_res->>'ok' IS DISTINCT FROM 'false' OR v_res->'error'->>'code' IS DISTINCT FROM 'SES03' THEN
    RAISE EXCEPTION 'Skenario 1 gagal: %', v_res;
  END IF;
END $$;
COMMIT;


BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"c0000000-0000-0000-0000-0000000000c4"}', true);
DO $$
DECLARE
  v_status TEXT;
BEGIN
  SELECT status INTO v_status
  FROM public.cashier_sessions
  WHERE user_id = 'c0000000-0000-0000-0000-0000000000c4';
  IF v_status IS DISTINCT FROM 'EXPIRED' THEN
    RAISE EXCEPTION 'Skenario 1 verifikasi gagal: status=%', v_status;
  END IF;
END $$;
RESET ROLE;

DO $$
DECLARE
  v_active UUID;
  v_n INTEGER;
BEGIN
  SELECT active_session_id INTO v_active FROM public.cashier_session_guard WHERE id = true;
  IF v_active IS NOT NULL THEN
    RAISE EXCEPTION 'Skenario 1 guard gagal: active_session_id tidak NULL';
  END IF;
  SELECT count(*) INTO v_n FROM public.audit_logs WHERE action = 'CASHIER_SESSION_EXPIRE' AND outcome = 'SUCCESS' AND actor_user_id = 'c0000000-0000-0000-0000-0000000000c4';
  IF v_n < 1 THEN
    RAISE EXCEPTION 'Skenario 1 audit gagal: tidak ada audit expire';
  END IF;
END $$;
ROLLBACK;


-- Skenario 2: validate tanpa sesi -> SES01 RAISE -> rollback
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"c0000000-0000-0000-0000-0000000000c4"}', true);
DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.cashier_session_validate();
  RAISE EXCEPTION 'Skenario 2 gagal: seharusnya SES01';
EXCEPTION
  WHEN SQLSTATE 'SES01' THEN NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 2 gagal: diterima % (%)', v_state, SQLERRM;
END $$;
ROLLBACK;

BEGIN;
DO $$
DECLARE
  v_n INTEGER;
BEGIN
  SELECT count(*) INTO v_n FROM public.audit_logs WHERE action = 'CASHIER_SESSION_VALIDATE' AND actor_user_id = 'c0000000-0000-0000-0000-0000000000c4';
  IF v_n > 0 THEN
    RAISE EXCEPTION 'Skenario 2 verifikasi gagal: ada audit validate setelah rollback';
  END IF;
END $$;
ROLLBACK;


-- Skenario 3: IDE01 -> {ok:false} + audit DENIED terkomit
BEGIN;
SELECT set_config('request.jwt.claims', '{"sub":"c0000000-0000-0000-0000-0000000000c4"}', true);
DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.api_idempotency_reserve('commit.test', 'd0000000-0000-0000-0000-000000000001'::uuid, 'hash-a');
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Skenario 3 setup gagal: %', v_res; END IF;
END $$;
DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.api_idempotency_complete('commit.test', 'd0000000-0000-0000-0000-000000000001'::uuid, 200, '{}'::jsonb);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Skenario 3 setup gagal: %', v_res; END IF;
END $$;
DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.api_idempotency_reserve('commit.test', 'd0000000-0000-0000-0000-000000000001'::uuid, 'hash-b');
  IF v_res->>'ok' IS DISTINCT FROM 'false' OR v_res->'error'->>'code' IS DISTINCT FROM 'IDE01' THEN
    RAISE EXCEPTION 'Skenario 3 gagal: %', v_res;
  END IF;
END $$;
COMMIT;

BEGIN;
DO $$
DECLARE
  v_n INTEGER;
BEGIN
  SELECT count(*) INTO v_n FROM public.audit_logs WHERE action = 'IDEMPOTENCY_ANOMALY' AND outcome = 'DENIED' AND actor_user_id = 'c0000000-0000-0000-0000-0000000000c4';
  IF v_n < 1 THEN
    RAISE EXCEPTION 'Skenario 3 verifikasi gagal: tidak ada audit IDE01';
  END IF;
END $$;
ROLLBACK;


RESET ROLE;
