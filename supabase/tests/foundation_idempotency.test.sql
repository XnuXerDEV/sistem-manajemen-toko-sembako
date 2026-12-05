-- ============================================================================
-- foundation_idempotency.test.sql
-- Skenario Pengujian Isolasi Idempotency (untuk dijalankan pada PostgreSQL 17 uji)
-- ============================================================================

BEGIN;

-- Skenario 1: Dua aktor berbeda menggunakan scope & idempotency_key yang sama
-- Harapan: Keduanya berhasil disimpan terpisah tanpa bentrok atau kebocoran data.
-- Aktor uji dibuat sebagai fixture di dalam skrip ini dan ikut dihapus oleh ROLLBACK.
DO $$
DECLARE
  v_actor_a UUID := '00000000-0000-0000-0000-000000000001';
  v_actor_b UUID := '00000000-0000-0000-0000-000000000002';
  v_key     UUID := '11111111-1111-1111-1111-111111111111';
  v_existing_hash TEXT;
BEGIN
  -- FIXTURE: buat 2 pengguna uji agar rantai FK terpenuhi
  -- (auth.users -> profiles -> api_idempotency). Sifatnya sementara:
  -- ikut terhapus saat ROLLBACK di akhir file.
  INSERT INTO auth.users (id, email, created_at, updated_at)
  VALUES
    (v_actor_a, 'uji-aktor-a@example.test', now(), now()),
    (v_actor_b, 'uji-aktor-b@example.test', now(), now());

  INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
  VALUES
    (v_actor_a, (SELECT id FROM public.roles WHERE code = 'CASHIER'),
     'CASHIER', 'Aktor Uji A', true),
    (v_actor_b, (SELECT id FROM public.roles WHERE code = 'CASHIER'),
     'CASHIER', 'Aktor Uji B', true);

  -- 1. Actor A mengirim permintaan pertama
  INSERT INTO public.api_idempotency (scope, idempotency_key, actor_user_id, request_hash, status)
  VALUES ('pos.create_sale', v_key, v_actor_a, 'hash_payload_a', 'COMPLETED');

  -- 2. Actor B mengirim permintaan dengan scope & key yang sama
  -- Harus berhasil karena actor_user_id berbeda
  INSERT INTO public.api_idempotency (scope, idempotency_key, actor_user_id, request_hash, status)
  VALUES ('pos.create_sale', v_key, v_actor_b, 'hash_payload_b', 'COMPLETED');

  -- 3. Pengiriman ulang oleh Actor A dengan key & payload sama
  -- Harus memicu unique_violation jika langsung INSERT (RPC akan mengembalikan respons lama)
  BEGIN
    INSERT INTO public.api_idempotency (scope, idempotency_key, actor_user_id, request_hash, status)
    VALUES ('pos.create_sale', v_key, v_actor_a, 'hash_payload_a', 'PROCESSING');
    RAISE EXCEPTION 'Seharusnya gagal karena duplikasi (actor_user_id, scope, idempotency_key)';
  EXCEPTION
    WHEN unique_violation THEN
      -- Perilaku yang diharapkan: RPC membaca baris lama berdasarkan auth.uid()
      SELECT request_hash INTO v_existing_hash
      FROM public.api_idempotency
      WHERE actor_user_id = v_actor_a
        AND scope = 'pos.create_sale'
        AND idempotency_key = v_key;

      IF v_existing_hash <> 'hash_payload_a' THEN
        RAISE EXCEPTION 'Hash tidak cocok';
      END IF;
  END;

  -- 4. Pengiriman ulang oleh Actor A dengan key sama tetapi request_hash berbeda.
  -- Pada level database, constraint (actor_user_id, scope, idempotency_key)
  -- WAJIB tetap menolak baris kedua apa pun isinya; inilah dasar
  -- pendeteksian anomali payload. Keputusan "replay vs tolak" adalah tugas
  -- RPC transaksi dan diuji terpisah setelah RPC tersedia.
  BEGIN
    INSERT INTO public.api_idempotency (scope, idempotency_key, actor_user_id, request_hash, status)
    VALUES ('pos.create_sale', v_key, v_actor_a, 'hash_payload_berbeda', 'PROCESSING');
    RAISE EXCEPTION 'Seharusnya gagal: key sama harus ditolak walau payload berbeda';
  EXCEPTION
    WHEN unique_violation THEN
      NULL; -- perilaku yang diharapkan
  END;
END;
$$;

ROLLBACK;
