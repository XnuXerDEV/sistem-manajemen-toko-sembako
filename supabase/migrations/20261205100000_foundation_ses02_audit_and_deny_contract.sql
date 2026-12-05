-- ============================================================================
-- 20261205100000_foundation_ses02_audit_and_deny_contract.sql
-- Fondasi: Audit SES02 Setiap Percobaan + Penyelarasan Kontrak Penolakan
-- Acuan: PRD v0.4 & TDD v1.1 (Tahap 4: RPC Fondasi + Keputusan Final Pemilik)
-- ============================================================================
--
-- KEPUTUSAN FINAL PEMILIK (2026-12-05) yang diimplementasikan di file ini:
--
-- 1. AUDIT SES02 - setiap percobaan validasi yang mendeteksi anomali fencing
--    menghasilkan SATU baris audit DENIED (action CASHIER_SESSION_FENCING_DENIED):
--      - TANPA deduplikasi: beberapa percobaan terhadap kondisi anomali yang
--        sama menghasilkan beberapa baris audit (satu per percobaan).
--      - Row locking: assert_active mengunci baris sesi (FOR UPDATE) sehingga
--        percobaan yang bersamaan terserialisasi dan audit konsisten.
--      - Respons penolakan memakai {ok:false} (bukan RAISE) agar baris audit
--        terkomit bersama transaksi pemanggil.
--      - Sesi yang sudah berakhir TETAP ditolak SES02 (tidak pernah dihidupkan
--        kembali) dan tetap diaudit per percobaan; klasifikasi penyebab dicatat
--        di metadata audit (session_not_active / session_not_owned /
--        session_not_found / epoch_mismatch / guard_mismatch).
--      - Tidak ada audit yang tidak semestinya: assert sukses TIDAK diaudit;
--        SES01 tetap RAISE tanpa audit; SES03 tetap expire + audit EXPIRE
--        (bukan FENCING_DENIED); jalur SES02 tidak mengubah status sesi dan
--        tidak menulis audit EXPIRE palsu.
--
-- 2. KONTRAK PENOLAKAN DATAR - {ok:false} kini membawa code & message di
--    level atas sesuai kontrak pemilik:
--        {"ok":false,"code":"SES04","message":"Sudah ada sesi kasir aktif"}
--    Objek bersarang "error" DIPERTAHANKAN (tidak ada field lama yang
--    dihapus) sehingga frontend dan pengujian yang membaca error.code tetap
--    berfungsi. Bentuk sukses tidak diubah: {"ok":true,"data":{...}}.
--
-- KEAMANAN: tidak ada perubahan GRANT/REVOKE (CREATE OR REPLACE
-- mempertahankan hak eksekusi yang sudah ada). Tidak ada perubahan skema
-- (tabel/kolom). Migration lama tidak disentuh.
-- ============================================================================


-- ---------------------------------------------------------------------------
-- 1. fn_foundation_result_deny: tambah code + message di level atas (kontrak
--    pemilik), pertahankan objek "error" untuk kompatibilitas penuh.
-- ---------------------------------------------------------------------------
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
    'code', p_code,
    'message', p_message,
    'error', jsonb_build_object(
      'code', p_code,
      'message', p_message
    ) || COALESCE(p_data, '{}'::jsonb)
  );
END;
$$;


-- ---------------------------------------------------------------------------
-- 2. cashier_session_validate: kunci baris sesi (FOR UPDATE) agar audit dan
--    perbaikan status (expire) konsisten di bawah konkurensi, dan catat
--    audit FENCING_DENIED setiap kali SES02 terdeteksi.
--    Perilaku lain tidak berubah: SES01 tetap RAISE, SES03 tetap expire +
--    {ok:false} dengan audit EXPIRE dari helper expire.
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
  LIMIT 1
  FOR UPDATE;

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
    -- Anomali fencing terdeteksi: audit DENIED per percobaan (tanpa dedup),
    -- lalu perbaiki keadaan (expire) dan tolak dengan {ok:false} agar
    -- audit + perbaikan status terkomit.
    PERFORM public.fn_foundation_audit_write(
      'CASHIER_SESSION_FENCING_DENIED', 'cashier_sessions', v_session.id::text, 'DENIED',
      v_session.id, v_session.device_id,
      jsonb_build_object('status', 'ACTIVE'),
      NULL,
      'Fencing gagal: sesi tidak lagi menjadi sesi aktif global',
      jsonb_build_object(
        'detection', 'guard_mismatch',
        'claimed_epoch', v_session.epoch,
        'guard_epoch', v_guard.current_epoch
      )
    );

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
-- 3. cashier_session_assert_active: titik paksa fencing untuk seluruh RPC
--    transaksi. Setiap deteksi SES02 kini: audit DENIED per percobaan
--    (tanpa dedup) lalu {ok:false} agar audit terkomit. Sesi TIDAK diubah
--    pada jalur SES02 (perbaikan guard adalah tugas cashier_session_recover).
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
  v_lookup public.cashier_sessions%ROWTYPE;
  v_guard public.cashier_session_guard%ROWTYPE;
  v_detection TEXT;
  v_fencing_session_id UUID := NULL;
  v_fencing_device_id UUID := NULL;
  v_actual JSONB := '{}'::jsonb;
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

  -- Cek 1 (kunci baris): milik pemanggil dan masih ACTIVE.
  -- Kunci dipegang sampai akhir transaksi sehingga percobaan yang bersamaan
  -- (assert/validate/takeover) terserialisasi dan audit konsisten.
  SELECT * INTO v_session
  FROM public.cashier_sessions
  WHERE id = p_session_id
    AND user_id = v_actor
    AND status = 'ACTIVE'
  FOR UPDATE;

  IF NOT FOUND THEN
    -- Klasifiksi penyebab dengan kunci baris pada baris yang ada (jika ada),
    -- supaya audit konsisten ketika beberapa percobaan datang bersamaan.
    SELECT * INTO v_lookup
    FROM public.cashier_sessions
    WHERE id = p_session_id
    FOR UPDATE;

    IF FOUND THEN
      v_fencing_session_id := v_lookup.id;
      v_fencing_device_id  := v_lookup.device_id;

      IF v_lookup.user_id = v_actor THEN
        -- Sesi milik sendiri yang sudah berakhir: tetap SES02 (aturan
        -- yang disepakati) dan tetap diaudit per percobaan.
        v_detection := 'session_not_active';
      ELSE
        -- Mencoba memakai sesi milik pengguna lain.
        v_detection := 'session_not_owned';
      END IF;

      v_actual := jsonb_build_object(
        'actual_status', v_lookup.status,
        'actual_epoch', v_lookup.epoch
      );
    ELSE
      -- Id sesi tidak dikenal (probe). audit_logs.session_id dibiarkan NULL
      -- karena FK menuntut sesi yang benar-benar ada; id klaim dicatat di
      -- entity_id (TEXT) dan metadata.
      v_detection := 'session_not_found';
    END IF;

    PERFORM public.fn_foundation_audit_write(
      'CASHIER_SESSION_FENCING_DENIED', 'cashier_sessions', p_session_id::text, 'DENIED',
      v_fencing_session_id, v_fencing_device_id,
      NULL, NULL,
      'Fencing gagal: klaim sesi/epoch tidak cocok dengan keadaan global',
      jsonb_build_object(
        'claimed_session_id', p_session_id,
        'claimed_epoch', p_epoch,
        'detection', v_detection
      ) || v_actual
    );

    RETURN public.fn_foundation_result_deny(
      'SES02',
      'Sesi tidak valid atau bukan sesi aktif (fencing gagal)',
      jsonb_build_object(
        'session_id', p_session_id,
        'claimed_epoch', p_epoch,
        'detection', v_detection
      )
    );
  END IF;

  -- Cek 2: token epoch cocok dengan sesi
  IF v_session.epoch <> p_epoch THEN
    PERFORM public.fn_foundation_audit_write(
      'CASHIER_SESSION_FENCING_DENIED', 'cashier_sessions', v_session.id::text, 'DENIED',
      v_session.id, v_session.device_id,
      NULL, NULL,
      'Fencing gagal: epoch yang diklaim kedaluwarsa',
      jsonb_build_object(
        'claimed_epoch', p_epoch,
        'actual_epoch', v_session.epoch,
        'detection', 'epoch_mismatch'
      )
    );

    RETURN public.fn_foundation_result_deny(
      'SES02',
      'Epoch sesi kedaluwarsa (fencing gagal)',
      jsonb_build_object(
        'session_id', v_session.id,
        'claimed_epoch', p_epoch,
        'actual_epoch', v_session.epoch
      )
    );
  END IF;

  -- Cek 3: guard menunjuk sesi ini dengan epoch yang sama
  SELECT * INTO v_guard FROM public.cashier_session_guard WHERE id = true;

  IF v_guard.active_session_id IS DISTINCT FROM v_session.id
     OR v_guard.current_epoch IS DISTINCT FROM v_session.epoch THEN
    PERFORM public.fn_foundation_audit_write(
      'CASHIER_SESSION_FENCING_DENIED', 'cashier_sessions', v_session.id::text, 'DENIED',
      v_session.id, v_session.device_id,
      NULL, NULL,
      'Fencing gagal: sesi bukan sesi aktif global',
      jsonb_build_object(
        'claimed_epoch', p_epoch,
        'guard_epoch', v_guard.current_epoch,
        'detection', 'guard_mismatch'
      )
    );

    RETURN public.fn_foundation_result_deny(
      'SES02',
      'Sesi tidak lagi menjadi sesi aktif global (fencing gagal)',
      jsonb_build_object(
        'session_id', v_session.id,
        'claimed_epoch', p_epoch,
        'guard_epoch', v_guard.current_epoch
      )
    );
  END IF;

  -- Kadaluarsa malas (SES03) - bukan anomali fencing; expire + audit EXPIRE
  -- dari helper expire, respons {ok:false} tanpa audit FENCING_DENIED.
  IF v_session.expires_at <= now() THEN
    PERFORM public.fn_cashier_session_expire(v_session);
    RETURN public.fn_foundation_result_deny(
      'SES03',
      'Sesi kasir telah kedaluwarsa',
      jsonb_build_object('session_id', v_session.id, 'epoch', v_session.epoch)
    );
  END IF;

  -- Sukses: TIDAK diaudit (tidak ada audit yang tidak semestinya).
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
