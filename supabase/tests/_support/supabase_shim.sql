-- ============================================================================
-- supabase_shim.sql
-- HANYA UNTUK PENGUJIAN LOKAL DI PostgreSQL 17 NATIVE.
-- BUKAN MIGRATION PRODUKSI dan TIDAK BOLEH diterapkan ke Supabase.
--
-- Tujuan: meniru objek minimal Supabase yang dibutuhkan oleh migration dan
-- file test fondasi, yaitu:
--   * role anon / authenticated / service_role
--   * skema auth + tabel auth.users(id, email, created_at, updated_at)
--   * fungsi auth.uid() yang membaca klaim JWT dari request.jwt.claims
--   * fungsi auth.jwt() yang mengembalikan seluruh klaim JWT (JSONB)
--   * ekstensi pgcrypto
--
-- Yang TIDAK ditiru: GoTrue, PostgREST, Edge Functions, JWT asli, Storage.
-- Hasil pengujian dengan shim ini TIDAK setara dengan pengujian pada stack
-- Supabase sebenarnya.
-- ============================================================================

-- pgcrypto di skema extensions seperti Supabase (dipakai PIN bcrypt Tahap 7a).
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

-- 1. Role Supabase
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    CREATE ROLE anon NOLOGIN NOINHERIT;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
    CREATE ROLE authenticated NOLOGIN NOINHERIT;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    CREATE ROLE service_role NOLOGIN NOINHERIT BYPASSRLS;
  END IF;
END;
$$;

-- 2. Skema auth dan tabel auth.users minimal
CREATE SCHEMA IF NOT EXISTS auth;

CREATE TABLE IF NOT EXISTS auth.users (
  id         uuid PRIMARY KEY,
  email      text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- 3. auth.uid() mengikuti perilaku Supabase:
--    membaca sub dari request.jwt.claims (diset oleh PostgREST/Edge Function).
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $$
  SELECT NULLIF(
    COALESCE(
      NULLIF(current_setting('request.jwt.claim.sub', true), ''),
      NULLIF(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub'
    ),
    ''
  )::uuid;
$$;

-- 3b. auth.jwt() mengikuti perilaku Supabase: seluruh klaim JWT sebagai JSONB
--     (dipakai untuk klaim "amr" pada autentikasi ulang Force Takeover).
CREATE OR REPLACE FUNCTION auth.jwt()
RETURNS jsonb
LANGUAGE sql
STABLE
AS $$
  SELECT COALESCE(
    NULLIF(current_setting('request.jwt.claims', true), ''),
    '{}'
  )::jsonb;
$$;

-- 4. Hak akses minimum agar RLS policy dapat memanggil auth.uid()
GRANT USAGE ON SCHEMA auth TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION auth.uid() TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION auth.jwt() TO anon, authenticated, service_role;
GRANT SELECT ON auth.users TO service_role;
