-- ============================================================================
-- _conc_verify.sql
-- Verifikasi KONDISI DATABASE setelah uji konkuren dua koneksi terpisah:
--   koneksi A: _conc_a.sql  (buka sesi sebagai kasir f1, tahan transaksi 3 detik)
--   koneksi B: _conc_b.sql  (buka sesi sebagai kasir f2; harus menunggu kunci
--                            guard lalu ditolak SES04)
-- Fixture: _conc_fixture.sql (kasir f1 dan f2).
--
-- Urutan jalankan:
--   1. _conc_fixture.sql                      (prakondisi: guard kosong)
--   2. _conc_a.sql di proses psql pertama, bersamaan:
--      _conc_b.sql di proses psql kedua, dimulai +-1 detik setelah A
--      (B harus butuh waktu +-2 detik: bukti ia benar-benar menunggu kunci baris
--       guard, bukan gagal seketika)
--   3. _conc_verify.sql                       (file ini)
--
-- CATATAN: _conc_setup.sql (reset epoch ke 0) TIDAK dipakai di sini. Menurunkan
-- current_epoch dapat melanggar UNIQUE (epoch) bila epoch lama sudah terpakai
-- dan bertentangan dengan aturan fencing (epoch tidak boleh turun).
-- ============================================================================

DO $$
DECLARE
  v_active_count INTEGER;
  v_active_id UUID;
  v_active_owner UUID;
  v_active_epoch BIGINT;
  v_guard_epoch BIGINT;
  v_guard_active UUID;
  v_b_sessions INTEGER;
  v_open_a INTEGER;
  v_open_b INTEGER;
BEGIN
  SELECT count(*) INTO v_active_count
  FROM public.cashier_sessions WHERE status = 'ACTIVE';

  IF v_active_count <> 1 THEN
    RAISE EXCEPTION 'CONC GAGAL: jumlah sesi ACTIVE=% (seharusnya tepat 1)', v_active_count;
  END IF;

  SELECT id, user_id, epoch INTO v_active_id, v_active_owner, v_active_epoch
  FROM public.cashier_sessions WHERE status = 'ACTIVE';

  IF v_active_owner <> 'f0000000-0000-0000-0000-0000000000f1' THEN
    RAISE EXCEPTION 'CONC GAGAL: sesi aktif bukan milik koneksi A (%)', v_active_owner;
  END IF;

  SELECT current_epoch, active_session_id INTO v_guard_epoch, v_guard_active
  FROM public.cashier_session_guard WHERE id = true;

  IF v_guard_active IS DISTINCT FROM v_active_id OR v_guard_epoch IS DISTINCT FROM v_active_epoch THEN
    RAISE EXCEPTION 'CONC GAGAL: guard (epoch=%, active=%) tidak konsisten dengan sesi (epoch=%, id=%)',
      v_guard_epoch, v_guard_active, v_active_epoch, v_active_id;
  END IF;

  SELECT count(*) INTO v_b_sessions
  FROM public.cashier_sessions WHERE user_id = 'f0000000-0000-0000-0000-0000000000f2';
  IF v_b_sessions <> 0 THEN
    RAISE EXCEPTION 'CONC GAGAL: koneksi B meninggalkan % baris sesi (seharusnya 0)', v_b_sessions;
  END IF;

  SELECT count(*) INTO v_open_a
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_OPEN' AND outcome = 'SUCCESS'
    AND actor_user_id = 'f0000000-0000-0000-0000-0000000000f1';
  SELECT count(*) INTO v_open_b
  FROM public.audit_logs
  WHERE action = 'CASHIER_SESSION_OPEN' AND outcome = 'SUCCESS'
    AND actor_user_id = 'f0000000-0000-0000-0000-0000000000f2';

  IF v_open_a <> 1 OR v_open_b <> 0 THEN
    RAISE EXCEPTION 'CONC GAGAL: audit OPEN SUCCESS A=% B=% (seharusnya 1 dan 0)', v_open_a, v_open_b;
  END IF;

  RAISE NOTICE 'CONC VERIFY OK: tepat 1 sesi ACTIVE (milik koneksi A), epoch=%, guard konsisten, koneksi B tanpa sesi, audit OPEN A=1 B=0',
    v_active_epoch;
END $$;
