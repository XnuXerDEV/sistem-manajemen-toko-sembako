-- ============================================================================
-- 20261203210001_foundation_rpc_idempotency.sql
-- RPC Fondasi: Penulisan Audit Terpusat dan Primitif Idempotensi API
-- Acuan: PRD v0.4 & TDD v1.1 (Tahap 4: RPC Fondasi)
-- ============================================================================
--
-- KONTRAK GALAT (SQLSTATE KUSTOM) - berlaku lintas migration fondasi:
--   AUTH1 : Belum terautentikasi atau profil tidak aktif           -> HTTP 401
--   AUTH2 : Role tidak diizinkan untuk operasi ini                 -> HTTP 403
--   ARG01 : Argumen tidak valid                                    -> HTTP 422
--   IDE01 : request_hash berbeda untuk scope+key sama (anomali)    -> HTTP 422
--   IDE02 : Permintaan masih PROCESSING; ulangi dengan key sama    -> HTTP 409
--   IDE03 : complete() tanpa reservasi PROCESSING yang cocok       -> HTTP 409
--   SES01 : Tidak ada sesi kasir aktif untuk pengguna ini          -> HTTP 409
--   SES02 : Fencing gagal (bukan sesi aktif global / epoch basi)   -> HTTP 409
--   SES03 : Sesi kedaluwarsa waktu                                 -> HTTP 409
--   SES04 : Sudah ada sesi aktif global milik pengguna lain        -> HTTP 409
--
-- KONTRAK TRANSAKSI IDEMPOTENSI (WAJIB untuk semua RPC bisnis berikutnya):
--   api_idempotency_reserve + logika bisnis + api_idempotency_complete
--   berjalan dalam SATU transaksi SQL (satu panggilan RPC dari PostgREST /
--   Edge Function). Bila transaksi gagal di tengah jalan, baris PROCESSING
--   ikut ter-rollback sehingga tidak pernah ada baris yatim dan tidak
--   dibutuhkan pekerjaan pembersihan berkala.
--
-- KEAMANAN:
--   - Aktor SELALU diambil dari auth.uid() di server, tidak pernah dari
--     parameter klien.
--   - Kebenaran role dibaca dari tabel profiles (bukan klaim JWT).
--   - reserve/complete hanya dapat dieksekusi service_role atau dari dalam
--     fungsi SECURITY DEFINER milik postgres (RPC bisnis berikutnya);
--     klien frontend TIDAK dapat memanggilnya langsung.
--   - Tidak ada perubahan skema: hanya menambah fungsi baru.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Helper penulisan audit terpusat.
--    Memakai infrastruktur audit_logs yang sudah ada: trigger hash chain
--    (sequence_no, prev_hash, row_hash) dan trigger immutable jalan otomatis.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_foundation_audit_write(
  p_action TEXT,
  p_entity_type TEXT,
  p_entity_id TEXT,
  p_outcome TEXT,
  p_session_id UUID DEFAULT NULL,
  p_device_id UUID DEFAULT NULL,
  p_old_values JSONB DEFAULT NULL,
  p_new_values JSONB DEFAULT NULL,
  p_reason TEXT DEFAULT NULL,
  p_metadata JSONB DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID;
  v_role TEXT;
BEGIN
  v_actor := auth.uid();

  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Penulisan audit membutuhkan pengguna terautentikasi'
      USING ERRCODE = 'AUTH1';
  END IF;

  SELECT role_code INTO v_role
  FROM public.profiles
  WHERE user_id = v_actor
    AND is_active = true;

  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Profil tidak aktif atau tidak ditemukan'
      USING ERRCODE = 'AUTH1';
  END IF;

  INSERT INTO public.audit_logs (
    actor_user_id, actor_role_code, session_id, device_id,
    action, entity_type, entity_id, old_values, new_values, reason,
    outcome, metadata
  ) VALUES (
    v_actor, v_role, p_session_id, p_device_id,
    p_action, p_entity_type, p_entity_id, p_old_values, p_new_values, p_reason,
    p_outcome, COALESCE(p_metadata, '{}'::jsonb)
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 2. api_idempotency_reserve: mengunci hak proses untuk (actor, scope, key).
--    Mengembalikan {"result":"RESERVED"} bila pemanggil boleh melanjutkan,
--    atau {"result":"REPLAYED", ...respons lama...} bila permintaan sudah
--    pernah selesai (pemrosesan ganda terhalang tanpa memproses ulang).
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

  -- Aktor wajib dari auth.uid(), tidak pernah dari parameter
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

  -- Ambil baris lama bila ada (kunci baris untuk serialisasi balapan)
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

      RETURN jsonb_build_object('result', 'RESERVED');
    EXCEPTION
      WHEN unique_violation THEN
        -- Kalah balapan dengan transaksi lain untuk key yang sama.
        -- Baris pasti sudah ter-commit (bila pemiliknya rollback, insert
        -- kita justru berhasil), jadi baca ulang dengan kunci baris.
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

  -- Validasi hash lebih dulu: payload harus identik untuk key yang sama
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

    RAISE EXCEPTION 'Anomali payload: request_hash berbeda untuk scope+key yang sama'
      USING ERRCODE = 'IDE01';
  END IF;

  IF v_existing.status = 'PROCESSING' THEN
    RAISE EXCEPTION 'Permintaan masih diproses; ulangi dengan idempotency_key yang sama'
      USING ERRCODE = 'IDE02';
  END IF;

  IF v_existing.status = 'COMPLETED' THEN
    RETURN jsonb_build_object(
      'result', 'REPLAYED',
      'response_status', v_existing.response_status,
      'response_body', v_existing.response_body
    );
  END IF;

  -- status FAILED: bersihkan dan izinkan percobaan ulang
  UPDATE public.api_idempotency
  SET status = 'PROCESSING',
      response_status = NULL,
      response_body = NULL,
      completed_at = NULL
  WHERE id = v_existing.id;

  RETURN jsonb_build_object('result', 'RESERVED');
END;
$$;

-- ---------------------------------------------------------------------------
-- 3. api_idempotency_complete: menandai reservasi selesai beserta responsnya.
--    Hanya menyentuh baris milik auth.uid() yang berstatus PROCESSING.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.api_idempotency_complete(
  p_scope TEXT,
  p_idempotency_key UUID,
  p_response_status INTEGER,
  p_response_body JSONB
)
RETURNS VOID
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
END;
$$;

-- ---------------------------------------------------------------------------
-- 4. Hak akses eksekusi (definir): klien tidak boleh memanggil langsung.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_foundation_audit_write(
  TEXT, TEXT, TEXT, TEXT, UUID, UUID, JSONB, JSONB, TEXT, JSONB
) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.fn_foundation_audit_write(
  TEXT, TEXT, TEXT, TEXT, UUID, UUID, JSONB, JSONB, TEXT, JSONB
) TO service_role;

REVOKE ALL ON FUNCTION public.api_idempotency_reserve(TEXT, UUID, TEXT)
  FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.api_idempotency_reserve(TEXT, UUID, TEXT)
  TO service_role;

REVOKE ALL ON FUNCTION public.api_idempotency_complete(TEXT, UUID, INTEGER, JSONB)
  FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.api_idempotency_complete(TEXT, UUID, INTEGER, JSONB)
  TO service_role;
