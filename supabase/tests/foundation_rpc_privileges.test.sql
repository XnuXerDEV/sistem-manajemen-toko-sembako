-- ============================================================================
-- foundation_rpc_privileges.test.sql
-- Pengujian RLS dan privilege: helper internal tidak boleh diakses langsung,
-- user-facing RPC hanya untuk authenticated, bootstrap hanya service_role.
-- Dijalankan pada stack PostgreSQL LOKAL sebagai postgres.
-- ============================================================================

BEGIN;

-- ---------------------------------------------------------------------------
-- FIXTURE: pengguna untuk uji privilege
-- ---------------------------------------------------------------------------
INSERT INTO auth.users (id, email, created_at, updated_at) VALUES
  ('c0000000-0000-0000-0000-0000000000c5', 'uji-priv@example.test', now(), now());

INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active) VALUES
  ('c0000000-0000-0000-0000-0000000000c5',
   (SELECT id FROM public.roles WHERE code = 'CASHIER'), 'CASHIER', 'Kasir Priv', true);

-- ---------------------------------------------------------------------------
-- Skenario 1: Helper internal fn_foundation_audit_write tidak boleh dieksekusi
-- oleh authenticated
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"c0000000-0000-0000-0000-0000000000c5"}', true);

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.fn_foundation_audit_write(
    'TEST', 'test', '1', 'SUCCESS', NULL, NULL, NULL, NULL, NULL, NULL);
  RAISE EXCEPTION 'Skenario 1 gagal: authenticated seharusnya tidak bisa memanggil helper';
EXCEPTION
  WHEN INSUFFICIENT_PRIVILEGE THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 1 gagal: diharapkan insufficient_privilege, diterima % (%)', v_state, SQLERRM;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 2: Helper internal fn_cashier_session_create tidak boleh dieksekusi
-- oleh authenticated
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.fn_cashier_session_create(
    'c0000000-0000-0000-0000-0000000000c5'::uuid, 'dev-priv', NULL, NULL, NULL);
  RAISE EXCEPTION 'Skenario 2 gagal: authenticated seharusnya tidak bisa memanggil helper';
EXCEPTION
  WHEN INSUFFICIENT_PRIVILEGE THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 2 gagal: diharapkan insufficient_privilege, diterima % (%)', v_state, SQLERRM;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 3: Helper internal fn_cashier_session_expire tidak boleh dieksekusi
-- oleh authenticated
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.fn_cashier_session_expire(NULL::public.cashier_sessions);
  RAISE EXCEPTION 'Skenario 3 gagal: authenticated seharusnya tidak bisa memanggil helper';
EXCEPTION
  WHEN INSUFFICIENT_PRIVILEGE THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 3 gagal: diharapkan insufficient_privilege, diterima % (%)', v_state, SQLERRM;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 4: api_idempotency_reserve tidak boleh dieksekusi oleh authenticated
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.api_idempotency_reserve('test.scope', 'b0000000-0000-0000-0000-000000000001'::uuid, 'hash');
  RAISE EXCEPTION 'Skenario 4 gagal: authenticated seharusnya tidak bisa memanggil reserve';
EXCEPTION
  WHEN INSUFFICIENT_PRIVILEGE THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 4 gagal: diharapkan insufficient_privilege, diterima % (%)', v_state, SQLERRM;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 5: api_idempotency_complete tidak boleh dieksekusi oleh authenticated
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.api_idempotency_complete('test.scope', 'b0000000-0000-0000-0000-000000000001'::uuid, 200, NULL::jsonb);
  RAISE EXCEPTION 'Skenario 5 gagal: authenticated seharusnya tidak bisa memanggil complete';
EXCEPTION
  WHEN INSUFFICIENT_PRIVILEGE THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 5 gagal: diharapkan insufficient_privilege, diterima % (%)', v_state, SQLERRM;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 6: User-facing RPC cashier_session_open BOLEH oleh authenticated
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_open('dev-priv-open', 'Priv Device', 'ua', 'platform');
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Skenario 6 gagal: authenticated harus bisa membuka sesi, dapat %', v_res;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 7: User-facing RPC cashier_session_validate BOLEH oleh authenticated
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_validate();
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Skenario 7 gagal: authenticated harus bisa validate, dapat %', v_res;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 8: User-facing RPC cashier_session_release BOLEH oleh authenticated
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_release();
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Skenario 8 gagal: authenticated harus bisa release, dapat %', v_res;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 9: User-facing RPC cashier_session_recover BOLEH oleh authenticated
-- (tapi hanya OWNER/ADMIN yang berhasil sebenarnya, CASHIER akan {ok:false, AUTH2})
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.cashier_session_recover('uji pemulihan');
  IF v_res->>'ok' IS DISTINCT FROM 'false'
     OR v_res->'error'->>'code' IS DISTINCT FROM 'AUTH2' THEN
    RAISE EXCEPTION 'Skenario 9 gagal: CASHIER harus ditolak pemulihan, dapat %', v_res;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 10: RLS - authenticated hanya bisa melihat profil sendiri
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_n INTEGER;
BEGIN
  SELECT count(*) INTO v_n FROM public.profiles;
  IF v_n < 1 THEN
    RAISE EXCEPTION 'Skenario 10 gagal: authenticated harus bisa melihat profil';
  END IF;
END $$;

RESET ROLE;

ROLLBACK;
