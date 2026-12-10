-- Force Takeover mencabut sesi lama dan mengosongkan kursi kasir.
-- Pemilik/admin tidak mendapat sesi baru; epoch naik untuk fencing perangkat lama.
-- CREATE OR REPLACE mempertahankan signature dan ACL fungsi yang sudah ada.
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
  v_revoked_id UUID;
  v_epoch_before BIGINT;
  v_epoch_after BIGINT;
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

  v_epoch_before := v_guard.current_epoch;

  SELECT * INTO v_old
  FROM public.cashier_sessions
  WHERE status = 'ACTIVE'
  FOR UPDATE;

  IF FOUND THEN
    UPDATE public.cashier_sessions
    SET status            = 'REVOKED',
        ended_at          = now(),
        ended_by          = v_actor,
        revocation_reason = trim(p_reason)
    WHERE id = v_old.id;

    v_revoked_id := v_old.id;
  END IF;

  v_epoch_after := v_epoch_before + 1;

  UPDATE public.cashier_session_guard
  SET current_epoch = v_epoch_after,
      active_session_id = NULL,
      updated_by = v_actor
  WHERE id = true;

  PERFORM public.fn_foundation_audit_write(
    'CASHIER_SESSION_TAKEOVER', 'cashier_sessions', v_revoked_id::text, 'SUCCESS',
    v_revoked_id, v_old.device_id,
    jsonb_build_object(
      'active_session_id', v_guard.active_session_id,
      'current_epoch', v_epoch_before,
      'session_status', v_old.status
    ),
    jsonb_build_object(
      'active_session_id', NULL,
      'current_epoch', v_epoch_after,
      'revoked_session_id', v_revoked_id,
      'session_status', CASE WHEN v_revoked_id IS NULL THEN NULL ELSE 'REVOKED' END
    ),
    trim(p_reason),
    jsonb_build_object(
      'epoch_before', v_epoch_before,
      'epoch_after', v_epoch_after,
      'revoked_session_id', v_revoked_id
    )
  );

  RETURN public.fn_foundation_result_ok(
    jsonb_build_object(
      'revoked_session_id', v_revoked_id,
      'epoch', v_epoch_after
    )
  );
END;
$$;
