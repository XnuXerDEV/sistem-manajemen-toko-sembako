-- ============================================================================
-- 20261219100000_pin_approvals.sql
-- Tahap 7a: fondasi PIN & persetujuan (approval) pemilik/admin (database + RPC).
--
-- PIN diverifikasi DI DATABASE dengan bcrypt pgcrypto
-- (crypt(pin, gen_salt('bf', 12))); hash argon2id lama tetap diterima CHECK
-- tetapi tidak dapat diverifikasi pgcrypto — untuk hash argon2id, pin_set
-- memakai jalur login-password terbaru. PIN tidak pernah disimpan, dikirim
-- balik, diaudit, atau dicatat dalam bentuk teks biasa.
-- Persetujuan (approval_grants) terikat tindakan + hash subjek + nominal +
-- peminta + batas waktu pendek (TTL dari system_settings
-- approval_ttl_seconds, default 120, tervalidasi 30-600 saat dipakai),
-- sekali pakai, dan hanya dapat dikonsumsi fungsi internal
-- fn_approval_consume di dalam transaksi RPC pemakai (Tahap 7/8).
-- Kode consume: APR01 tidak ditemukan/bukan milik peminta, APR02 sudah
-- dipakai, APR03 kedaluwarsa, APR04 tidak cocok (tindakan/objek/nominal).
-- ============================================================================

CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

-- CHECK pin_hash: dukung bcrypt di samping argon2id lama.
ALTER TABLE public.user_credentials
  DROP CONSTRAINT IF EXISTS user_credentials_pin_hash_check;
ALTER TABLE public.user_credentials
  ADD CONSTRAINT user_credentials_pin_hash_check
  CHECK (
    pin_hash IS NULL
    OR pin_hash LIKE '$argon2id$%'
    OR pin_hash LIKE '$2a$%'
    OR pin_hash LIKE '$2b$%'
    OR pin_hash LIKE '$2y$%'
  );

-- TTL persetujuan default 120 detik.
INSERT INTO public.system_settings (key, value, description)
VALUES ('approval_ttl_seconds', '120'::jsonb, 'Masa berlaku persetujuan PIN (detik, 30-600).')
ON CONFLICT (key) DO NOTHING;

-- ---------------------------------------------------------------------------
-- 1. approval_grants: persetujuan sekali pakai yang terikat konteks.
-- ---------------------------------------------------------------------------
CREATE TABLE public.approval_grants (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  action TEXT NOT NULL
    CHECK (action IN ('DISCOUNT', 'BELOW_COST_SALE', 'RECEIVABLE_PAYMENT',
      'CASH_EXPENSE', 'CASH_SESSION', 'RETURN', 'VOID_CORRECTION')),
  subject_hash TEXT NOT NULL,
  amount BIGINT CHECK (amount IS NULL OR amount >= 0),
  requester_user_id UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  approver_user_id UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  device_id UUID REFERENCES public.devices(id) ON DELETE RESTRICT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  expires_at TIMESTAMPTZ NOT NULL,
  consumed_at TIMESTAMPTZ,
  consumed_by_ref TEXT,
  CHECK (expires_at > created_at)
);

CREATE INDEX idx_approval_grants_requester_action_expiry
  ON public.approval_grants (requester_user_id, action, expires_at);
CREATE INDEX idx_approval_grants_approver
  ON public.approval_grants (approver_user_id);

-- ---------------------------------------------------------------------------
-- 2. Trigger: append-only kecuali consumed_at/consumed_by_ref diisi SEKALI.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_approval_grants_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'approval_grants bersifat append-only: DELETE tidak diizinkan'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.action IS DISTINCT FROM OLD.action
     OR NEW.subject_hash IS DISTINCT FROM OLD.subject_hash
     OR NEW.amount IS DISTINCT FROM OLD.amount
     OR NEW.requester_user_id IS DISTINCT FROM OLD.requester_user_id
     OR NEW.approver_user_id IS DISTINCT FROM OLD.approver_user_id
     OR NEW.device_id IS DISTINCT FROM OLD.device_id
     OR NEW.created_at IS DISTINCT FROM OLD.created_at
     OR NEW.expires_at IS DISTINCT FROM OLD.expires_at THEN
    RAISE EXCEPTION 'approval_grants bersifat append-only: hanya consumed_at/consumed_by_ref yang boleh berubah.'
      USING ERRCODE = '42501';
  END IF;

  IF OLD.consumed_at IS NOT NULL THEN
    RAISE EXCEPTION 'approval_grants sudah dipakai; consumed_at tidak dapat diubah lagi.'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.consumed_at IS NULL THEN
    RAISE EXCEPTION 'Penggunaan approval wajib mengisi consumed_at.'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$$;
CREATE TRIGGER trg_approval_grants_guard
  BEFORE UPDATE OR DELETE ON public.approval_grants
  FOR EACH ROW EXECUTE FUNCTION public.fn_approval_grants_guard();

-- ---------------------------------------------------------------------------
-- 3. RLS dan hak akses tabel approval_grants.
-- ---------------------------------------------------------------------------
ALTER TABLE public.approval_grants ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.approval_grants FORCE ROW LEVEL SECURITY;

CREATE POLICY approval_grants_select_owner_admin ON public.approval_grants
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

REVOKE ALL ON TABLE public.approval_grants
FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE public.approval_grants TO authenticated;

-- ---------------------------------------------------------------------------
-- 4. Helper internal: PIN sepele dan verifikasi PIN dengan jeda percobaan.
--    Tanpa GRANT ke role klien (hanya dari RPC SECURITY DEFINER).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_pin_is_trivial(p_pin TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql
IMMUTABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_digits INT[];
  v_i INTEGER;
BEGIN
  IF p_pin IS NULL OR p_pin !~ '^\d{6}$' THEN
    RETURN true;
  END IF;

  -- Semua digit sama.
  IF p_pin ~ '^(.)\1{5}$' THEN
    RETURN true;
  END IF;

  -- Daftar tolak statis (6 PIN pilihan).
  IF p_pin = ANY (ARRAY['123123', '112233', '121212', '123321', '100100', '222333']) THEN
    RETURN true;
  END IF;

  SELECT array_agg(d) INTO v_digits
  FROM regexp_split_to_table(p_pin, '') d;

  -- Urutan naik/turun berurutan (termasuk melingkar 9->0 / 0->9).
  IF (
    SELECT bool_and(((v_digits[i] - v_digits[i - 1]) % 10 + 10) % 10 = 1)
    FROM generate_series(2, 6) i
  ) THEN
    RETURN true;
  END IF;
  IF (
    SELECT bool_and(((v_digits[i] - v_digits[i - 1]) % 10 + 10) % 10 = 9)
    FROM generate_series(2, 6) i
  ) THEN
    RETURN true;
  END IF;

  RETURN false;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_pin_verify(p_user_id UUID, p_pin TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
  v_cred public.user_credentials%ROWTYPE;
  v_match BOOLEAN := false;
  v_attempts INTEGER;
  v_delay_seconds INTEGER;
  v_locked_until TIMESTAMPTZ;
BEGIN
  SELECT * INTO v_cred FROM public.user_credentials
  WHERE user_id = p_user_id FOR UPDATE;

  IF NOT FOUND OR v_cred.pin_hash IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PIN_NOT_SET');
  END IF;

  -- Selama terkunci: tolak SEBELUM membandingkan hash, tanpa menambah hitungan.
  IF v_cred.pin_locked_until IS NOT NULL AND v_cred.pin_locked_until > clock_timestamp() THEN
    RETURN jsonb_build_object(
      'ok', false,
      'code', 'PIN_LOCKED',
      'locked_seconds_remaining',
        ceil(extract(epoch FROM (v_cred.pin_locked_until - clock_timestamp())))::INT
    );
  END IF;

  BEGIN
    v_match := p_pin IS NOT NULL AND crypt(p_pin, v_cred.pin_hash) = v_cred.pin_hash;
  EXCEPTION WHEN others THEN
    v_match := false;
  END;

  IF v_match THEN
    UPDATE public.user_credentials
    SET pin_failed_attempts = 0, pin_locked_until = NULL
    WHERE user_id = p_user_id;
    RETURN jsonb_build_object('ok', true);
  END IF;

  v_attempts := v_cred.pin_failed_attempts + 1;
  v_delay_seconds := CASE
    WHEN v_attempts >= 6 THEN 300
    WHEN v_attempts = 5 THEN 60
    WHEN v_attempts = 4 THEN 15
    ELSE 0
  END;
  v_locked_until := CASE WHEN v_delay_seconds > 0
    THEN clock_timestamp() + (v_delay_seconds || ' seconds')::INTERVAL
    ELSE NULL END;

  UPDATE public.user_credentials
  SET pin_failed_attempts = v_attempts,
      pin_locked_until = v_locked_until
  WHERE user_id = p_user_id;

  IF v_attempts >= 6 THEN
    PERFORM public.fn_stock_audit_write(
      'PIN_LOCKOUT', 'user_credentials', p_user_id::TEXT, 'FAILURE',
      jsonb_build_object('pin_failed_attempts', v_attempts - 1),
      jsonb_build_object('pin_failed_attempts', v_attempts, 'pin_locked_until', v_locked_until),
      NULL,
      jsonb_build_object('locked_seconds', v_delay_seconds)
    );
  END IF;

  RETURN jsonb_build_object(
    'ok', false,
    'code', 'PIN_MISMATCH',
    'attempts', v_attempts,
    'locked_seconds_remaining', v_delay_seconds
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 5. RPC pin_set: buat/ganti PIN sendiri (semua peran aktif).
--    Belum punya PIN (atau hash lama argon2id yang tak bisa diverifikasi
--    pgcrypto): wajib login password terbaru (300 detik, pola Force Takeover,
--    penolakan AUTH3). Sudah punya PIN bcrypt: wajib PIN sekarang benar
--    lewat verifikasi berjeda yang sama.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.pin_set(
  p_new_pin TEXT DEFAULT NULL,
  p_current_pin TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'pin_set';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_cred public.user_credentials%ROWTYPE;
  v_has_bcrypt_pin BOOLEAN;
  v_verify JSONB;
  v_updated_at TIMESTAMPTZ := clock_timestamp();
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'user_credentials', v_actor::TEXT, 'CASHIER',
    jsonb_build_object('has_current_pin', p_current_pin IS NOT NULL)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_new_pin IS NULL OR p_new_pin !~ '^\d{6}$' THEN
    RETURN public.fn_stock_deny(
      v_action, 'user_credentials', v_actor::TEXT, 'MD02',
      'PIN harus tepat 6 digit angka.',
      NULL, jsonb_build_object('pin_length', length(COALESCE(p_new_pin, '')))
    );
  END IF;

  IF public.fn_pin_is_trivial(p_new_pin) THEN
    RETURN public.fn_stock_deny(
      v_action, 'user_credentials', v_actor::TEXT, 'MD02',
      'PIN terlalu mudah ditebak.',
      NULL, jsonb_build_object('pin_trivial', true)
    );
  END IF;

  SELECT * INTO v_cred FROM public.user_credentials WHERE user_id = v_actor FOR UPDATE;

  v_has_bcrypt_pin := FOUND AND v_cred.pin_hash IS NOT NULL
    AND v_cred.pin_hash NOT LIKE '$argon2id$%';

  IF v_has_bcrypt_pin THEN
    v_verify := public.fn_pin_verify(v_actor, p_current_pin);
    IF v_verify->>'ok' IS DISTINCT FROM 'true' THEN
      IF v_verify->>'code' = 'PIN_LOCKED' THEN
        RETURN public.fn_stock_deny(
          v_action, 'user_credentials', v_actor::TEXT, 'MD02',
          'PIN terkunci. Coba lagi dalam ' || (v_verify #>> '{locked_seconds_remaining}') || ' detik.',
          NULL,
          jsonb_build_object(
            'locked_seconds_remaining', (v_verify #>> '{locked_seconds_remaining}')::INT
          )
        );
      END IF;
      RETURN public.fn_stock_deny(
        v_action, 'user_credentials', v_actor::TEXT, 'MD02',
        'PIN saat ini tidak benar.',
        NULL, jsonb_build_object('attempts', (v_verify #>> '{attempts}')::INT)
      );
    END IF;
  ELSE
    IF NOT public.fn_auth_recent_password_login(300) THEN
      RETURN public.fn_stock_deny(
        v_action, 'user_credentials', v_actor::TEXT, 'AUTH3',
        'Masukkan ulang password Anda sebelum membuat atau mengganti PIN.',
        NULL, jsonb_build_object('required_max_age_seconds', 300)
      );
    END IF;
  END IF;

  INSERT INTO public.user_credentials (
    user_id, pin_hash, pin_failed_attempts, pin_locked_until, pin_updated_at
  ) VALUES (
    v_actor, crypt(p_new_pin, gen_salt('bf', 12)), 0, NULL, v_updated_at
  )
  ON CONFLICT (user_id) DO UPDATE
    SET pin_hash = EXCLUDED.pin_hash,
        pin_failed_attempts = 0,
        pin_locked_until = NULL,
        pin_updated_at = v_updated_at;

  PERFORM public.fn_stock_audit_write(
    v_action, 'user_credentials', v_actor::TEXT, 'SUCCESS',
    jsonb_build_object('has_pin', v_has_bcrypt_pin),
    jsonb_build_object('has_pin', true, 'pin_updated_at', v_updated_at),
    NULL
  );

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'has_pin', true,
    'pin_updated_at', v_updated_at
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. RPC pin_status (semua peran aktif, untuk diri sendiri; tanpa hash).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.pin_status()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'pin_status';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_cred public.user_credentials%ROWTYPE;
  v_locked BOOLEAN;
  v_remaining INTEGER := 0;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'user_credentials', v_actor::TEXT, 'CASHIER', NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  SELECT * INTO v_cred FROM public.user_credentials WHERE user_id = v_actor;

  v_locked := FOUND AND v_cred.pin_locked_until IS NOT NULL
    AND v_cred.pin_locked_until > clock_timestamp();
  IF v_locked THEN
    v_remaining := ceil(extract(epoch FROM (v_cred.pin_locked_until - clock_timestamp())))::INT;
  END IF;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'has_pin', FOUND AND v_cred.pin_hash IS NOT NULL,
    'locked', v_locked,
    'locked_seconds_remaining', v_remaining,
    'pin_updated_at', CASE WHEN FOUND THEN v_cred.pin_updated_at ELSE NULL END
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 7. RPC pin_reset_for_user: OWNER untuk siapa pun selain diri sendiri;
--    ADMIN hanya untuk CASHIER. Alasan >= 3 wajib. Audit tanpa hash.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.pin_reset_for_user(
  p_user_id UUID DEFAULT NULL,
  p_reason TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'pin_reset_for_user';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT;
  v_target_role TEXT;
  v_reason TEXT := NULLIF(btrim(COALESCE(p_reason, '')), '');
  v_had_pin BOOLEAN := false;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'user_credentials', p_user_id::TEXT, 'CASHIER',
    jsonb_build_object('target_user_id', p_user_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_user_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'user_credentials', NULL, 'MD02',
      'user_id wajib diisi.', NULL, jsonb_build_object('user_id', p_user_id)
    );
  END IF;

  IF v_reason IS NULL OR length(v_reason) < 3 THEN
    RETURN public.fn_stock_deny(
      v_action, 'user_credentials', p_user_id::TEXT, 'MD02',
      'Alasan reset PIN wajib diisi minimal 3 karakter.',
      NULL, jsonb_build_object('reason_length', length(COALESCE(v_reason, ''))), p_reason
    );
  END IF;

  IF p_user_id = v_actor THEN
    RETURN public.fn_stock_deny(
      v_action, 'user_credentials', p_user_id::TEXT, 'MD02',
      'Tidak bisa mereset PIN sendiri. Gunakan pin_set.',
      NULL, jsonb_build_object('user_id', p_user_id), v_reason
    );
  END IF;

  v_role := public.current_user_role();
  IF v_role NOT IN ('OWNER', 'ADMIN') THEN
    RETURN public.fn_stock_deny(
      v_action, 'user_credentials', p_user_id::TEXT, 'AUTH2',
      'Hanya OWNER atau ADMIN yang boleh mereset PIN pengguna lain.',
      NULL, jsonb_build_object('attempted_role', v_role), v_reason
    );
  END IF;

  SELECT role_code INTO v_target_role FROM public.profiles WHERE user_id = p_user_id;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'user_credentials', p_user_id::TEXT, 'MD03',
      'Pengguna tidak ditemukan.',
      NULL, jsonb_build_object('user_id', p_user_id), v_reason
    );
  END IF;

  IF v_role = 'ADMIN' AND v_target_role <> 'CASHIER' THEN
    RETURN public.fn_stock_deny(
      v_action, 'user_credentials', p_user_id::TEXT, 'AUTH2',
      'ADMIN hanya boleh mereset PIN CASHIER.',
      NULL,
      jsonb_build_object('attempted_role', v_role, 'target_role', v_target_role),
      v_reason
    );
  END IF;

  SELECT pin_hash IS NOT NULL INTO v_had_pin
  FROM public.user_credentials WHERE user_id = p_user_id;

  UPDATE public.user_credentials
  SET pin_hash = NULL, pin_updated_at = NULL, pin_failed_attempts = 0, pin_locked_until = NULL
  WHERE user_id = p_user_id;

  PERFORM public.fn_stock_audit_write(
    v_action, 'user_credentials', p_user_id::TEXT, 'SUCCESS',
    jsonb_build_object('has_pin', COALESCE(v_had_pin, false)),
    jsonb_build_object('has_pin', false),
    v_reason
  );

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'user_id', p_user_id,
    'has_pin', false
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 8. RPC approval_approver_list (semua peran aktif): OWNER/ADMIN yang sudah
--    punya PIN. Tanpa info lain selain nama dan peran.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.approval_approver_list()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'approval_approver_list';
  v_denial JSONB;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'profiles', NULL, 'CASHIER', NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'user_id', p.user_id,
        'full_name', p.full_name,
        'role', p.role_code
      ) ORDER BY p.role_code, p.full_name)
      FROM public.profiles p
      JOIN public.user_credentials c ON c.user_id = p.user_id AND c.pin_hash IS NOT NULL
      WHERE p.is_active AND p.role_code IN ('OWNER', 'ADMIN')
    ), '[]'::JSONB)
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 9. RPC approval_grant: kasir/peminta meminta persetujuan approver dengan PIN.
--    Idempotensi tidak dipakai di RPC ini (setiap panggilan = grant baru);
--    spam dibatasi penghitung PIN yang ada. PIN tidak pernah diaudit/dikirim balik.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.approval_grant(
  p_approver_user_id UUID DEFAULT NULL,
  p_pin TEXT DEFAULT NULL,
  p_action TEXT DEFAULT NULL,
  p_subject JSONB DEFAULT NULL,
  p_amount BIGINT DEFAULT NULL,
  p_device_key TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'approval_grant';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_action_name TEXT := upper(btrim(COALESCE(p_action, '')));
  v_subject_hash TEXT;
  v_approver_name TEXT;
  v_eligible BOOLEAN := false;
  v_verify JSONB;
  v_ttl_seconds INTEGER := 120;
  v_ttl_raw TEXT;
  v_device_id UUID;
  v_approval_id UUID;
  v_expires_at TIMESTAMPTZ;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'approval_grants', p_approver_user_id::TEXT, 'CASHIER',
    jsonb_build_object('approver_user_id', p_approver_user_id, 'action', p_action, 'amount', p_amount)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF v_action_name NOT IN ('DISCOUNT', 'BELOW_COST_SALE', 'RECEIVABLE_PAYMENT',
       'CASH_EXPENSE', 'CASH_SESSION', 'RETURN', 'VOID_CORRECTION') THEN
    RETURN public.fn_stock_deny(
      v_action, 'approval_grants', p_approver_user_id::TEXT, 'MD02',
      'Tindakan persetujuan tidak dikenal.',
      NULL, jsonb_build_object('action', p_action)
    );
  END IF;

  IF p_subject IS NULL OR jsonb_typeof(p_subject) <> 'object' THEN
    RETURN public.fn_stock_deny(
      v_action, 'approval_grants', p_approver_user_id::TEXT, 'MD02',
      'Subjek persetujuan wajib berupa objek JSON.',
      NULL, jsonb_build_object('subject_type', jsonb_typeof(p_subject))
    );
  END IF;

  IF octet_length(p_subject::TEXT) > 4096 THEN
    RETURN public.fn_stock_deny(
      v_action, 'approval_grants', p_approver_user_id::TEXT, 'MD02',
      'Subjek persetujuan maksimal 4 KB.',
      NULL, jsonb_build_object('subject_bytes', octet_length(p_subject::TEXT))
    );
  END IF;

  IF p_amount IS NOT NULL AND p_amount < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'approval_grants', p_approver_user_id::TEXT, 'MD02',
      'Nominal tidak boleh negatif.',
      NULL, jsonb_build_object('amount', p_amount)
    );
  END IF;

  -- Kelayakan approver tanpa membocorkan alasan rinci (pesan umum).
  SELECT p.is_active AND p.role_code IN ('OWNER', 'ADMIN') AND c.pin_hash IS NOT NULL,
         p.full_name
    INTO v_eligible, v_approver_name
  FROM public.profiles p
  JOIN public.user_credentials c ON c.user_id = p.user_id
  WHERE p.user_id = p_approver_user_id;

  IF NOT COALESCE(v_eligible, false) THEN
    RETURN public.fn_stock_deny(
      v_action, 'approval_grants', p_approver_user_id::TEXT, 'MD02',
      'Persetujuan gagal.',
      NULL, jsonb_build_object('approver_user_id', p_approver_user_id, 'action', v_action_name)
    );
  END IF;

  v_verify := public.fn_pin_verify(p_approver_user_id, p_pin);
  IF v_verify->>'ok' IS DISTINCT FROM 'true' THEN
    IF v_verify->>'code' = 'PIN_LOCKED' THEN
      PERFORM public.fn_stock_audit_write(
        'APPROVAL_DENIED', 'approval_grants', p_approver_user_id::TEXT, 'DENIED',
        NULL,
        jsonb_build_object(
          'action', v_action_name,
          'locked_seconds_remaining', (v_verify #>> '{locked_seconds_remaining}')::INT
        ),
        'PIN approver terkunci'
      );
      RETURN public.fn_foundation_result_deny(
        'MD02',
        'PIN terkunci. Coba lagi dalam ' || (v_verify #>> '{locked_seconds_remaining}') || ' detik.',
        jsonb_build_object(
          'locked_seconds_remaining', (v_verify #>> '{locked_seconds_remaining}')::INT
        )
      );
    END IF;

    PERFORM public.fn_stock_audit_write(
      'APPROVAL_DENIED', 'approval_grants', p_approver_user_id::TEXT, 'DENIED',
      NULL,
      jsonb_build_object(
        'action', v_action_name,
        'attempts', (v_verify #>> '{attempts}')::INT
      ),
      'Verifikasi PIN approver gagal'
    );
    RETURN public.fn_foundation_result_deny(
      'MD02',
      'Persetujuan gagal.',
      jsonb_build_object('attempts', (v_verify #>> '{attempts}')::INT)
    );
  END IF;

  -- TTL dari system_settings, tervalidasi 30-600; di luar itu pakai default 120.
  BEGIN
    SELECT value #>> '{}' INTO v_ttl_raw
    FROM public.system_settings WHERE key = 'approval_ttl_seconds';
    IF v_ttl_raw IS NOT NULL AND v_ttl_raw ~ '^-?\d+$' THEN
      v_ttl_seconds := v_ttl_raw::INT;
    END IF;
  EXCEPTION WHEN others THEN
    v_ttl_seconds := 120;
  END;
  IF v_ttl_seconds < 30 OR v_ttl_seconds > 600 THEN
    v_ttl_seconds := 120;
  END IF;

  -- Perangkat opsional: cocokkan device_key teks atau UUID perangkat.
  IF NULLIF(btrim(COALESCE(p_device_key, '')), '') IS NOT NULL THEN
    SELECT id INTO v_device_id FROM public.devices
    WHERE device_key = btrim(p_device_key)
       OR id::TEXT = btrim(p_device_key)
    LIMIT 1;
  END IF;

  v_subject_hash := md5(p_subject::TEXT);
  v_expires_at := clock_timestamp() + (v_ttl_seconds || ' seconds')::INTERVAL;

  INSERT INTO public.approval_grants (
    action, subject_hash, amount, requester_user_id, approver_user_id,
    device_id, expires_at
  ) VALUES (
    v_action_name, v_subject_hash, p_amount, v_actor, p_approver_user_id,
    v_device_id, v_expires_at
  ) RETURNING id INTO v_approval_id;

  PERFORM public.fn_stock_audit_write(
    'APPROVAL_GRANTED', 'approval_grants', v_approval_id::TEXT, 'SUCCESS',
    NULL,
    jsonb_build_object(
      'action', v_action_name,
      'approver_user_id', p_approver_user_id,
      'amount', p_amount,
      'expires_at', v_expires_at
    ),
    NULL
  );

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'approval_id', v_approval_id,
    'action', v_action_name,
    'expires_at', v_expires_at,
    'approver_name', v_approver_name
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 10. Fungsi INTERNAL fn_approval_consume (tanpa GRANT ke authenticated).
--     Dipakai RPC Tahap 7/8 di dalam transaksi mereka. Mengembalikan
--     {ok:true,data:{approver_user_id}} atau {ok:false,code:APR01..APR04,...}.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_approval_consume(
  p_approval_id UUID,
  p_action TEXT,
  p_subject JSONB,
  p_amount BIGINT,
  p_consumed_by_ref TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID := auth.uid();
  v_grant public.approval_grants%ROWTYPE;
BEGIN
  IF p_approval_id IS NULL THEN
    RETURN public.fn_foundation_result_deny(
      'APR01', 'Persetujuan tidak ditemukan.', jsonb_build_object('approval_id', p_approval_id)
    );
  END IF;

  SELECT * INTO v_grant FROM public.approval_grants WHERE id = p_approval_id FOR UPDATE;
  IF NOT FOUND OR v_grant.requester_user_id IS DISTINCT FROM v_actor THEN
    RETURN public.fn_foundation_result_deny(
      'APR01', 'Persetujuan tidak ditemukan.', jsonb_build_object('approval_id', p_approval_id)
    );
  END IF;

  IF v_grant.consumed_at IS NOT NULL THEN
    RETURN public.fn_foundation_result_deny(
      'APR02', 'Persetujuan sudah dipakai.', jsonb_build_object('approval_id', p_approval_id)
    );
  END IF;

  IF v_grant.expires_at <= clock_timestamp() THEN
    RETURN public.fn_foundation_result_deny(
      'APR03', 'Persetujuan sudah kedaluwarsa.', jsonb_build_object('approval_id', p_approval_id)
    );
  END IF;

  IF upper(btrim(COALESCE(p_action, ''))) <> v_grant.action
     OR p_subject IS NULL
     OR jsonb_typeof(p_subject) <> 'object'
     OR md5(p_subject::TEXT) <> v_grant.subject_hash
     OR p_amount IS DISTINCT FROM v_grant.amount THEN
    RETURN public.fn_foundation_result_deny(
      'APR04', 'Persetujuan tidak cocok dengan tindakan, objek, atau nominal.',
      jsonb_build_object('approval_id', p_approval_id)
    );
  END IF;

  UPDATE public.approval_grants
  SET consumed_at = clock_timestamp(), consumed_by_ref = p_consumed_by_ref
  WHERE id = p_approval_id AND consumed_at IS NULL;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'approver_user_id', v_grant.approver_user_id
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 11. ACL: fungsi internal tanpa GRANT klien; lima RPC publik diberi
--     GRANT EXECUTE kepada authenticated (peran ditegakkan di dalam RPC).
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_approval_grants_guard()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_pin_is_trivial(TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_pin_verify(UUID, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_approval_consume(UUID, TEXT, JSONB, BIGINT, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.pin_set(TEXT, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.pin_set(TEXT, TEXT) TO authenticated;

REVOKE ALL ON FUNCTION public.pin_status()
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.pin_status() TO authenticated;

REVOKE ALL ON FUNCTION public.pin_reset_for_user(UUID, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.pin_reset_for_user(UUID, TEXT) TO authenticated;

REVOKE ALL ON FUNCTION public.approval_approver_list()
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.approval_approver_list() TO authenticated;

REVOKE ALL ON FUNCTION public.approval_grant(UUID, TEXT, TEXT, JSONB, BIGINT, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.approval_grant(UUID, TEXT, TEXT, JSONB, BIGINT, TEXT) TO authenticated;
