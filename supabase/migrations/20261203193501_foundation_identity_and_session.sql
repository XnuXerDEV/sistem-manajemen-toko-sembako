-- ============================================================================
-- 20261203193501_foundation_identity_and_session.sql
-- Fondasi Identitas, Role, Kredensial PIN, Perangkat, dan Sesi Kasir Tunggal
-- Acuan: PRD v0.4 & TDD v1.1 (Tahap 3: Database Foundation)
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- Helper trigger otomatis untuk kolom updated_at
CREATE OR REPLACE FUNCTION public.fn_set_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.fn_set_updated_at() FROM PUBLIC;

-- 1. Tabel Roles
CREATE TABLE public.roles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  code TEXT NOT NULL UNIQUE CHECK (code IN ('OWNER', 'ADMIN', 'CASHIER')),
  name TEXT NOT NULL,
  description TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT uq_roles_id_code UNIQUE (id, code)
);

INSERT INTO public.roles (code, name, description) VALUES
  ('OWNER', 'Pemilik', 'Pemilik toko dengan akses penuh termasuk restore database'),
  ('ADMIN', 'Admin', 'Pengelola operasional, stok, pembelian, dan kasir'),
  ('CASHIER', 'Kasir', 'Pelaksana transaksi penjualan pada sesi kasir aktif');

-- 2. Tabel Profiles (1 user = 1 role, maksimal 1 OWNER dan 1 ADMIN)
CREATE TABLE public.profiles (
  user_id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE RESTRICT,
  role_id UUID NOT NULL,
  role_code TEXT NOT NULL CHECK (role_code IN ('OWNER', 'ADMIN', 'CASHIER')),
  full_name TEXT NOT NULL CHECK (length(trim(full_name)) > 0),
  is_active BOOLEAN NOT NULL DEFAULT true,
  theme_preference TEXT NOT NULL DEFAULT 'light' CHECK (theme_preference IN ('light', 'dark')),
  notification_sound_enabled BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT fk_profiles_role_pair
    FOREIGN KEY (role_id, role_code) REFERENCES public.roles(id, code) ON DELETE RESTRICT
);

CREATE INDEX idx_profiles_role_id ON public.profiles(role_id);
CREATE INDEX idx_profiles_active ON public.profiles(is_active);

-- Jaminan database: maksimal 1 OWNER dan 1 ADMIN secara global
CREATE UNIQUE INDEX uq_profiles_single_owner
  ON public.profiles(role_code)
  WHERE role_code = 'OWNER';

CREATE UNIQUE INDEX uq_profiles_single_admin
  ON public.profiles(role_code)
  WHERE role_code = 'ADMIN';

CREATE TRIGGER trg_profiles_set_updated_at
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_set_updated_at();

-- 3. Tabel User Credentials
-- Terpisah dari profiles agar pin_hash (Argon2id via Edge Function)
-- tidak pernah terekspos ke client API.
CREATE TABLE public.user_credentials (
  user_id UUID PRIMARY KEY REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  pin_hash TEXT CHECK (pin_hash IS NULL OR pin_hash LIKE '$argon2id$%'),
  pin_failed_attempts INTEGER NOT NULL DEFAULT 0 CHECK (pin_failed_attempts >= 0),
  pin_locked_until TIMESTAMPTZ,
  pin_updated_at TIMESTAMPTZ,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TRIGGER trg_user_credentials_set_updated_at
  BEFORE UPDATE ON public.user_credentials
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_set_updated_at();

-- 4. Tabel Devices (metadata audit perangkat, bukan mekanisme whitelist)
CREATE TABLE public.devices (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  device_key TEXT NOT NULL CHECK (length(trim(device_key)) > 0),
  device_name TEXT,
  user_agent TEXT,
  platform TEXT,
  last_user_id UUID REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  first_seen_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_seen_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT uq_devices_device_key UNIQUE (device_key)
);

CREATE INDEX idx_devices_last_user_id ON public.devices(last_user_id);

-- 5. Tabel Cashier Sessions
CREATE TABLE public.cashier_sessions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  device_id UUID REFERENCES public.devices(id) ON DELETE RESTRICT,
  epoch BIGINT NOT NULL CHECK (epoch > 0),
  status TEXT NOT NULL CHECK (status IN ('ACTIVE', 'CLOSED', 'REVOKED', 'EXPIRED')),
  started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at TIMESTAMPTZ NOT NULL,
  ended_at TIMESTAMPTZ,
  ended_by UUID REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  revocation_reason TEXT,
  CONSTRAINT uq_cashier_sessions_epoch UNIQUE (epoch),
  CONSTRAINT chk_cashier_sessions_expiry CHECK (expires_at > started_at),
  CONSTRAINT chk_cashier_sessions_end_time CHECK (ended_at IS NULL OR ended_at >= started_at)
);

CREATE INDEX idx_cashier_sessions_user_id ON public.cashier_sessions(user_id);
CREATE INDEX idx_cashier_sessions_device_id ON public.cashier_sessions(device_id);
CREATE INDEX idx_cashier_sessions_ended_by ON public.cashier_sessions(ended_by);
CREATE INDEX idx_cashier_sessions_status ON public.cashier_sessions(status);

-- Jaminan database: maksimal 1 sesi kasir ACTIVE secara global
CREATE UNIQUE INDEX uq_cashier_sessions_single_active
  ON public.cashier_sessions((true))
  WHERE status = 'ACTIVE';

-- 6. Tabel Cashier Session Guard (tepat 1 baris kontrol global)
CREATE TABLE public.cashier_session_guard (
  id BOOLEAN PRIMARY KEY DEFAULT true CHECK (id = true),
  current_epoch BIGINT NOT NULL DEFAULT 0 CHECK (current_epoch >= 0),
  active_session_id UUID REFERENCES public.cashier_sessions(id) ON DELETE RESTRICT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID REFERENCES public.profiles(user_id) ON DELETE RESTRICT
);

CREATE INDEX idx_cashier_session_guard_active_session ON public.cashier_session_guard(active_session_id);
CREATE INDEX idx_cashier_session_guard_updated_by ON public.cashier_session_guard(updated_by);

CREATE TRIGGER trg_cashier_session_guard_set_updated_at
  BEFORE UPDATE ON public.cashier_session_guard
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_set_updated_at();

INSERT INTO public.cashier_session_guard (id, current_epoch, active_session_id)
VALUES (true, 0, NULL);
