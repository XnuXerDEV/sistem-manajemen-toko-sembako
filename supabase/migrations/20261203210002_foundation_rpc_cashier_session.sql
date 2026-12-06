-- ============================================================================
-- 20261203210002_foundation_rpc_cashier_session.sql
-- RPC Fondasi: Sesi Kasir Tunggal, Kadaluarsa Malas, dan Fencing Token Epoch
-- Acuan: PRD v0.4 & TDD v1.1 (Tahap 4: RPC Fondasi)
-- ============================================================================
--
-- KONTRAK GALAT: lihat header 20261203210001 (AUTH1/AUTH2/ARG01 + SES01-04).
--
-- SIKLUS HIDUP SESI (kolom status):
--   ACTIVE  -> CLOSED  (pelepasan sendiri lewat cashier_session_release)
--   ACTIVE  -> REVOKED (Force Takeover oleh OWNER/ADMIN, alasan wajib)
--   ACTIVE  -> EXPIRED (kadaluarsa malas: ditandai saat pertama kali
--                      disentuh setelah expires_at terlewati; tanpa cron)
--
-- KONTRAK FENCING (dipakai setiap RPC transaksi berikutnya):
--   cashier_session_assert_active(session_id, epoch) memeriksa TIGA hal
--   independen dan semuanya harus lolos:
--     1. Sesi milik auth.uid() dan berstatus ACTIVE
--     2. epoch parameter == epoch sesi
--     3. guard.current_epoch == epoch DAN guard.active_session_id == session_id
--   Cek dilakukan dengan FOR UPDATE pada baris sesi sehingga Force Takeover
--   yang bersamaan akan menunggu; siapa pun yang commit lebih dulu menang,
--   pihak lain melihat kebenaran terbaru. Sesi lama TIDAK BISA bertransaksi.
--
-- INVARIAN GUARD (dijaga semua fungsi di file ini):
--   - Tepat satu baris cashier_session_guard (id = true).
--   - current_epoch == epoch sesi aktif; naik +1 setiap sesi baru.
--   - active_session_id NULL bila tidak ada sesi aktif.
--   - Semua operasi mengunci guard (FOR UPDATE) -> buka/tutup/takeover
--     bersamaan terserialisasi; partial unique index "1 sesi ACTIVE" menjadi
--     jaring pengaman kedua.
--
-- KEPUTUSAN YANG DISETUJUI PEMILIK (2026-12-03):
--   - TTL sesi konstan 24 jam (ubah konstanta di fn_cashier_session_create).
--   - cashier_session_open hanya untuk CASHIER; OWNER/ADMIN masuk sesi
--     lewat cashier_session_force_takeover (alasan wajib).
--   - Force Takeover membuka sesi baru untuk pemanggil (OWNER/ADMIN).
--   - Perangkat hanyalah metadata audit, bukan whitelist.
--   - Tidak ada perubahan skema: hanya menambah fungsi baru.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Helper internal: membuat sesi baru (dipakai open dan force_takeover).
--    WAJIB dipanggil dalam transaksi yang sama dengan pemanggilnya;
--    fungsi ini mengunci baris guard dengan FOR UPDATE.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_cashier_session_create(
  p_actor UUID,
  p_device_key TEXT,
  p_device_name TEXT,
  p_user_agent TEXT,
  p_platform TEXT
)
RETURNS public.cashier_sessions
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_guard public.cashier_session_guard%ROWTYPE;
  v_device public.devices%ROWTYPE;
  v_session public.cashier_sessions%ROWTYPE;
BEGIN
  IF p_actor IS NULL THEN
    RAISE EXCEPTION 'p_actor wajib diisi' USING ERRCODE = 'ARG01';
  END IF;

  IF p_device_key IS NULL OR length(trim(p_device_key)) = 0 THEN
    RAISE EXCEPTION 'device_key wajib diisi' USING ERRCODE = 'ARG01';
  END IF;

  -- Kunci guard: serialisasi seluruh operasi siklus hidup sesi
  SELECT * INTO v_guard
  FROM public.cashier_session_guard
  WHERE id = true
  FOR UPDATE;

  IF v_guard.active_session_id IS NOT NULL THEN
    RAISE EXCEPTION 'Sudah ada sesi kasir aktif (milik pengguna lain); gunakan Force Takeover'
      USING ERRCODE = 'SES04';
  END IF;

  -- Daftarkan / perbarui perangkat (metadata audit, bukan whitelist)
  INSERT INTO public.devices (
    device_key, device_name, user_agent, platform, last_user_id, last_seen_at
  ) VALUES (
    trim(p_device_key), p_device_name, p_user_agent, p_platform, p_actor, now()
  )
  ON CONFLICT (device_key) DO UPDATE
    SET device_name  = COALESCE(EXCLUDED.device_name, public.devices.device_name),
        user_agent   = COALESCE(EXCLUDED.user_agent, public.devices.user_agent),
        platform     = COALESCE(EXCLUDED.platform, public.devices.platform),
        last_user_id = EXCLUDED.last_user_id,
        last_seen_at = now()
  RETURNING * INTO v_device;

  -- Fencing token: epoch selalu naik untuk setiap sesi baru
  INSERT INTO public.cashier_sessions (
    user_id, device_id, epoch, status, started_at, expires_at
  ) VALUES (
    p_actor,
    v_device.id,
    v_guard.current_epoch + 1,
    'ACTIVE',
    now(),
    now() + INTERVAL '24 hours'  -- TTL sesi (keputusan pemilik: 24 jam)
  )
  RETURNING * INTO v_session;

  UPDATE public.cashier_session_guard
  SET current_epoch    = v_session.epoch,
      active_session_id = v_session.id,
      updated_by        = p_actor
  WHERE id = true;

  RETURN v_session;
END;
$$;

-- ---------------------------------------------------------------------------
-- 2. Helper internal: menandai sesi EXPIRED (kadaluarsa malas) + audit.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_cashier_session_expire(
  p_session public.cashier_sessions
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID;
BEGIN
  v_actor := auth.uid();

  UPDATE public.cashier_sessions
  SET status   = 'EXPIRED',
      ended_at = COALESCE(ended_at, now()),
      ended_by = COALESCE(ended_by, v_actor)
  WHERE id = p_session.id
    AND status = 'ACTIVE';

  UPDATE public.cashier_session_guard
  SET active_session_id = NULL,
      updated_by        = COALESCE(v_actor, updated_by)
  WHERE id = true
    AND active_session_id = p_session.id;

  PERFORM public.fn_foundation_audit_write(
    'CASHIER_SESSION_EXPIRE', 'cashier_sessions', p_session.id::text, 'SUCCESS',
    p_session.id, p_session.device_id,
    jsonb_build_object('status', 'ACTIVE'),
    jsonb_build_object('status', 'EXPIRED')
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 3. cashier_session_open: aktivasi sesi (CASHIER saja).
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
    RAISE EXCEPTION 'Hanya CASHIER yang boleh membuka sesi kasir'
      USING ERRCODE = 'AUTH2';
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

  RETURN jsonb_build_object(
    'session_id', v_session.id,
    'epoch', v_session.epoch,
    'status', v_session.status,
    'started_at', v_session.started_at,
    'expires_at', v_session.expires_at,
    'device_id', v_session.device_id
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 4. cashier_session_validate: detak jantung / validasi sesi milik pemanggil.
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

  -- Hanya bisa satu sesi ACTIVE per pengguna (batasan global sesi aktif)
  SELECT * INTO v_session
  FROM public.cashier_sessions
  WHERE user_id = v_actor AND status = 'ACTIVE'
  ORDER BY started_at DESC
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Tidak ada sesi kasir aktif untuk pengguna ini'
      USING ERRCODE = 'SES01';
  END IF;

  -- Kadaluarsa malas
  IF v_session.expires_at <= now() THEN
    PERFORM public.fn_cashier_session_expire(v_session);
    RAISE EXCEPTION 'Sesi kasir telah kedaluwarsa' USING ERRCODE = 'SES03';
  END IF;

  -- Konsistensi guard: sesi ini harus tetap menjadi sesi aktif global
  SELECT * INTO v_guard FROM public.cashier_session_guard WHERE id = true;

  IF v_guard.active_session_id IS DISTINCT FROM v_session.id
     OR v_guard.current_epoch IS DISTINCT FROM v_session.epoch THEN
    PERFORM public.fn_cashier_session_expire(v_session);
    RAISE EXCEPTION 'Sesi tidak lagi menjadi sesi aktif global (fencing gagal)'
      USING ERRCODE = 'SES02';
  END IF;

  RETURN jsonb_build_object(
    'session_id', v_session.id,
    'epoch', v_session.epoch,
    'status', v_session.status,
    'started_at', v_session.started_at,
    'expires_at', v_session.expires_at,
    'seconds_remaining', EXTRACT(EPOCH FROM (v_session.expires_at - now()))::bigint
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 5. cashier_session_release: pelepasan sesi oleh pemilik sesi sendiri.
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

  RETURN jsonb_build_object(
    'released_session_id', v_session.id,
    'epoch', v_session.epoch,
    'status', 'CLOSED'
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. cashier_session_force_takeover: ambil alih paksa dengan alasan
--    (OWNER/ADMIN saja). Mencabut sesi aktif lama (REVOKED) lalu membuka
--    sesi baru untuk pemanggil, atomik dalam satu transaksi.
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
    RAISE EXCEPTION 'Hanya OWNER atau ADMIN yang boleh melakukan Force Takeover'
      USING ERRCODE = 'AUTH2';
  END IF;

  IF p_reason IS NULL OR length(trim(p_reason)) = 0 THEN
    RAISE EXCEPTION 'Alasan Force Takeover wajib diisi' USING ERRCODE = 'ARG01';
  END IF;

  IF p_device_key IS NULL OR length(trim(p_device_key)) = 0 THEN
    RAISE EXCEPTION 'device_key wajib diisi' USING ERRCODE = 'ARG01';
  END IF;

  -- Kunci guard, lalu cabut sesi aktif bila ada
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

    -- Bersihkan penunjuk guard agar sesi baru dapat dibuat
    UPDATE public.cashier_session_guard
    SET active_session_id = NULL,
        updated_by        = v_actor
    WHERE id = true;
  END IF;

  -- Buka sesi baru untuk pemanggil (guard masih terkunci di transaksi ini)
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

  RETURN jsonb_build_object(
    'revoked_session_id', v_revoked_id,
    'session', jsonb_build_object(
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
-- 7. cashier_session_assert_active: titik paksa fencing token epoch.
--    WAJIB dipanggil oleh setiap RPC transaksi (POS, retur, dll.) sebelum
--    menyentuh data, dengan session_id + epoch yang diklaim klien.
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

  -- Cek 1 (dengan kunci baris): milik pemanggil dan masih ACTIVE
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

  -- Cek 2: token epoch cocok dengan sesi
  IF v_session.epoch <> p_epoch THEN
    RAISE EXCEPTION 'Epoch sesi kedaluwarsa (fencing gagal)' USING ERRCODE = 'SES02';
  END IF;

  -- Cek 3: guard menunjuk sesi ini dengan epoch yang sama
  SELECT * INTO v_guard FROM public.cashier_session_guard WHERE id = true;

  IF v_guard.active_session_id IS DISTINCT FROM v_session.id
     OR v_guard.current_epoch IS DISTINCT FROM v_session.epoch THEN
    RAISE EXCEPTION 'Sesi tidak lagi menjadi sesi aktif global (fencing gagal)'
      USING ERRCODE = 'SES02';
  END IF;

  -- Kadaluarsa malas
  IF v_session.expires_at <= now() THEN
    PERFORM public.fn_cashier_session_expire(v_session);
    RAISE EXCEPTION 'Sesi kasir telah kedaluwarsa' USING ERRCODE = 'SES03';
  END IF;

  RETURN jsonb_build_object(
    'session_id', v_session.id,
    'epoch', v_session.epoch,
    'user_id', v_session.user_id,
    'device_id', v_session.device_id,
    'started_at', v_session.started_at,
    'expires_at', v_session.expires_at
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 8. Hak akses eksekusi.
--    Fungsi sesi: authenticated (dipanggil frontend via PostgREST RPC).
--    Helper internal & assert_active: hanya dalam kode server.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_cashier_session_create(UUID, TEXT, TEXT, TEXT, TEXT)
  FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.fn_cashier_session_expire(public.cashier_sessions)
  FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.cashier_session_open(TEXT, TEXT, TEXT, TEXT)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cashier_session_open(TEXT, TEXT, TEXT, TEXT)
  TO authenticated;

REVOKE ALL ON FUNCTION public.cashier_session_validate()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cashier_session_validate()
  TO authenticated;

REVOKE ALL ON FUNCTION public.cashier_session_release()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cashier_session_release()
  TO authenticated;

REVOKE ALL ON FUNCTION public.cashier_session_force_takeover(TEXT, TEXT, TEXT, TEXT, TEXT)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cashier_session_force_takeover(TEXT, TEXT, TEXT, TEXT, TEXT)
  TO authenticated;

REVOKE ALL ON FUNCTION public.cashier_session_assert_active(UUID, BIGINT)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cashier_session_assert_active(UUID, BIGINT)
  TO service_role;
