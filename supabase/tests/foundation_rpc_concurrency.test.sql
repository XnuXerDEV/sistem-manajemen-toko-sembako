-- ============================================================================
-- foundation_rpc_concurrency.test.sql
-- Pengujian konkuren: dua koneksi membuka sesi kasir secara bersamaan.
-- Hanya satu sesi ACTIVE yang boleh ada. Row locking pada guard memastikan
-- serialisasi; yang kedua harus gagal dengan SES04.
--
-- CARA MENJALANKAN:
--   1. Jalankan setup terlebih dahulu (buat 2 pengguna kasir)
--   2. Jalankan dua koneksi secara paralel (connection A dan connection B)
--   3. Verifikasi hanya satu sesi ACTIVE yang ada
-- ============================================================================

-- Setup: 2 pengguna kasir
BEGIN;
INSERT INTO auth.users (id, email, created_at, updated_at) VALUES
  ('e0000000-0000-0000-0000-0000000000e1', 'uji-conc-a@example.test', now(), now()),
  ('e0000000-0000-0000-0000-0000000000e2', 'uji-conc-b@example.test', now(), now());

INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active) VALUES
  ('e0000000-0000-0000-0000-0000000000e1',
   (SELECT id FROM public.roles WHERE code = 'CASHIER'), 'CASHIER', 'Kasir Conc A', true),
  ('e0000000-0000-0000-0000-0000000000e2',
   (SELECT id FROM public.roles WHERE code = 'CASHIER'), 'CASHIER', 'Kasir Conc B', true);
COMMIT;


-- ---------------------------------------------------------------------------
-- Connection A: buka sesi dan tahan transaksi terbuka
-- Jalankan di sesi psql pertama dengan role authenticated untuk user e1.
-- ---------------------------------------------------------------------------
-- Connection A skrip (jalankan terpisah):
--   BEGIN;
--   SET LOCAL ROLE authenticated;
--   SELECT set_config('request.jwt.claims', '{"sub":"e0000000-0000-0000-0000-0000000000e1"}', true);
--   SELECT public.cashier_session_open('dev-conc-a', 'Conc A', 'ua', 'platform');
--   SELECT pg_sleep(3);  -- tunggu connection B mencoba
--   COMMIT;
--
-- Connection B skrip (jalankan terpisah, bersamaan dengan A):
--   BEGIN;
--   SET LOCAL ROLE authenticated;
--   SELECT set_config('request.jwt.claims', '{"sub":"e0000000-0000-0000-0000-0000000000e2"}', true);
--   DO $$
--   DECLARE v_state TEXT;
--   BEGIN
--     PERFORM public.cashier_session_open('dev-conc-b', 'Conc B', 'ua', 'platform');
--     RAISE EXCEPTION 'Connection B seharusnya mendapatkan SES04';
--   EXCEPTION
--     WHEN SQLSTATE 'SES04' THEN NULL;
--     WHEN OTHERS THEN
--       GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
--       RAISE EXCEPTION 'Connection B: diharapkan SES04, diterima % (%)', v_state, SQLERRM;
--   END $$;
--   ROLLBACK;
--
-- Verifikasi setelah keduanya selesai:
--   SELECT count(*) FROM public.cashier_sessions WHERE status = 'ACTIVE';  -- harus 1
--   SELECT current_epoch FROM public.cashier_session_guard WHERE id = true;  -- harus 1
-- ---------------------------------------------------------------------------
