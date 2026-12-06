-- ============================================================================
-- 20261203193503_foundation_rls_and_helpers.sql
-- Aktivasi RLS Default-Deny, Pembatasan GRANT/REVOKE, Helper Role,
-- Kebijakan Akses Dasar, dan Prosedur Bootstrap OWNER Pertama
-- Acuan: PRD v0.4 & TDD v1.1 (Tahap 3: Database Foundation)
-- ============================================================================

-- 1. Aktifkan dan paksa RLS pada seluruh tabel fondasi
ALTER TABLE public.roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.roles FORCE ROW LEVEL SECURITY;

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.profiles FORCE ROW LEVEL SECURITY;

ALTER TABLE public.user_credentials ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_credentials FORCE ROW LEVEL SECURITY;

ALTER TABLE public.devices ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.devices FORCE ROW LEVEL SECURITY;

ALTER TABLE public.cashier_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cashier_sessions FORCE ROW LEVEL SECURITY;

ALTER TABLE public.cashier_session_guard ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cashier_session_guard FORCE ROW LEVEL SECURITY;

ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs FORCE ROW LEVEL SECURITY;

ALTER TABLE public.api_idempotency ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.api_idempotency FORCE ROW LEVEL SECURITY;

ALTER TABLE public.system_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.system_settings FORCE ROW LEVEL SECURITY;

-- 2. Pembatasan hak akses level schema & tabel (Defense-in-Depth di samping RLS)
REVOKE CREATE ON SCHEMA public FROM PUBLIC, anon, authenticated;

-- Tabel server-only: tutup akses total dari PUBLIC, anon, dan authenticated
REVOKE ALL ON TABLE
  public.user_credentials,
  public.cashier_session_guard,
  public.api_idempotency
FROM PUBLIC, anon, authenticated;

-- Tabel dengan akses baca terbatas: tutup akses anon, cabut mutasi authenticated
REVOKE ALL ON TABLE
  public.roles,
  public.profiles,
  public.devices,
  public.cashier_sessions,
  public.audit_logs,
  public.system_settings
FROM PUBLIC, anon;

REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON TABLE
  public.roles,
  public.profiles,
  public.devices,
  public.cashier_sessions,
  public.audit_logs,
  public.system_settings
FROM authenticated;

GRANT SELECT ON TABLE
  public.roles,
  public.profiles,
  public.devices,
  public.cashier_sessions,
  public.audit_logs,
  public.system_settings
TO authenticated;

-- 3. Fungsi helper role aktif (dieksekusi dengan hak definer & search_path terkunci)
CREATE OR REPLACE FUNCTION public.current_user_role()
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT p.role_code
  FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active = true
  LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.is_owner()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT COALESCE(public.current_user_role() = 'OWNER', false);
$$;

CREATE OR REPLACE FUNCTION public.is_owner_or_admin()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT COALESCE(public.current_user_role() IN ('OWNER', 'ADMIN'), false);
$$;

REVOKE ALL ON FUNCTION public.current_user_role() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.current_user_role() TO authenticated;

REVOKE ALL ON FUNCTION public.is_owner() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_owner() TO authenticated;

REVOKE ALL ON FUNCTION public.is_owner_or_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_owner_or_admin() TO authenticated;

-- 4. Kebijakan RLS SELECT (tidak ada policy INSERT/UPDATE/DELETE langsung dari client;
-- seluruh mutasi sensitif wajib diproses melalui fungsi server / Edge Function)

CREATE POLICY roles_select_active_user ON public.roles
  FOR SELECT TO authenticated
  USING (public.current_user_role() IS NOT NULL);

-- User nonaktif (is_active = false) tidak dapat membaca profilnya sendiri via JWT lama
CREATE POLICY profiles_select_self_or_manager ON public.profiles
  FOR SELECT TO authenticated
  USING (
    (user_id = auth.uid() AND public.current_user_role() IS NOT NULL)
    OR public.is_owner_or_admin()
  );

-- user_credentials: DENY ALL (tidak ada policy & hak tabel dicabut)

CREATE POLICY devices_select_manager ON public.devices
  FOR SELECT TO authenticated
  USING (public.is_owner_or_admin());

-- User nonaktif (is_active = false) tidak dapat membaca riwayat sesinya via JWT lama
CREATE POLICY cashier_sessions_select_self_or_manager ON public.cashier_sessions
  FOR SELECT TO authenticated
  USING (
    (user_id = auth.uid() AND public.current_user_role() IS NOT NULL)
    OR public.is_owner_or_admin()
  );

-- cashier_session_guard: DENY ALL (hanya diakses melalui RPC sesi kasir)

CREATE POLICY audit_logs_select_manager ON public.audit_logs
  FOR SELECT TO authenticated
  USING (public.is_owner_or_admin());

-- api_idempotency: DENY ALL (hanya diakses melalui RPC transaksi)

CREATE POLICY system_settings_select_active_user ON public.system_settings
  FOR SELECT TO authenticated
  USING (public.current_user_role() IS NOT NULL);

-- 5. Prosedur Bootstrap OWNER Pertama (satu kali, aman concurrency, anti-eskalasi)
-- Hanya dapat dipanggil oleh role administratif backend (service_role / postgres),
-- TIDAK PERNAH oleh anon atau authenticated.
CREATE OR REPLACE FUNCTION public.bootstrap_first_owner(
  p_user_id UUID,
  p_full_name TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
  v_owner_role_id UUID;
BEGIN
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'p_user_id wajib diisi';
  END IF;

  IF p_full_name IS NULL OR length(trim(p_full_name)) = 0 THEN
    RAISE EXCEPTION 'p_full_name wajib diisi';
  END IF;

  -- Kunci proses bootstrap agar eksekusi bersamaan tidak saling balapan
  PERFORM pg_advisory_xact_lock(hashtext('public.profiles.bootstrap_owner'));

  IF EXISTS (SELECT 1 FROM public.profiles WHERE role_code = 'OWNER') THEN
    RAISE EXCEPTION 'Akun OWNER sudah ada; bootstrap hanya boleh dijalankan satu kali';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM auth.users
    WHERE id = p_user_id
      AND deleted_at IS NULL
  ) THEN
    RAISE EXCEPTION 'User tidak ditemukan atau sudah dihapus pada auth.users';
  END IF;

  IF EXISTS (SELECT 1 FROM public.profiles WHERE user_id = p_user_id) THEN
    RAISE EXCEPTION 'User sudah memiliki profil';
  END IF;

  SELECT id INTO v_owner_role_id
  FROM public.roles
  WHERE code = 'OWNER'
  LIMIT 1;

  IF v_owner_role_id IS NULL THEN
    RAISE EXCEPTION 'Role OWNER belum tersedia pada tabel roles';
  END IF;

  INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
  VALUES (p_user_id, v_owner_role_id, 'OWNER', trim(p_full_name), true);

  INSERT INTO public.user_credentials (user_id, pin_hash)
  VALUES (p_user_id, NULL);

  INSERT INTO public.audit_logs (
    actor_user_id,
    actor_role_code,
    action,
    entity_type,
    entity_id,
    new_values,
    outcome
  )
  VALUES (
    p_user_id,
    'OWNER',
    'BOOTSTRAP_OWNER',
    'profiles',
    p_user_id::text,
    jsonb_build_object('role_code', 'OWNER', 'full_name', trim(p_full_name)),
    'SUCCESS'
  );

  RETURN p_user_id;
END;
$$;

REVOKE ALL ON FUNCTION public.bootstrap_first_owner(UUID, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bootstrap_first_owner(UUID, TEXT) TO service_role;
