
-- ============================================================================
-- 20261204180000_foundation_structured_result.sql
-- Fondasi: Structured JSONB Result, Pemulihan Guard, dan Perbaikan RPC Fondasi
-- Acuan: PRD v0.4 & TDD v1.1 (Tahap 4: RPC Fondasi + Perbaikan)
-- ============================================================================
--
-- KONTRAK GALAT (SQLSTATE KUSTOM) - berlaku lintas migration fondasi:
--   AUTH1 : Belum terautentikasi atau profil tidak aktif           -> HTTP 401 (RAISE)
--   AUTH2 : Role tidak diizinkan untuk operasi ini                 -> {ok:false} atau HTTP 403
--   ARG01 : Argumen tidak valid                                    -> HTTP 422 (RAISE, belum ada perubahan)
--   IDE01 : request_hash berbeda untuk scope+key sama (anomali)    -> {ok:false}, audit komit
--   IDE02 : Permintaan masih PROCESSING; ulangi dengan key sama    -> HTTP 409 (RAISE)
--   IDE03 : complete() tanpa reservasi PROCESSING yang cocok       -> HTTP 409 (RAISE)
--   SES01 : Tidak ada sesi kasir aktif untuk pengguna ini          -> HTTP 409 (RAISE)
--   SES02 : Fencing gagal (bukan sesi aktif global / epoch basi)   -> {ok:false}, audit komit
--   SES03 : Sesi kedaluwarsa waktu                                 -> {ok:false}, audit komit
--   SES04 : Sudah ada sesi aktif global milik pengguna lain        -> HTTP 409 (RAISE)
--
-- PENGELOLAAN KESALAHAN DOMAIN:
--   - Jika perubahan (audit, expire, revoke) SUDAH dilakukan sebelum
--     penolakan, fungsi MENGEMBALIKAN {ok:false} (bukan RAISE) agar
--     perubahan tersebut terkomit dan tidak ter-rollback.
--   - Jika BELUM ada perubahan, RAISE EXCEPTION masih digunakan.
--
-- KEAMANAN:
--   - Helper internal (fn_*, api_idempotency_*) TIDAK diberikan hak eksekusi
--     kepada PUBLIC, anon, authenticated, atau service_role.
--     Hanya dapat dipanggil dari dalam fungsi SECURITY DEFINER milik owner.
--   - User-facing RPC diberikan kepada authenticated.
--   - Bootstrap first owner tetap service_role only.


-- ---------------------------------------------------------------------------
-- 1. Helper hasil terstruktur (JSONB)
--    Dipakai oleh semua user-facing RPC untuk menormalisasi respons sukses
--    dan penolakan domain.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.fn_foundation_result_ok(
  p_data JSONB DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RETURN jsonb_build_object(
    'ok', true,
    'data', COALESCE(p_data, '{}'::jsonb)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_foundation_result_deny(
  p_code TEXT,
  p_message TEXT,
  p_data JSONB DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RETURN jsonb_build_object(
    'ok', false,
    'error', jsonb_build_object(
      'code', p_code,
      'message', p_message
    ) || COALESCE(p_data, '{}'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.fn_foundation_result_ok(JSONB)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_foundation_result_deny(TEXT, TEXT, JSONB)
  FROM PUBLIC, anon, authenticated, service_role;


-- ---------------------------------------------------------------------------
-- 2. api_idempotency_reserve: mengembalikan JSONB terstruktur.
--    IDE01 (anomali hash) menulis audit DENIED lalu mengembalikan {ok:false}
--    agar entri audit terkomit.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.api_idempotency_reserve(
  p_scope TEXT,
  p_idempotency_key UUID,
  p_request_hash TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID;
  v_existing public.api_idempotency%ROWTYPE;
BEGIN
  IF p_scope IS NULL OR length(trim(p_scope)) = 0 THEN
    RAISE EXCEPTION 'p_scope wajib diisi' USING ERRCODE = 'ARG01';
  END IF;

  IF p_idempotency_key IS NULL THEN
    RAISE EXCEPTION 'p_idempotency_key wajib diisi' USING ERRCODE = 'ARG01';
  END IF;

  IF p_request_hash IS NULL OR length(trim(p_request_hash)) = 0 THEN
    RAISE EXCEPTION 'p_request_hash wajib diisi' USING ERRCODE = 'ARG01';
  END IF;

  v_actor := auth.uid();

  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Idempotency reserve membutuhkan pengguna terautentikasi'
      USING ERRCODE = 'AUTH1';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE user_id = v_actor AND is_active = true
  ) THEN
    RAISE EXCEPTION 'Profil tidak aktif atau tidak ditemukan'
      USING ERRCODE = 'AUTH1';
  END IF;

  SELECT * INTO v_existing
  FROM public.api_idempotency
  WHERE actor_user_id = v_actor
    AND scope = p_scope
    AND idempotency_key = p_idempotency_key
  FOR UPDATE;

  IF NOT FOUND THEN
    BEGIN
      INSERT INTO public.api_idempotency (scope, idempotency_key, actor_user_id, request_hash, status)
      VALUES (p_scope, p_idempotency_key, v_actor, p_request_hash, 'PROCESSING');

      RETURN public.fn_foundation_result_ok(
        jsonb_build_object('result', 'RESERVED')
      );
    EXCEPTION
      WHEN unique_violation THEN
        SELECT * INTO v_existing
        FROM public.api_idempotency
        WHERE actor_user_id = v_actor
          AND scope = p_scope
          AND idempotency_key = p_idempotency_key
        FOR UPDATE;

        IF NOT FOUND THEN
          RAISE EXCEPTION 'Keadaan idempotensi tidak konsisten; ulangi permintaan'
            USING ERRCODE = 'IDE02';
        END IF;
    END;
  END IF;

  IF v_existing.request_hash <> p_request_hash THEN
    PERFORM public.fn_foundation_audit_write(
      'IDEMPOTENCY_ANOMALY', 'api_idempotency', v_existing.id::text, 'DENIED',
      NULL, NULL, NULL,
      jsonb_build_object(
        'scope', p_scope,
        'idempotency_key', p_idempotency_key,
        'stored_hash', v_existing.request_hash,
        'incoming_hash', p_request_hash
      ),
      'request_hash berbeda untuk scope+idempotency_key yang sama'
    );

    RETURN public.fn_foundation_result_deny(
      'IDE01',
      'Anomali payload: request_hash berbeda untuk scope+key yang sama',
      jsonb_build_object(
        'stored_hash', v_existing.request_hash,
        'incoming_hash', p_request_hash
      )
    );
  END IF;

  IF v_existing.status = 'PROCESSING' THEN
    RAISE EXCEPTION 'Permintaan masih diproses; ulangi dengan idempotency_key yang sama'
      USING ERRCODE = 'IDE02';
  END IF;

  IF v_existing.status = 'COMPLETED' THEN
    RETURN public.fn_foundation_result_ok(
      jsonb_build_object(
        'result', 'REPLAYED',
        'response_status', v_existing.response_status,
        'response_body', v_existing.response_body
      )
    );
  END IF;

  UPDATE public.api_idempotency
  SET status = 'PROCESSING',
      response_status = NULL,
      response_body = NULL,
      completed_at = NULL
  WHERE id = v_existing.id;

  RETURN public.fn_foundation_result_ok(
    jsonb_build_object('result', 'RESERVED')
  );
END;
$$;

REVOKE ALL ON FUNCTION public.api_idempotency_reserve(TEXT, UUID, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;


-- ---------------------------------------------------------------------------
-- 3. api_idempotency_complete: mengembalikan JSONB, bukan VOID.
-- ---------------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.api_idempotency_complete(TEXT, UUID, INTEGER, JSONB);
CREATE FUNCTION public.api_idempotency_complete(
  p_scope TEXT,
  p_idempotency_key UUID,
  p_response_status INTEGER,
  p_response_body JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID;
BEGIN
  IF p_scope IS NULL OR length(trim(p_scope)) = 0 THEN
    RAISE EXCEPTION 'p_scope wajib diisi' USING ERRCODE = 'ARG01';
  END IF;

  IF p_idempotency_key IS NULL THEN
    RAISE EXCEPTION 'p_idempotency_key wajib diisi' USING ERRCODE = 'ARG01';
  END IF;

  v_actor := auth.uid();

  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Idempotency complete membutuhkan pengguna terautentikasi'
      USING ERRCODE = 'AUTH1';
  END IF;

  UPDATE public.api_idempotency
  SET status = 'COMPLETED',
      response_status = p_response_status,
      response_body = p_response_body,
      completed_at = now()
  WHERE actor_user_id = v_actor
    AND scope = p_scope
    AND idempotency_key = p_idempotency_key
    AND status = 'PROCESSING';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Tidak ada reservasi PROCESSING yang cocok untuk complete'
      USING ERRCODE = 'IDE03';
  END IF;

  RETURN public.fn_foundation_result_ok(
    jsonb_build_object('result', 'COMPLETED')
  );
END;
$$;

REVOKE ALL ON FUNCTION public.api_idempotency_complete(TEXT, UUID, INTEGER, JSONB)
  FROM PUBLIC, anon, authenticated, service_role;


-- ---------------------------------------------------------------------------
-- 4. cashier_session_open: structured JSONB result.
--    AUTH2 (role bukan CASHIER) menulis audit DENIED lalu {ok:false}.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cashier_session_open(
  p_device_key TEXT,
  p_device_name TEXT DEFAULT NULL,
  p_user_agent TEXT DEFAULT NULL,
  p_platform TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID;
  v_role TEXT;
  v_session public.cashier_sessions%ROWTYPE;
BEGIN
  v_actor := auth.uid();

  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Membutuhkan pengguna terautentikasi' USING ERRCODE = 'AUTH1';
  END IF;

  SELECT role_code INTO v_role
  FROM public.profiles
  WHERE user_id = v_actor AND is_active = true;

  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Profil tidak aktif atau tidak ditemukan' USING ERRCODE = 'AUTH1';
  END IF;

  IF v_role <> 'CASHIER' THEN
    PERFORM public.fn_foundation_audit_write(
      'CASHIER_SESSION_OPEN', 'cashier_sessions', NULL, 'DENIED',
      NULL, NULL, NULL,
      jsonb_build_object('attempted_role', v_role),
      'Hanya CASHIER yang boleh membuka sesi kasir'
    );
    RETURN public.fn_foundation_result_deny(
      'AUTH2',
      'Hanya CASHIER yang boleh membuka sesi kasir',
      jsonb_build_object('attempted_role', v_role)
    );
  END IF;

  v_session := public.fn_cashier_session_create(
    v_actor, p_device_key, p_device_name, p_user_agent, p_platform
  );

  PERFORM public.fn_foundation_audit_write(
    'CASHIER_SESSION_OPEN', 'cashier_sessions', v_session.id::text, 'SUCCESS',
    v_session.id, v_session.device_id,
    NULL,
    jsonb_build_object(
      'epoch', v_session.epoch,
      'device_key', trim(p_device_key),
      'expires_at', v_session.expires_at
    )
  );

  RETURN public.fn_foundation_result_ok(
    jsonb_build_object(
      'session_id', v_session.id,
      'epoch', v_session.epoch,
      'status', v_session.status,
      'started_at', v_session.started_at,
      'expires_at', v_session.expires_at,
      'device_id', v_session.device_id
    )
  );
END;
$$;


-- ---------------------------------------------------------------------------
-- 5. cashier_session_validate: structured JSONB result.
--    SES02 / SES03 memanggil fn_cashier_session_expire (perubahan sudah
--    dilakukan) lalu mengembalikan {ok:false} agar expire + audit terkomit.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cashier_session_validate()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID;
  v_session public.cashier_sessions%ROWTYPE;
  v_guard public.cashier_session_guard%ROWTYPE;
BEGIN
  v_actor := auth.uid();

  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Membutuhkan pengguna terautentikasi' USING ERRCODE = 'AUTH1';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE user_id = v_actor AND is_active = true
  ) THEN
    RAISE EXCEPTION 'Profil tidak aktif atau tidak ditemukan' USING ERRCODE = 'AUTH1';
  END IF;

  SELECT * INTO v_session
  FROM public.cashier_sessions
  WHERE user_id = v_actor AND status = 'ACTIVE'
  ORDER BY started_at DESC
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Tidak ada sesi kasir aktif untuk pengguna ini'
      USING ERRCODE = 'SES01';
  END IF;

  IF v_session.expires_at <= now() THEN
    PERFORM public.fn_cashier_session_expire(v_session);
    RETURN public.fn_foundation_result_deny(
      'SES03',
      'Sesi kasir telah kedaluwarsa',
      jsonb_build_object('session_id', v_session.id, 'epoch', v_session.epoch)
    );
  END IF;

  SELECT * INTO v_guard FROM public.cashier_session_guard WHERE id = true;

  IF v_guard.active_session_id IS DISTINCT FROM v_session.id
     OR v_guard.current_epoch IS DISTINCT FROM v_session.epoch THEN
    PERFORM public.fn_cashier_session_expire(v_session);
    RETURN public.fn_foundation_result_deny(
      'SES02',
      'Sesi tidak lagi menjadi sesi aktif global (fencing gagal)',
      jsonb_build_object('session_id', v_session.id, 'epoch', v_session.epoch)
    );
  END IF;

  RETURN public.fn_foundation_result_ok(
    jsonb_build_object(
      'session_id', v_session.id,
      'epoch', v_session.epoch,
      'status', v_session.status,
      'started_at', v_session.started_at,
      'expires_at', v_session.expires_at,
      'seconds_remaining', EXTRACT(EPOCH FROM (v_session.expires_at - now()))::bigint
    )
  );
END;
$$;


-- ---------------------------------------------------------------------------
-- 6. cashier_session_release: structured JSONB result.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cashier_session_release()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID;
  v_guard public.cashier_session_guard%ROWTYPE;
  v_session public.cashier_sessions%ROWTYPE;
BEGIN
  v_actor := auth.uid();

  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Membutuhkan pengguna terautentikasi' USING ERRCODE = 'AUTH1';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE user_id = v_actor AND is_active = true
  ) THEN
    RAISE EXCEPTION 'Profil tidak aktif atau tidak ditemukan' USING ERRCODE = 'AUTH1';
  END IF;

  SELECT * INTO v_guard
  FROM public.cashier_session_guard
  WHERE id = true
  FOR UPDATE;

  SELECT * INTO v_session
  FROM public.cashier_sessions
  WHERE user_id = v_actor AND status = 'ACTIVE'
  ORDER BY started_at DESC
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Tidak ada sesi kasir aktif untuk pengguna ini'
      USING ERRCODE = 'SES01';
  END IF;

  UPDATE public.cashier_sessions
  SET status   = 'CLOSED',
      ended_at = now(),
      ended_by = v_actor
  WHERE id = v_session.id;

  UPDATE public.cashier_session_guard
  SET active_session_id = NULL,
      updated_by        = v_actor
  WHERE id = true
    AND active_session_id = v_session.id;

  PERFORM public.fn_foundation_audit_write(
    'CASHIER_SESSION_RELEASE', 'cashier_sessions', v_session.id::text, 'SUCCESS',
    v_session.id, v_session.device_id,
    jsonb_build_object('status', 'ACTIVE'),
    jsonb_build_object('status', 'CLOSED')
  );

  RETURN public.fn_foundation_result_ok(
    jsonb_build_object(
      'released_session_id', v_session.id,
      'epoch', v_session.epoch,
      'status', 'CLOSED'
    )
  );
END;
$$;


-- ---------------------------------------------------------------------------
-- 7. cashier_session_force_takeover: structured JSONB result.
--    AUTH2 (role bukan OWNER/ADMIN) menulis audit DENIED lalu {ok:false}.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cashier_session_force_takeover(
  p_reason TEXT,
  p_device_key TEXT,
  p_device_name TEXT DEFAULT NULL,
  p_user_agent TEXT DEFAULT NULL,
  p_platform TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID;
  v_role TEXT;
  v_guard public.cashier_session_guard%ROWTYPE;
  v_old public.cashier_sessions%ROWTYPE;
  v_revoked_id UUID := NULL;
  v_session public.cashier_sessions%ROWTYPE;
BEGIN
  v_actor := auth.uid();

  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Membutuhkan pengguna terautentikasi' USING ERRCODE = 'AUTH1';
  END IF;

  SELECT role_code INTO v_role
  FROM public.profiles
  WHERE user_id = v_actor AND is_active = true;

  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Profil tidak aktif atau tidak ditemukan' USING ERRCODE = 'AUTH1';
  END IF;

  IF v_role NOT IN ('OWNER', 'ADMIN') THEN
    PERFORM public.fn_foundation_audit_write(
      'CASHIER_SESSION_TAKEOVER', 'cashier_sessions', NULL, 'DENIED',
      NULL, NULL, NULL,
      jsonb_build_object('attempted_role', v_role),
      'Hanya OWNER atau ADMIN yang boleh melakukan Force Takeover'
    );
    RETURN public.fn_foundation_result_deny(
      'AUTH2',
      'Hanya OWNER atau ADMIN yang boleh melakukan Force Takeover',
      jsonb_build_object('attempted_role', v_role)
    );
  END IF;

  IF p_reason IS NULL OR length(trim(p_reason)) = 0 THEN
    RAISE EXCEPTION 'Alasan Force Takeover wajib diisi' USING ERRCODE = 'ARG01';
  END IF;

  IF p_device_key IS NULL OR length(trim(p_device_key)) = 0 THEN
    RAISE EXCEPTION 'device_key wajib diisi' USING ERRCODE = 'ARG01';
  END IF;

  SELECT * INTO v_guard
  FROM public.cashier_session_guard
  WHERE id = true
  FOR UPDATE;

  IF v_guard.active_session_id IS NOT NULL THEN
    SELECT * INTO v_old
    FROM public.cashier_sessions
    WHERE id = v_guard.active_session_id;

    IF FOUND AND v_old.status = 'ACTIVE' THEN
      UPDATE public.cashier_sessions
      SET status            = 'REVOKED',
          ended_at          = now(),
          ended_by          = v_actor,
          revocation_reason = trim(p_reason)
      WHERE id = v_old.id;

      v_revoked_id := v_old.id;

      PERFORM public.fn_foundation_audit_write(
        'CASHIER_SESSION_TAKEOVER', 'cashier_sessions', v_old.id::text, 'SUCCESS',
        v_old.id, v_old.device_id,
        jsonb_build_object('status', v_old.status, 'user_id', v_old.user_id),
        jsonb_build_object('status', 'REVOKED'),
        trim(p_reason)
      );
    END IF;

    UPDATE public.cashier_session_guard
    SET active_session_id = NULL,
        updated_by        = v_actor
    WHERE id = true;
  END IF;

  v_session := public.fn_cashier_session_create(
    v_actor, p_device_key, p_device_name, p_user_agent, p_platform
  );

  PERFORM public.fn_foundation_audit_write(
    'CASHIER_SESSION_OPEN', 'cashier_sessions', v_session.id::text, 'SUCCESS',
    v_session.id, v_session.device_id,
    NULL,
    jsonb_build_object('epoch', v_session.epoch, 'device_key', trim(p_device_key)),
    NULL,
    jsonb_build_object('via', 'force_takeover')
  );

  RETURN public.fn_foundation_result_ok(
    jsonb_build_object(
      'revoked_session_id', v_revoked_id,
      'session', jsonb_build_object(
        'session_id', v_session.id,
        'epoch', v_session.epoch,
        'status', v_session.status,
        'started_at', v_session.started_at,
        'expires_at', v_session.expires_at,
        'device_id', v_session.device_id
      )
    )
  );
END;
$$;


-- ---------------------------------------------------------------------------
-- 8. cashier_session_assert_active: structured JSONB result.
--    Hanya untuk service_role (server-side). SES03 memanggil expire lalu
--    {ok:false}. SES02 belum ada perubahan saat deteksi, RAISE tetap layak.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cashier_session_assert_active(
  p_session_id UUID,
  p_epoch BIGINT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID;
  v_session public.cashier_sessions%ROWTYPE;
  v_guard public.cashier_session_guard%ROWTYPE;
BEGIN
  IF p_session_id IS NULL OR p_epoch IS NULL OR p_epoch <= 0 THEN
    RAISE EXCEPTION 'session_id dan epoch wajib diisi' USING ERRCODE = 'ARG01';
  END IF;

  v_actor := auth.uid();

  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Membutuhkan pengguna terautentikasi' USING ERRCODE = 'AUTH1';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE user_id = v_actor AND is_active = true
  ) THEN
    RAISE EXCEPTION 'Profil tidak aktif atau tidak ditemukan' USING ERRCODE = 'AUTH1';
  END IF;

  SELECT * INTO v_session
  FROM public.cashier_sessions
  WHERE id = p_session_id
    AND user_id = v_actor
    AND status = 'ACTIVE'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sesi tidak valid atau bukan sesi aktif (fencing gagal)'
      USING ERRCODE = 'SES02';
  END IF;

  IF v_session.epoch <> p_epoch THEN
    RAISE EXCEPTION 'Epoch sesi kedaluwarsa (fencing gagal)' USING ERRCODE = 'SES02';
  END IF;

  SELECT * INTO v_guard FROM public.cashier_session_guard WHERE id = true;

  IF v_guard.active_session_id IS DISTINCT FROM v_session.id
     OR v_guard.current_epoch IS DISTINCT FROM v_session.epoch THEN
    RAISE EXCEPTION 'Sesi tidak lagi menjadi sesi aktif global (fencing gagal)'
      USING ERRCODE = 'SES02';
  END IF;

  IF v_session.expires_at <= now() THEN
    PERFORM public.fn_cashier_session_expire(v_session);
    RETURN public.fn_foundation_result_deny(
      'SES03',
      'Sesi kasir telah kedaluwarsa',
      jsonb_build_object('session_id', v_session.id, 'epoch', v_session.epoch)
    );
  END IF;

  RETURN public.fn_foundation_result_ok(
    jsonb_build_object(
      'session_id', v_session.id,
      'epoch', v_session.epoch,
      'user_id', v_session.user_id,
      'device_id', v_session.device_id,
      'started_at', v_session.started_at,
      'expires_at', v_session.expires_at
    )
  );
END;
$$;


-- ---------------------------------------------------------------------------
-- 9. cashier_session_recover: pemulihan guard oleh OWNER/ADMIN.
--    Hanya membersihkan penunjuk guard yang menempel pada sesi non-ACTIVE.
--    Tidak menghidupkan kembali sesi lama, tidak mengubah epoch.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cashier_session_recover(
  p_reason TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID;
  v_role TEXT;
  v_guard public.cashier_session_guard%ROWTYPE;
  v_stuck public.cashier_sessions%ROWTYPE;
  v_recovered BOOLEAN := FALSE;
  v_recovered_session_id UUID := NULL;
BEGIN
  v_actor := auth.uid();

  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Membutuhkan pengguna terautentikasi' USING ERRCODE = 'AUTH1';
  END IF;

  SELECT role_code INTO v_role
  FROM public.profiles
  WHERE user_id = v_actor AND is_active = true;

  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Profil tidak aktif atau tidak ditemukan' USING ERRCODE = 'AUTH1';
  END IF;

  IF v_role NOT IN ('OWNER', 'ADMIN') THEN
    PERFORM public.fn_foundation_audit_write(
      'CASHIER_SESSION_RECOVER', 'cashier_session_guard', NULL, 'DENIED',
      NULL, NULL, NULL,
      jsonb_build_object('attempted_role', v_role),
      'Hanya OWNER atau ADMIN yang boleh melakukan pemulihan guard'
    );
    RETURN public.fn_foundation_result_deny(
      'AUTH2',
      'Hanya OWNER atau ADMIN yang boleh melakukan pemulihan guard',
      jsonb_build_object('attempted_role', v_role)
    );
  END IF;

  IF p_reason IS NULL OR length(trim(p_reason)) = 0 THEN
    RAISE EXCEPTION 'Alasan pemulihan wajib diisi' USING ERRCODE = 'ARG01';
  END IF;

  SELECT * INTO v_guard
  FROM public.cashier_session_guard
  WHERE id = true
  FOR UPDATE;

  IF v_guard.active_session_id IS NOT NULL THEN
    SELECT * INTO v_stuck
    FROM public.cashier_sessions
    WHERE id = v_guard.active_session_id;

    IF FOUND AND v_stuck.status <> 'ACTIVE' THEN
      v_recovered_session_id := v_guard.active_session_id;

      UPDATE public.cashier_session_guard
      SET active_session_id = NULL,
          updated_by        = v_actor
      WHERE id = true;

      v_recovered := TRUE;

      PERFORM public.fn_foundation_audit_write(
        'CASHIER_SESSION_RECOVER', 'cashier_session_guard', v_recovered_session_id::text, 'SUCCESS',
        NULL, v_stuck.device_id,
        jsonb_build_object(
          'old_active_session_id', v_recovered_session_id,
          'old_status', v_stuck.status,
          'old_epoch', v_stuck.epoch
        ),
        jsonb_build_object('active_session_id', NULL),
        trim(p_reason),
        jsonb_build_object(
          'recovered', true,
          'epoch_unchanged', v_guard.current_epoch,
          'current_epoch', v_guard.current_epoch
        )
      );
    END IF;
  END IF;

  RETURN public.fn_foundation_result_ok(
    jsonb_build_object(
      'recovered', v_recovered,
      'recovered_session_id', v_recovered_session_id,
      'current_epoch', v_guard.current_epoch,
      'active_session_id', CASE WHEN v_recovered THEN NULL ELSE v_guard.active_session_id END
    )
  );
END;
$$;


-- ---------------------------------------------------------------------------
-- 10. Hak akses eksekusi.
--     Helper internal: TIDAK ada GRANT kepada siapa pun (termasuk service_role).
--     User-facing RPC: GRANT kepada authenticated.
--     assert_active: hanya service_role (server-side).
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_foundation_audit_write(
  TEXT, TEXT, TEXT, TEXT, UUID, UUID, JSONB, JSONB, TEXT, JSONB
) FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.fn_cashier_session_create(UUID, TEXT, TEXT, TEXT, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.fn_cashier_session_expire(public.cashier_sessions)
  FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.cashier_session_open(TEXT, TEXT, TEXT, TEXT)
  TO authenticated;

GRANT EXECUTE ON FUNCTION public.cashier_session_validate()
  TO authenticated;

GRANT EXECUTE ON FUNCTION public.cashier_session_release()
  TO authenticated;

GRANT EXECUTE ON FUNCTION public.cashier_session_force_takeover(TEXT, TEXT, TEXT, TEXT, TEXT)
  TO authenticated;

GRANT EXECUTE ON FUNCTION public.cashier_session_recover(TEXT)
  TO authenticated;

REVOKE ALL ON FUNCTION public.cashier_session_assert_active(UUID, BIGINT)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cashier_session_assert_active(UUID, BIGINT)
  TO service_role;

-- ============================================================================
-- Tidak ada perubahan tabel/kolom baru. Semua perubahan pada fungsi existing
-- + fungsi baru cashier_session_recover.
-- ============================================================================
