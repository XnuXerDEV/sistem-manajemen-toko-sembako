-- ============================================================================
-- 20261205120000_foundation_takeover_reauth.sql
-- Force Takeover wajib autentikasi ulang password yang ditegakkan di server.
-- Acuan: PRD v0.4 Bagian 3.4 (Force Takeover: autentikasi dan alasan wajib),
--        TDD v1.1 Bagian 5 langkah 7 dan Bagian 10.
-- ============================================================================
--
-- CARA KERJA:
--   Supabase Auth menaruh klaim "amr" (authentication methods reference) di
--   JWT, berisi metode login dan waktunya (detik Unix), contoh:
--     "amr": [{"method": "password", "timestamp": 1764921600}]
--   Waktu ini TIDAK berubah saat token di-refresh; hanya berubah ketika
--   pengguna benar-benar login ulang dengan password. Karena itu server bisa
--   membuktikan bahwa password baru saja dimasukkan, tanpa memercayai
--   frontend.
--
--   Frontend: minta password -> supabase.auth.signInWithPassword(email yang
--   sama, password) -> panggil cashier_session_force_takeover dalam 5 menit.
--
-- KONTRAK GALAT BARU:
--   AUTH3 : Autentikasi ulang diperlukan (login password > 5 menit lalu
--           atau klaim amr tidak ada)          -> {ok:false}, audit DENIED komit
--
-- KEAMANAN:
--   - Helper fn_auth_recent_password_login tidak diberikan ke PUBLIC, anon,
--     authenticated, maupun service_role; hanya dipanggil dari fungsi
--     SECURITY DEFINER.
--   - Signature cashier_session_force_takeover TIDAK berubah, sehingga
--     CREATE OR REPLACE mempertahankan GRANT yang sudah ada
--     (authenticated=true, anon=false).
--   - Tidak ada perubahan skema tabel. Migration lama tidak disentuh.
-- ============================================================================


-- ---------------------------------------------------------------------------
-- 1. Helper: apakah token saat ini berasal dari login password yang baru?
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_auth_recent_password_login(
  p_max_age_seconds INTEGER
)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_amr JSONB;
  v_now BIGINT := floor(extract(epoch FROM now()))::BIGINT;
BEGIN
  IF p_max_age_seconds IS NULL OR p_max_age_seconds <= 0 THEN
    RETURN false;
  END IF;

  v_amr := auth.jwt() -> 'amr';

  IF v_amr IS NULL OR jsonb_typeof(v_amr) <> 'array' THEN
    RETURN false;
  END IF;

  RETURN EXISTS (
    SELECT 1
    FROM jsonb_array_elements(v_amr) AS e(item)
    WHERE jsonb_typeof(e.item) = 'object'
      AND e.item ->> 'method' = 'password'
      AND jsonb_typeof(e.item -> 'timestamp') = 'number'
      -- tidak lebih tua dari batas usia
      AND (e.item ->> 'timestamp')::NUMERIC >= v_now - p_max_age_seconds
      -- toleransi selisih jam 60 detik; tolak waktu dari masa depan yang janggal
      AND (e.item ->> 'timestamp')::NUMERIC <= v_now + 60
  );
END;
$$;

REVOKE ALL ON FUNCTION public.fn_auth_recent_password_login(INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;


-- ---------------------------------------------------------------------------
-- 2. cashier_session_force_takeover: tambah pemeriksaan autentikasi ulang
--    (AUTH3) setelah validasi role dan argumen, sebelum mengunci guard.
--    Bagian lain identik dengan versi 20261204180000.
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
  v_reauth_max_age CONSTANT INTEGER := 300;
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

  -- Autentikasi ulang (PRD 3.4 & TDD 10): login password terakhir pada token
  -- ini harus terjadi paling lama v_reauth_max_age detik yang lalu.
  -- Ditolak dengan {ok:false} (bukan RAISE) agar audit DENIED tetap terkomit.
  IF NOT public.fn_auth_recent_password_login(v_reauth_max_age) THEN
    PERFORM public.fn_foundation_audit_write(
      'CASHIER_SESSION_TAKEOVER', 'cashier_sessions', NULL, 'DENIED',
      NULL, NULL, NULL,
      jsonb_build_object('required_max_age_seconds', v_reauth_max_age),
      'Autentikasi ulang password diperlukan sebelum Force Takeover'
    );
    RETURN public.fn_foundation_result_deny(
      'AUTH3',
      'Masukkan ulang password Anda sebelum melakukan Force Takeover',
      jsonb_build_object('required_max_age_seconds', v_reauth_max_age)
    );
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
