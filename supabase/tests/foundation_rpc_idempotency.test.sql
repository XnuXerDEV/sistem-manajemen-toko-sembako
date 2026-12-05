-- ============================================================================
-- foundation_rpc_idempotency.test.sql
-- Pengujian RPC primitif idempotensi dengan structured JSONB result.
-- Dijalankan pada stack PostgreSQL LOKAL sebagai postgres.
-- Skenario:
--   0. Tanpa konteks autentikasi                -> AUTH1
--   1. Reserve pertama                          -> {ok:true, data:{result:"RESERVED"}}
--   2. Complete                                 -> {ok:true, data:{result:"COMPLETED"}}
--   3. Reserve ulang key & hash sama            -> {ok:true, data:{result:"REPLAYED", ...}}
--   4. Reserve key sama, hash BEDA              -> {ok:false, error:{code:"IDE01"}} + audit DENIED terkomit
--   5. Aktor berbeda, key sama                  -> {ok:true, data:{result:"RESERVED"}}
--   6. Complete tanpa reservasi                 -> IDE03 (RAISE)
--   7. Reserve ulang saat PROCESSING            -> IDE02 (RAISE)
--   8. FAILED direset                           -> {ok:true, data:{result:"RESERVED"}}
--   9. authenticated DITOLAK memanggil langsung -> insufficient_privilege
-- ============================================================================

BEGIN;


-- ---------------------------------------------------------------------------
-- FIXTURE: 2 pengguna CASHIER uji
-- ---------------------------------------------------------------------------
INSERT INTO auth.users (id, email, created_at, updated_at) VALUES
  ('a0000000-0000-0000-0000-0000000000a1', 'uji-kasir-a@example.test', now(), now()),
  ('a0000000-0000-0000-0000-0000000000a2', 'uji-kasir-b@example.test', now(), now());

INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active) VALUES
  ('a0000000-0000-0000-0000-0000000000a1',
   (SELECT id FROM public.roles WHERE code = 'CASHIER'), 'CASHIER', 'Kasir Uji A', true),
  ('a0000000-0000-0000-0000-0000000000a2',
   (SELECT id FROM public.roles WHERE code = 'CASHIER'), 'CASHIER', 'Kasir Uji B', true);

-- ---------------------------------------------------------------------------
-- Skenario 0: Tanpa konteks autentikasi -> AUTH1
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims', '', true);

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.api_idempotency_reserve(
    'pos.create_sale', 'b0000000-0000-0000-0000-000000000009', 'hash-x');
  RAISE EXCEPTION 'Skenario 0 gagal: seharusnya AUTH1';
EXCEPTION
  WHEN SQLSTATE 'AUTH1' THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 0 gagal: diharapkan AUTH1, diterima % (%)', v_state, SQLERRM;
END $$;


-- ---------------------------------------------------------------------------
-- Skenario 1: Aktor A reserve pertama -> {ok:true, data:{result:"RESERVED"}}
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000a1"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.api_idempotency_reserve(
    'pos.create_sale', 'b0000000-0000-0000-0000-000000000001', 'hash-a-1');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'result' IS DISTINCT FROM 'RESERVED' THEN
    RAISE EXCEPTION 'Skenario 1 gagal: diharapkan {ok:true, result:RESERVED}, dapat %', v_res;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 2: Complete -> {ok:true, data:{result:"COMPLETED"}}
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.api_idempotency_complete(
    'pos.create_sale', 'b0000000-0000-0000-0000-000000000001', 200, '{"x":1}'::jsonb);

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'result' IS DISTINCT FROM 'COMPLETED' THEN
    RAISE EXCEPTION 'Skenario 2 gagal: diharapkan {ok:true, result:COMPLETED}, dapat %', v_res;
  END IF;
END $$;

DO $$
DECLARE
  v_status TEXT;
  v_body JSONB;
BEGIN
  SELECT status, response_body INTO v_status, v_body
  FROM public.api_idempotency
  WHERE actor_user_id = 'a0000000-0000-0000-0000-0000000000a1'
    AND scope = 'pos.create_sale'
    AND idempotency_key = 'b0000000-0000-0000-0000-000000000001';

  IF v_status IS DISTINCT FROM 'COMPLETED'
     OR v_body->>'x' IS DISTINCT FROM '1' THEN
    RAISE EXCEPTION 'Skenario 2 gagal: status=% body=%', v_status, v_body;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 3: Reserve ulang key & hash sama -> {ok:true, data:{result:"REPLAYED", ...}}
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.api_idempotency_reserve(
    'pos.create_sale', 'b0000000-0000-0000-0000-000000000001', 'hash-a-1');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'result' IS DISTINCT FROM 'REPLAYED'
     OR v_res->'data'->>'response_status' IS DISTINCT FROM '200'
     OR v_res->'data'->'response_body'->>'x' IS DISTINCT FROM '1' THEN
    RAISE EXCEPTION 'Skenario 3 gagal: replay tidak sesuai, dapat %', v_res;
  END IF;
END $$;


-- ---------------------------------------------------------------------------
-- Skenario 4: Reserve key sama, hash BEDA -> {ok:false, error:{code:"IDE01"}}
--    Audit DENIED harus tetap tercatat (tidak di-rollback oleh RAISE).
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.api_idempotency_reserve(
    'pos.create_sale', 'b0000000-0000-0000-0000-000000000001', 'hash-a-2');

  IF v_res->>'ok' IS DISTINCT FROM 'false'
     OR v_res->'error'->>'code' IS DISTINCT FROM 'IDE01' THEN
    RAISE EXCEPTION 'Skenario 4 gagal: diharapkan {ok:false, error:IDE01}, dapat %', v_res;
  END IF;
END $$;

DO $$
DECLARE
  v_n INTEGER;
BEGIN
  SELECT count(*) INTO v_n
  FROM public.audit_logs
  WHERE action = 'IDEMPOTENCY_ANOMALY' AND outcome = 'DENIED';

  IF v_n < 1 THEN
    RAISE EXCEPTION 'Skenario 4 gagal: audit anomali tidak terekam';
  END IF;
END $$;


-- ---------------------------------------------------------------------------
-- Skenario 5: Aktor B, scope & key sama -> {ok:true, data:{result:"RESERVED"}}
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000a2"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.api_idempotency_reserve(
    'pos.create_sale', 'b0000000-0000-0000-0000-000000000001', 'hash-b-1');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'result' IS DISTINCT FROM 'RESERVED' THEN
    RAISE EXCEPTION 'Skenario 5 gagal: diharapkan RESERVED, dapat %', v_res->>'result';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 6: Complete tanpa reservasi yang cocok -> IDE03 (RAISE)
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.api_idempotency_complete(
    'pos.create_sale', 'b0000000-0000-0000-0000-000000000009', 200, NULL::jsonb);
  RAISE EXCEPTION 'Skenario 6 gagal: seharusnya IDE03';
EXCEPTION
  WHEN SQLSTATE 'IDE03' THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 6 gagal: diharapkan IDE03, diterima % (%)', v_state, SQLERRM;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 7: Reserve ulang saat masih PROCESSING -> IDE02 (RAISE)
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub":"a0000000-0000-0000-0000-0000000000a1"}', true);

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.api_idempotency_reserve(
    'pos.create_sale', 'b0000000-0000-0000-0000-000000000002', 'hash-a-1');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'result' IS DISTINCT FROM 'RESERVED' THEN
    RAISE EXCEPTION 'Skenario 7a gagal: diharapkan RESERVED, dapat %', v_res->>'result';
  END IF;
END $$;

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.api_idempotency_reserve(
    'pos.create_sale', 'b0000000-0000-0000-0000-000000000002', 'hash-a-1');
  RAISE EXCEPTION 'Skenario 7b gagal: seharusnya IDE02';
EXCEPTION
  WHEN SQLSTATE 'IDE02' THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 7b gagal: diharapkan IDE02, diterima % (%)', v_state, SQLERRM;
END $$;


-- ---------------------------------------------------------------------------
-- Skenario 8: status FAILED direset -> {ok:true, data:{result:"RESERVED"}}
-- ---------------------------------------------------------------------------
UPDATE public.api_idempotency
SET status = 'FAILED'
WHERE actor_user_id = 'a0000000-0000-0000-0000-0000000000a1'
  AND scope = 'pos.create_sale'
  AND idempotency_key = 'b0000000-0000-0000-0000-000000000002';

DO $$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.api_idempotency_reserve(
    'pos.create_sale', 'b0000000-0000-0000-0000-000000000002', 'hash-a-1');

  IF v_res->>'ok' IS DISTINCT FROM 'true'
     OR v_res->'data'->>'result' IS DISTINCT FROM 'RESERVED' THEN
    RAISE EXCEPTION 'Skenario 8 gagal: FAILED seharusnya bisa dicoba ulang, dapat %', v_res->>'result';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Skenario 9: authenticated TIDAK boleh memanggil reserve langsung
-- (hanya service_role / kode server) -> insufficient_privilege
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;

DO $$
DECLARE
  v_state TEXT;
BEGIN
  PERFORM public.api_idempotency_reserve(
    'pos.create_sale', 'b0000000-0000-0000-0000-000000000008', 'hash-x');
  RAISE EXCEPTION 'Skenario 9 gagal: authenticated seharusnya ditolak';
EXCEPTION
  WHEN INSUFFICIENT_PRIVILEGE THEN
    NULL;
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    RAISE EXCEPTION 'Skenario 9 gagal: diharapkan insufficient_privilege, diterima % (%)', v_state, SQLERRM;
END $$;

RESET ROLE;

ROLLBACK;
