-- ============================================================================
-- 20261203193502_foundation_audit_idempotency_settings.sql
-- Fondasi Audit Log Tamper-Evident, Idempotency API, dan Pengaturan Sistem
-- Acuan: PRD v0.4 & TDD v1.1 (Tahap 3: Database Foundation)
-- ============================================================================

-- 1. Tabel Audit Logs (append-only dengan hash berantai SHA-256)
CREATE TABLE public.audit_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sequence_no BIGINT NOT NULL UNIQUE,
  actor_user_id UUID REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  actor_role_code TEXT CHECK (actor_role_code IS NULL OR actor_role_code IN ('OWNER', 'ADMIN', 'CASHIER')),
  session_id UUID REFERENCES public.cashier_sessions(id) ON DELETE RESTRICT,
  device_id UUID REFERENCES public.devices(id) ON DELETE RESTRICT,
  action TEXT NOT NULL CHECK (length(trim(action)) > 0),
  entity_type TEXT NOT NULL CHECK (length(trim(entity_type)) > 0),
  entity_id TEXT,
  old_values JSONB,
  new_values JSONB,
  reason TEXT,
  approval_id UUID,
  reference_type TEXT,
  reference_id UUID,
  outcome TEXT NOT NULL CHECK (outcome IN ('SUCCESS', 'FAILURE', 'DENIED')),
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  prev_hash TEXT NOT NULL,
  row_hash TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_audit_logs_created_at ON public.audit_logs(created_at DESC);
CREATE INDEX idx_audit_logs_actor ON public.audit_logs(actor_user_id);
CREATE INDEX idx_audit_logs_session ON public.audit_logs(session_id);
CREATE INDEX idx_audit_logs_device ON public.audit_logs(device_id);
CREATE INDEX idx_audit_logs_entity ON public.audit_logs(entity_type, entity_id);
CREATE INDEX idx_audit_logs_action ON public.audit_logs(action);

-- Fungsi trigger untuk menentukan sequence_no dan hash berantai secara atomik
-- Penguncian advisory dilakukan sebelum membaca sequence_no terakhir agar
-- transaksi bersamaan tidak menghasilkan urutan sequence_no & prev_hash yang bersilangan.
CREATE OR REPLACE FUNCTION public.fn_audit_logs_compute_hash()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
  v_prev_seq BIGINT;
  v_prev_hash TEXT;
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('public.audit_logs.hash_chain'));

  SELECT sequence_no, row_hash
  INTO v_prev_seq, v_prev_hash
  FROM public.audit_logs
  ORDER BY sequence_no DESC
  LIMIT 1;

  NEW.sequence_no := COALESCE(v_prev_seq, 0) + 1;
  NEW.prev_hash := COALESCE(v_prev_hash, 'GENESIS');
  NEW.row_hash := pg_catalog.encode(
    pg_catalog.sha256(
      pg_catalog.convert_to(
        pg_catalog.jsonb_build_array(
          NEW.prev_hash,
          NEW.sequence_no,
          NEW.id,
          NEW.actor_user_id,
          NEW.actor_role_code,
          NEW.session_id,
          NEW.device_id,
          NEW.action,
          NEW.entity_type,
          NEW.entity_id,
          NEW.old_values,
          NEW.new_values,
          NEW.reason,
          NEW.approval_id,
          NEW.reference_type,
          NEW.reference_id,
          NEW.outcome,
          NEW.metadata,
          NEW.created_at
        )::text,
        'UTF8'
      )
    ),
    'hex'
  );
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.fn_audit_logs_compute_hash() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER trg_audit_logs_before_insert
  BEFORE INSERT ON public.audit_logs
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_audit_logs_compute_hash();

-- Fungsi trigger penolak UPDATE, DELETE, dan TRUNCATE agar audit_logs tetap append-only
CREATE OR REPLACE FUNCTION public.fn_audit_logs_immutable()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'audit_logs bersifat append-only dan tidak boleh diubah, dihapus, atau dikosongkan';
END;
$$;

REVOKE ALL ON FUNCTION public.fn_audit_logs_immutable() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER trg_audit_logs_no_update_delete
  BEFORE UPDATE OR DELETE ON public.audit_logs
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_audit_logs_immutable();

CREATE TRIGGER trg_audit_logs_no_truncate
  BEFORE TRUNCATE ON public.audit_logs
  FOR EACH STATEMENT
  EXECUTE FUNCTION public.fn_audit_logs_immutable();

-- 2. Tabel API Idempotency (mencegah transaksi ganda & anomali payload)
-- Seluruh RPC idempotensi wajib memfilter actor_user_id dari auth.uid()
-- di server (bukan dari parameter frontend) dan menolak jika request_hash berbeda.
CREATE TABLE public.api_idempotency (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  scope TEXT NOT NULL CHECK (length(trim(scope)) > 0),
  idempotency_key UUID NOT NULL,
  actor_user_id UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  request_hash TEXT NOT NULL CHECK (length(trim(request_hash)) > 0),
  status TEXT NOT NULL CHECK (status IN ('PROCESSING', 'COMPLETED', 'FAILED')),
  response_status INTEGER,
  response_body JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  completed_at TIMESTAMPTZ,
  CONSTRAINT uq_api_idempotency_actor_scope_key UNIQUE (actor_user_id, scope, idempotency_key)
);

CREATE INDEX idx_api_idempotency_created_at ON public.api_idempotency(created_at);

-- 3. Tabel System Settings
CREATE TABLE public.system_settings (
  key TEXT PRIMARY KEY CHECK (length(trim(key)) > 0),
  value JSONB NOT NULL,
  description TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID REFERENCES public.profiles(user_id) ON DELETE RESTRICT
);

CREATE INDEX idx_system_settings_updated_by ON public.system_settings(updated_by);

CREATE TRIGGER trg_system_settings_set_updated_at
  BEFORE UPDATE ON public.system_settings
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_set_updated_at();

INSERT INTO public.system_settings (key, value, description) VALUES
  ('operational_timezone', '"Asia/Jakarta"'::jsonb, 'Zona waktu operasional toko'),
  ('cash_session_open_reminder_wib', '"03:00"'::jsonb, 'Pengingat buka sesi kasir harian (WIB)'),
  ('cash_session_close_reminder_wib', '"14:00"'::jsonb, 'Pengingat tutup sesi kasir harian (WIB)'),
  ('backup_schedule_wib', '"15:00"'::jsonb, 'Jadwal backup harian otomatis (WIB)'),
  ('backup_retention_days', '7'::jsonb, 'Masa retensi backup dalam hari kalender');
