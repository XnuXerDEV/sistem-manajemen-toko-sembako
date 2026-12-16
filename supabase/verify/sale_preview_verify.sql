-- ============================================================================
-- supabase/verify/sale_preview_verify.sql
-- Tahap 7c-1: verifikasi pratinjau penjualan (hitung saja, tanpa menyimpan).
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- Fixture satuan/produk/harga/batch/pelanggan dibuat sendiri di dalam
-- transaksi uji dengan awalan unik per jalankan (tahan data lama). Preview
-- dibuktikan tidak mengubah stock_movements, saldo batch, audit_logs, dan
-- konsumsi approval sama sekali.
-- Hasil akhir: satu tabel pemeriksaan | hasil_diharapkan | hasil_aktual | lulus.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut INTEGER PRIMARY KEY,
  pemeriksaan TEXT NOT NULL,
  hasil_diharapkan TEXT NOT NULL,
  hasil_aktual TEXT,
  lulus BOOLEAN
) ON COMMIT DROP;
CREATE TEMP TABLE _sp_fixture (
  label TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _sp_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _sp_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE ON _sp_values TO authenticated;

CREATE OR REPLACE FUNCTION pg_temp.catat(
  p_urut INTEGER, p_nama TEXT, p_harap TEXT, p_aktual TEXT, p_lulus BOOLEAN
)
RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO _verifikasi VALUES (p_urut, p_nama, p_harap, p_aktual, p_lulus);
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.catat(
  p_urut INTEGER, p_nama TEXT, p_harap TEXT, p_aktual BOOLEAN, p_lulus BOOLEAN
) RETURNS VOID LANGUAGE sql AS $$
  SELECT pg_temp.catat(p_urut, p_nama, p_harap, p_aktual::TEXT, p_lulus);
$$;
CREATE OR REPLACE FUNCTION pg_temp.catat_rpc(
  p_urut INTEGER, p_nama TEXT, p_harap TEXT, p_hasil JSONB, p_kode TEXT DEFAULT NULL
)
RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE
  v_lulus BOOLEAN;
BEGIN
  IF p_kode IS NULL THEN
    v_lulus := p_hasil->>'ok' = 'true';
  ELSE
    v_lulus := p_hasil->>'ok' = 'false'
      AND COALESCE(p_hasil->>'code', p_hasil->'error'->>'code') = p_kode;
  END IF;
  INSERT INTO _verifikasi VALUES (
    p_urut, p_nama, p_harap, COALESCE(p_hasil::TEXT, 'NULL'), v_lulus
  );
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.set_claims(p_user UUID, p_amr_age_seconds INTEGER DEFAULT NULL)
RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE
  v_claims JSONB := jsonb_build_object('sub', p_user);
BEGIN
  IF p_amr_age_seconds IS NOT NULL THEN
    v_claims := v_claims || jsonb_build_object(
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'password',
        'timestamp', floor(extract(epoch FROM clock_timestamp()))::BIGINT - p_amr_age_seconds
      ))
    );
  END IF;
  PERFORM set_config('request.jwt.claims', v_claims::TEXT, true);
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.sp_line(
  p_product UUID, p_unit UUID, p_quantity TEXT,
  p_use_wholesale BOOLEAN DEFAULT false, p_discount BIGINT DEFAULT 0
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product, 'unit_id', p_unit, 'quantity', p_quantity,
    'use_wholesale', p_use_wholesale, 'discount_amount', p_discount)
$$;
CREATE OR REPLACE FUNCTION pg_temp.sp_peek(p_product UUID, p_location UUID, p_qty NUMERIC)
RETURNS JSONB LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT public.fn_sale_fifo_peek(p_product, p_location, p_qty)
$$;
CREATE OR REPLACE FUNCTION pg_temp.sp_fifo_plan(p_product UUID, p_location UUID, p_qty NUMERIC)
RETURNS JSONB LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT public.fn_stock_fifo_plan(p_product, p_location, p_qty)
$$;
CREATE OR REPLACE FUNCTION pg_temp.sp_cash_open_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.cash_sessions WHERE status = 'OPEN'
$$;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.set_claims(UUID, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sp_line(UUID, UUID, TEXT, BOOLEAN, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sp_peek(UUID, UUID, NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sp_fifo_plan(UUID, UUID, NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sp_cash_open_count() TO authenticated;

-- ---------------------------------------------------------------------------
-- ACL: hanya sale_preview publik; fungsi internal tanpa authenticated.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(1, 'ACL: sale_preview publik; fn_sale_calculate & fn_sale_fifo_peek internal',
  'rpc=1 internal=2', q.aktual, q.ok)
FROM (
  SELECT format('rpc=%s internal=%s',
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'sale_preview'
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')),
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('fn_sale_calculate', 'fn_sale_fifo_peek')
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE'))) AS aktual,
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'sale_preview'
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 1
    AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('fn_sale_calculate', 'fn_sale_fifo_peek')
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 2 AS ok
) q;

-- ---------------------------------------------------------------------------
-- Fixture pengguna: OWNER/ADMIN/CASHIER dipakai ulang; CASHIER_BAD nonaktif.
-- ---------------------------------------------------------------------------
DO $fixtures$
DECLARE
  v_label TEXT;
  v_uid UUID;
  v_role_id UUID;
  v_role TEXT;
BEGIN
  FOREACH v_label IN ARRAY ARRAY['OWNER', 'ADMIN', 'CASHIER'] LOOP
    v_role := v_label;
    SELECT user_id INTO v_uid FROM public.profiles
    WHERE role_code = v_role ORDER BY user_id LIMIT 1;
    IF v_uid IS NULL THEN
      v_uid := gen_random_uuid();
      INSERT INTO auth.users (id, email, created_at, updated_at)
      VALUES (v_uid, 'sp7c-' || lower(v_label) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Tahap 7c1 ' || v_label, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _sp_fixture VALUES (v_label, v_uid);
    v_uid := NULL;
  END LOOP;
  -- Pengguna nonaktif untuk uji AUTH1 profil nonaktif.
  v_uid := gen_random_uuid();
  INSERT INTO auth.users (id, email, created_at, updated_at)
  VALUES (v_uid, 'sp7c-bad-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
  SELECT id INTO v_role_id FROM public.roles WHERE code = 'CASHIER';
  INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
  VALUES (v_uid, v_role_id, 'CASHIER', 'Tahap 7c1 CASHIER_BAD', false);
  INSERT INTO _sp_fixture VALUES ('CASHIER_BAD', v_uid);
END;
$fixtures$;

INSERT INTO _sp_values (key, value) VALUES
  ('prefix', 'sp7c-' || replace(gen_random_uuid()::TEXT, '-', '')),
  ('phone_a', '0812' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('phone_b', '0813' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('phone_c', '0814' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0'));

-- Sesi kasir fixture untuk kasir utama (device session).
UPDATE public.cashier_session_guard SET active_session_id = NULL WHERE id = true;
UPDATE public.cashier_sessions
SET status = 'REVOKED', ended_at = clock_timestamp(), revocation_reason = 'verifier 7c1'
WHERE status = 'ACTIVE';
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _sp_fixture WHERE label = 'CASHIER'));
DO $cashier_fixture$
DECLARE
  v_open JSONB;
BEGIN
  v_open := public.cashier_session_open(
    'sp7c-device-' || substr(gen_random_uuid()::TEXT, 1, 8), 'Verify 7c1', 'ua', 'sql');
  IF v_open->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture sesi kasir gagal: %', v_open;
  END IF;
  INSERT INTO _sp_values (key, value) VALUES
    ('k_cashier_session', v_open #>> '{data,session_id}'),
    ('k_epoch', v_open #>> '{data,epoch}');
END;
$cashier_fixture$;

-- ---------------------------------------------------------------------------
-- Fixture master sebagai ADMIN: satuan, kategori, produk, HPP, harga,
-- konversi, harga pelanggan. Lalu batch langsung sebagai postgres.
-- Produk: P1 beras (grosir+customer+FIFO), P2 telur, P3 minyak (stok kurang),
-- P4 gula (dus), P5 tanpa harga, P6 qty01, P7 refcost, P8 equal.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'));
INSERT INTO _sp_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sp_values WHERE key = 'prefix') || '-kg', 'Kilogram 7c1', true, true, NULL) AS j) q;
INSERT INTO _sp_values (key, value)
SELECT 'u_pcs', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sp_values WHERE key = 'prefix') || '-pcs', 'Pcs 7c1', false, true, NULL) AS j) q;
INSERT INTO _sp_values (key, value)
SELECT 'u_dus', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sp_values WHERE key = 'prefix') || '-dus', 'Dus 7c1', true, true, NULL) AS j) q;
INSERT INTO _sp_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert((SELECT value FROM _sp_values WHERE key = 'prefix') || '-Cat', NULL, true, NULL) AS j) q;

INSERT INTO _sp_values (key, value)
SELECT 'p1', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sp_values WHERE key = 'prefix') || ' Beras',
  (SELECT value::UUID FROM _sp_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), 0, NULL) AS j) q;
INSERT INTO _sp_values (key, value)
SELECT 'p2', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sp_values WHERE key = 'prefix') || ' Telur',
  (SELECT value::UUID FROM _sp_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'), 0, NULL) AS j) q;
INSERT INTO _sp_values (key, value)
SELECT 'p3', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sp_values WHERE key = 'prefix') || ' Minyak',
  (SELECT value::UUID FROM _sp_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), 0, NULL) AS j) q;
INSERT INTO _sp_values (key, value)
SELECT 'p4', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sp_values WHERE key = 'prefix') || ' Gula',
  (SELECT value::UUID FROM _sp_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), 0, NULL) AS j) q;
INSERT INTO _sp_values (key, value)
SELECT 'p5', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sp_values WHERE key = 'prefix') || ' TanpaHarga',
  (SELECT value::UUID FROM _sp_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), 0, NULL) AS j) q;
INSERT INTO _sp_values (key, value)
SELECT 'p6', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sp_values WHERE key = 'prefix') || ' QtyTest',
  (SELECT value::UUID FROM _sp_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), 0, NULL) AS j) q;
INSERT INTO _sp_values (key, value)
SELECT 'p7', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sp_values WHERE key = 'prefix') || ' RefCost',
  (SELECT value::UUID FROM _sp_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), 0, NULL) AS j) q;
INSERT INTO _sp_values (key, value)
SELECT 'p8', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sp_values WHERE key = 'prefix') || ' Equal',
  (SELECT value::UUID FROM _sp_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), 0, NULL) AS j) q;

-- HPP referensi dulu (price_set mensyaratkan reference_cost).
DO $costs$
BEGIN
  PERFORM public.master_cost_set((SELECT value::UUID FROM _sp_values WHERE key = 'p1'), 5000, 'fixture 7c1');
  PERFORM public.master_cost_set((SELECT value::UUID FROM _sp_values WHERE key = 'p2'), 2000, 'fixture 7c1');
  PERFORM public.master_cost_set((SELECT value::UUID FROM _sp_values WHERE key = 'p3'), 10000, 'fixture 7c1');
  PERFORM public.master_cost_set((SELECT value::UUID FROM _sp_values WHERE key = 'p4'), 4000, 'fixture 7c1');
  PERFORM public.master_cost_set((SELECT value::UUID FROM _sp_values WHERE key = 'p5'), 1000, 'fixture 7c1');
  PERFORM public.master_cost_set((SELECT value::UUID FROM _sp_values WHERE key = 'p6'), 1000, 'fixture 7c1');
  PERFORM public.master_cost_set((SELECT value::UUID FROM _sp_values WHERE key = 'p7'), 9000, 'fixture 7c1');
  PERFORM public.master_cost_set((SELECT value::UUID FROM _sp_values WHERE key = 'p8'), 1000, 'fixture 7c1');
END;
$costs$;

-- Konversi sebelum harga satuan non-dasar.
DO $convs$
BEGIN
  PERFORM public.master_conversion_set(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p4'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_dus'), 5, 'fixture 7c1');
  PERFORM public.master_conversion_set(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p6'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_dus'), 2.5, 'fixture 7c1');
END;
$convs$;

DO $prices$
BEGIN
  PERFORM public.master_price_set((SELECT value::UUID FROM _sp_values WHERE key = 'p1'), 'NORMAL',
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), NULL, 10000, 'fixture 7c1');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sp_values WHERE key = 'p1'), 'WHOLESALE',
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), 3, 9500, 'fixture 7c1');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sp_values WHERE key = 'p1'), 'WHOLESALE',
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), 10, 9000, 'fixture 7c1');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sp_values WHERE key = 'p2'), 'NORMAL',
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'), NULL, 3000, 'fixture 7c1');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sp_values WHERE key = 'p3'), 'NORMAL',
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), NULL, 12000, 'fixture 7c1');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sp_values WHERE key = 'p4'), 'NORMAL',
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), NULL, 6000, 'fixture 7c1');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sp_values WHERE key = 'p4'), 'NORMAL',
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_dus'), NULL, 25000, 'fixture 7c1');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sp_values WHERE key = 'p6'), 'NORMAL',
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_dus'), NULL, 3000, 'fixture 7c1');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sp_values WHERE key = 'p7'), 'NORMAL',
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), NULL, 10000, 'fixture 7c1');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sp_values WHERE key = 'p8'), 'NORMAL',
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), NULL, 5000, 'fixture 7c1');
END;
$prices$;

RESET ROLE;
-- Pelanggan langsung sebagai postgres (custA beraturan, custB tanpa, custC nonaktif).
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sp_values WHERE key = 'prefix') || ' CustA',
    (SELECT value FROM _sp_values WHERE key = 'phone_a'), (SELECT value FROM _sp_values WHERE key = 'phone_a'), true,
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sp_values (key, value) SELECT 'cust_a', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sp_values WHERE key = 'prefix') || ' CustB',
    (SELECT value FROM _sp_values WHERE key = 'phone_b'), (SELECT value FROM _sp_values WHERE key = 'phone_b'), true,
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sp_values (key, value) SELECT 'cust_b', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sp_values WHERE key = 'prefix') || ' CustC',
    (SELECT value FROM _sp_values WHERE key = 'phone_c'), (SELECT value FROM _sp_values WHERE key = 'phone_c'), false,
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sp_values (key, value) SELECT 'cust_c', id::TEXT FROM ins;

-- Batch fixture langsung: Toko + Gudang (untuk bukti Gudang diabaikan).
INSERT INTO _sp_values (key, value) VALUES
  ('loc_store', (SELECT id::TEXT FROM public.stock_locations WHERE code = 'STORE')),
  ('loc_warehouse', (SELECT id::TEXT FROM public.stock_locations WHERE code = 'WAREHOUSE'));
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-910001', (SELECT value::UUID FROM _sp_values WHERE key = 'p1'), 'OPENING', 9000, 100,
    clock_timestamp() - interval '3 days', 'AVAILABLE',
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sp_values (key, value) SELECT 'p1_b1', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-910002', (SELECT value::UUID FROM _sp_values WHERE key = 'p1'), 'OPENING', 6000, 100,
    clock_timestamp() - interval '1 day', 'AVAILABLE',
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sp_values (key, value) SELECT 'p1_b2', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-910003', (SELECT value::UUID FROM _sp_values WHERE key = 'p1'), 'OPENING', 1000, 50,
    clock_timestamp() - interval '4 days', 'AVAILABLE',
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sp_values (key, value) SELECT 'p1_bw', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-910004', (SELECT value::UUID FROM _sp_values WHERE key = 'p2'), 'OPENING', 1000, 10,
    clock_timestamp() - interval '2 days', 'AVAILABLE',
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sp_values (key, value) SELECT 'p2_b1', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-910005', (SELECT value::UUID FROM _sp_values WHERE key = 'p3'), 'OPENING', 11000, 5,
    clock_timestamp() - interval '2 days', 'AVAILABLE',
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sp_values (key, value) SELECT 'p3_b1', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-910006', (SELECT value::UUID FROM _sp_values WHERE key = 'p3'), 'OPENING', 1000, 100,
    clock_timestamp() - interval '5 days', 'AVAILABLE',
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sp_values (key, value) SELECT 'p3_bw', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-910007', (SELECT value::UUID FROM _sp_values WHERE key = 'p4'), 'OPENING', 4500, 100,
    clock_timestamp() - interval '2 days', 'AVAILABLE',
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sp_values (key, value) SELECT 'p4_b1', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-910008', (SELECT value::UUID FROM _sp_values WHERE key = 'p5'), 'OPENING', 1000, 10,
    clock_timestamp() - interval '2 days', 'AVAILABLE',
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sp_values (key, value) SELECT 'p5_b1', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-910009', (SELECT value::UUID FROM _sp_values WHERE key = 'p6'), 'OPENING', 1000, 100,
    clock_timestamp() - interval '2 days', 'AVAILABLE',
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sp_values (key, value) SELECT 'p6_b1', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-910010', (SELECT value::UUID FROM _sp_values WHERE key = 'p7'), 'OPENING', 1000, 1,
    clock_timestamp() - interval '2 days', 'AVAILABLE',
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sp_values (key, value) SELECT 'p7_b1', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-910011', (SELECT value::UUID FROM _sp_values WHERE key = 'p8'), 'OPENING', 5000, 10,
    clock_timestamp() - interval '2 days', 'AVAILABLE',
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sp_values (key, value) SELECT 'p8_b1', id::TEXT FROM ins;

SELECT set_config('app.stock_apply', 'on', true);
INSERT INTO public.inventory_batch_balances (batch_id, location_id, quantity) VALUES
  ((SELECT value::UUID FROM _sp_values WHERE key = 'p1_b1'), (SELECT value::UUID FROM _sp_values WHERE key = 'loc_store'), 100),
  ((SELECT value::UUID FROM _sp_values WHERE key = 'p1_b2'), (SELECT value::UUID FROM _sp_values WHERE key = 'loc_store'), 100),
  ((SELECT value::UUID FROM _sp_values WHERE key = 'p1_bw'), (SELECT value::UUID FROM _sp_values WHERE key = 'loc_warehouse'), 50),
  ((SELECT value::UUID FROM _sp_values WHERE key = 'p2_b1'), (SELECT value::UUID FROM _sp_values WHERE key = 'loc_store'), 10),
  ((SELECT value::UUID FROM _sp_values WHERE key = 'p3_b1'), (SELECT value::UUID FROM _sp_values WHERE key = 'loc_store'), 5),
  ((SELECT value::UUID FROM _sp_values WHERE key = 'p3_bw'), (SELECT value::UUID FROM _sp_values WHERE key = 'loc_warehouse'), 100),
  ((SELECT value::UUID FROM _sp_values WHERE key = 'p4_b1'), (SELECT value::UUID FROM _sp_values WHERE key = 'loc_store'), 100),
  ((SELECT value::UUID FROM _sp_values WHERE key = 'p5_b1'), (SELECT value::UUID FROM _sp_values WHERE key = 'loc_store'), 10),
  ((SELECT value::UUID FROM _sp_values WHERE key = 'p6_b1'), (SELECT value::UUID FROM _sp_values WHERE key = 'loc_store'), 100),
  ((SELECT value::UUID FROM _sp_values WHERE key = 'p7_b1'), (SELECT value::UUID FROM _sp_values WHERE key = 'loc_store'), 1),
  ((SELECT value::UUID FROM _sp_values WHERE key = 'p8_b1'), (SELECT value::UUID FROM _sp_values WHERE key = 'loc_store'), 10);
SELECT set_config('app.stock_apply', 'off', true);

-- Produk nonaktif langsung (untuk uji MD02 produk nonaktif).
WITH ins AS (
  INSERT INTO public.products
    (sku, name, category_id, base_unit_id, purchase_unit_id, sale_unit_id, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sp_values WHERE key = 'prefix') || '-INACTIVE',
    (SELECT value FROM _sp_values WHERE key = 'prefix') || ' Nonaktif',
    (SELECT value::UUID FROM _sp_values WHERE key = 'cat'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), false,
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sp_values (key, value) SELECT 'p_inactive', id::TEXT FROM ins;

-- Harga khusus pelanggan A untuk P1.
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'));
INSERT INTO _sp_values (key, value)
SELECT 'cust_rule', j ->> 'ok'
FROM (SELECT public.master_customer_price_set(
  (SELECT value::UUID FROM _sp_values WHERE key = 'cust_a'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), 7000, 'fixture 7c1') AS j) q;

SELECT pg_temp.catat(2, 'Fixture siap: 8 produk, harga, batch Toko/Gudang, 2 pelanggan aktif',
  'semua id terisi; rule ok',
  format('p1=%s p4=%s cust=%s rule=%s store=%s',
    (SELECT value IS NOT NULL FROM _sp_values WHERE key = 'p1'),
    (SELECT value IS NOT NULL FROM _sp_values WHERE key = 'p4'),
    (SELECT value IS NOT NULL FROM _sp_values WHERE key = 'cust_a'),
    (SELECT value FROM _sp_values WHERE key = 'cust_rule'),
    (SELECT value IS NOT NULL FROM _sp_values WHERE key = 'loc_store')),
  (SELECT count(*) FROM _sp_values WHERE key IN
    ('u_kg','u_pcs','u_dus','cat','p1','p2','p3','p4','p5','p6','p7','p8','cust_a','cust_b','loc_store','p_inactive')
    AND value IS NOT NULL) = 16
  AND (SELECT value FROM _sp_values WHERE key = 'cust_rule') = 'true');

-- Kasir dengan sesi kasir valid untuk panggilan preview berikut.
SELECT pg_temp.set_claims((SELECT user_id FROM _sp_fixture WHERE label = 'CASHIER'));

-- ---------------------------------------------------------------------------
-- Harga: normal, grosir (tier), pelanggan menang, PRC01, konversi dus.
-- ---------------------------------------------------------------------------
INSERT INTO _sp_values (key, value)
SELECT 'r_normal', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '2')),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(3, 'Harga normal: subtotal, stok Toko 200, below_cost false, can_checkout',
  'NORMAL 10000x2=20000 avail=200 below=false can=true',
  (SELECT value FROM _sp_values WHERE key = 'r_normal'),
  (SELECT value::JSONB #>> '{data,lines,0,price_source}' FROM _sp_values WHERE key = 'r_normal') = 'NORMAL'
  AND (SELECT value::JSONB #>> '{data,lines,0,line_subtotal}' FROM _sp_values WHERE key = 'r_normal') = '20000'
  AND (SELECT value::JSONB #>> '{data,lines,0,store_available_base_quantity}' FROM _sp_values WHERE key = 'r_normal')::NUMERIC = 200
  AND (SELECT value::JSONB #>> '{data,lines,0,below_cost}' FROM _sp_values WHERE key = 'r_normal') = 'false'
  AND (SELECT value::JSONB #>> '{data,can_checkout}' FROM _sp_values WHERE key = 'r_normal') = 'true'
  AND (SELECT value::JSONB #>> '{data,total_exact}' FROM _sp_values WHERE key = 'r_normal') = '20000');

INSERT INTO _sp_values (key, value)
SELECT 'r_wholesale10', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '10', true)),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(4, 'Grosir tier terbesar terpenuhi (min10 -> 9000)',
  'WHOLESALE subtotal=90000',
  (SELECT value FROM _sp_values WHERE key = 'r_wholesale10'),
  (SELECT value::JSONB #>> '{data,lines,0,price_source}' FROM _sp_values WHERE key = 'r_wholesale10') = 'WHOLESALE'
  AND (SELECT value::JSONB #>> '{data,lines,0,unit_price}' FROM _sp_values WHERE key = 'r_wholesale10') = '9000'
  AND (SELECT value::JSONB #>> '{data,lines,0,line_subtotal}' FROM _sp_values WHERE key = 'r_wholesale10') = '90000');

INSERT INTO _sp_values (key, value)
SELECT 'r_wholesale3', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '3', true)),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(5, 'Grosir tier menengah (min3 -> 9500)',
  'WHOLESALE subtotal=28500',
  (SELECT value FROM _sp_values WHERE key = 'r_wholesale3'),
  (SELECT value::JSONB #>> '{data,lines,0,unit_price}' FROM _sp_values WHERE key = 'r_wholesale3') = '9500'
  AND (SELECT value::JSONB #>> '{data,lines,0,line_subtotal}' FROM _sp_values WHERE key = 'r_wholesale3') = '28500');

INSERT INTO _sp_values (key, value)
SELECT 'r_wholesale_unmet', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '2', true)),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(6, 'Grosir belum terpenuhi -> PRC02, dihitung normal sebagai informasi',
  'issue PRC02; source=NORMAL price=10000 can=false',
  (SELECT value FROM _sp_values WHERE key = 'r_wholesale_unmet'),
  (SELECT value::JSONB #>> '{data,lines,0,issues,0,code}' FROM _sp_values WHERE key = 'r_wholesale_unmet') = 'PRC02'
  AND (SELECT value::JSONB #>> '{data,lines,0,price_source}' FROM _sp_values WHERE key = 'r_wholesale_unmet') = 'NORMAL'
  AND (SELECT value::JSONB #>> '{data,lines,0,unit_price}' FROM _sp_values WHERE key = 'r_wholesale_unmet') = '10000'
  AND (SELECT value::JSONB #>> '{data,can_checkout}' FROM _sp_values WHERE key = 'r_wholesale_unmet') = 'false');

INSERT INTO _sp_values (key, value)
SELECT 'r_customer', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '10', true)),
  (SELECT value::UUID FROM _sp_values WHERE key = 'cust_a'), NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(7, 'Harga pelanggan menang atas grosir walau use_wholesale',
  'CUSTOMER 7000 subtotal=70000',
  (SELECT value FROM _sp_values WHERE key = 'r_customer'),
  (SELECT value::JSONB #>> '{data,lines,0,price_source}' FROM _sp_values WHERE key = 'r_customer') = 'CUSTOMER'
  AND (SELECT value::JSONB #>> '{data,lines,0,unit_price}' FROM _sp_values WHERE key = 'r_customer') = '7000'
  AND (SELECT value::JSONB #>> '{data,lines,0,line_subtotal}' FROM _sp_values WHERE key = 'r_customer') = '70000');

INSERT INTO _sp_values (key, value)
SELECT 'r_other_customer', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '10', true)),
  (SELECT value::UUID FROM _sp_values WHERE key = 'cust_b'), NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(8, 'Pelanggan lain tidak kena harga khusus (tetap grosir)',
  'WHOLESALE 9000',
  (SELECT value FROM _sp_values WHERE key = 'r_other_customer'),
  (SELECT value::JSONB #>> '{data,lines,0,price_source}' FROM _sp_values WHERE key = 'r_other_customer') = 'WHOLESALE'
  AND (SELECT value::JSONB #>> '{data,lines,0,unit_price}' FROM _sp_values WHERE key = 'r_other_customer') = '9000');

INSERT INTO _sp_values (key, value)
SELECT 'r_prc01', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p5'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(9, 'Tanpa harga -> PRC01 per baris, harga/subtotal null, can_checkout false',
  'ok=true issue=PRC01 price=null can=false',
  (SELECT value FROM _sp_values WHERE key = 'r_prc01'),
  (SELECT value::JSONB ->> 'ok' FROM _sp_values WHERE key = 'r_prc01') = 'true'
  AND (SELECT value::JSONB #>> '{data,lines,0,issues,0,code}' FROM _sp_values WHERE key = 'r_prc01') = 'PRC01'
  AND jsonb_typeof((SELECT value::JSONB #> '{data,lines,0,unit_price}' FROM _sp_values WHERE key = 'r_prc01')) = 'null'
  AND (SELECT value::JSONB #>> '{data,can_checkout}' FROM _sp_values WHERE key = 'r_prc01') = 'false');

INSERT INTO _sp_values (key, value)
SELECT 'r_dus', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p4'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_dus'), '2')),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(10, 'Satuan dus: base_quantity=10kg, subtotal dus, stok dalam kg',
  'base=10 subtotal=50000 avail=100',
  (SELECT value FROM _sp_values WHERE key = 'r_dus'),
  (SELECT value::JSONB #>> '{data,lines,0,base_quantity}' FROM _sp_values WHERE key = 'r_dus')::NUMERIC = 10
  AND (SELECT value::JSONB #>> '{data,lines,0,line_subtotal}' FROM _sp_values WHERE key = 'r_dus') = '50000'
  AND (SELECT value::JSONB #>> '{data,lines,0,store_available_base_quantity}' FROM _sp_values WHERE key = 'r_dus')::NUMERIC = 100);

-- ---------------------------------------------------------------------------
-- Diskon: normal OK (+approvals), grosir/khusus PRC03, lebih PRC04, penuh MD02.
-- ---------------------------------------------------------------------------
INSERT INTO _sp_values (key, value)
SELECT 'r_discount_ok', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1', false, 1500)),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(11, 'Diskon normal OK: net 8500 + approvals_required DISCOUNT subjek persis',
  'net=8500; DISCOUNT amount=1500 subject sesuai kontrak',
  (SELECT value FROM _sp_values WHERE key = 'r_discount_ok'),
  (SELECT value::JSONB #>> '{data,lines,0,line_net}' FROM _sp_values WHERE key = 'r_discount_ok') = '8500'
  AND (SELECT value::JSONB #>> '{data,approvals_required,0,action}' FROM _sp_values WHERE key = 'r_discount_ok') = 'DISCOUNT'
  AND (SELECT value::JSONB #>> '{data,approvals_required,0,amount}' FROM _sp_values WHERE key = 'r_discount_ok') = '1500'
  AND (SELECT value::JSONB #> '{data,approvals_required,0,subject}' FROM _sp_values WHERE key = 'r_discount_ok')
      = jsonb_build_object('op', 'SALE_DISCOUNT', 'customer_id', NULL,
          'lines', jsonb_build_array(jsonb_build_object(
            'product_id', (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
            'unit_id', (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
            'quantity', '1.000', 'discount_amount', 1500))));

INSERT INTO _sp_values (key, value)
SELECT 'r_discount_wholesale', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '10', true, 1000)),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(12, 'Diskon pada harga grosir -> PRC03 per baris (ok tetap true)',
  '{ok:true, issue PRC03}',
  (SELECT value::JSONB FROM _sp_values WHERE key = 'r_discount_wholesale'));
INSERT INTO _sp_values (key, value)
SELECT 'r_discount_customer', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1', false, 1000)),
  (SELECT value::UUID FROM _sp_values WHERE key = 'cust_a'), NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(13, 'Diskon pada harga khusus pelanggan -> PRC03',
  'ok=true issue=PRC03 discount tidak diterapkan',
  (SELECT value FROM _sp_values WHERE key = 'r_discount_customer'),
  (SELECT value::JSONB ->> 'ok' FROM _sp_values WHERE key = 'r_discount_customer') = 'true'
  AND (SELECT value::JSONB #>> '{data,lines,0,issues,0,code}' FROM _sp_values WHERE key = 'r_discount_customer') = 'PRC03'
  AND (SELECT value::JSONB #>> '{data,lines,0,discount_amount}' FROM _sp_values WHERE key = 'r_discount_customer') = '0');

INSERT INTO _sp_values (key, value)
SELECT 'r_discount_over', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'), '1', false, 3001)),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(14, 'Diskon melebihi subtotal -> PRC04',
  'ok=true issue=PRC04 can=false',
  (SELECT value FROM _sp_values WHERE key = 'r_discount_over'),
  (SELECT value::JSONB ->> 'ok' FROM _sp_values WHERE key = 'r_discount_over') = 'true'
  AND (SELECT value::JSONB #>> '{data,lines,0,issues,0,code}' FROM _sp_values WHERE key = 'r_discount_over') = 'PRC04'
  AND (SELECT value::JSONB #>> '{data,can_checkout}' FROM _sp_values WHERE key = 'r_discount_over') = 'false');

INSERT INTO _sp_values (key, value)
SELECT 'r_discount_full', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'), '1', false, 3000)),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(15, 'Total_exact 0 (diskon penuh) -> MD02 seluruh panggilan',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sp_values WHERE key = 'r_discount_full'), 'MD02');

-- ---------------------------------------------------------------------------
-- Di bawah HPP: di atas FIFO, sama dengan FIFO, di bawah FIFO (bukan ref),
-- fallback reference_cost saat stok kurang.
-- ---------------------------------------------------------------------------
INSERT INTO _sp_values (key, value)
SELECT 'r_below_above', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(16, 'Di atas HPP FIFO: below_cost false',
  '10000 >= FIFO 9000 -> false; approvals kosong',
  (SELECT value FROM _sp_values WHERE key = 'r_below_above'),
  (SELECT value::JSONB #>> '{data,lines,0,below_cost}' FROM _sp_values WHERE key = 'r_below_above') = 'false'
  AND (SELECT value::JSONB #>> '{data,approvals_required}' FROM _sp_values WHERE key = 'r_below_above') = '[]');

INSERT INTO _sp_values (key, value)
SELECT 'r_below_equal', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p8'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '2')),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(17, 'Sama dengan HPP FIFO: below_cost false',
  'net 10000 = FIFO 10000 -> false',
  (SELECT value FROM _sp_values WHERE key = 'r_below_equal'),
  (SELECT value::JSONB #>> '{data,lines,0,below_cost}' FROM _sp_values WHERE key = 'r_below_equal') = 'false');

INSERT INTO _sp_values (key, value)
SELECT 'r_below_fifo', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
  (SELECT value::UUID FROM _sp_values WHERE key = 'cust_a'), NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(18, 'Di bawah HPP FIFO tertua (bukan reference_cost): below_cost true + approval',
  'net 7000 < FIFO 9000 (ref 5000) -> true; BELOW_COST_SALE amount=7000',
  (SELECT value FROM _sp_values WHERE key = 'r_below_fifo'),
  (SELECT value::JSONB #>> '{data,lines,0,below_cost}' FROM _sp_values WHERE key = 'r_below_fifo') = 'true'
  AND (SELECT value::JSONB #>> '{data,approvals_required,0,action}' FROM _sp_values WHERE key = 'r_below_fifo') = 'BELOW_COST_SALE'
  AND (SELECT value::JSONB #>> '{data,approvals_required,0,amount}' FROM _sp_values WHERE key = 'r_below_fifo') = '7000');

INSERT INTO _sp_values (key, value)
SELECT 'r_below_ref', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p7'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '10', false, 20000)),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(19, 'Stok kurang: pembanding reference_cost (net 80000 < ref 90000) below true + STK02',
  'below=true; issues memuat STK02',
  (SELECT value FROM _sp_values WHERE key = 'r_below_ref'),
  (SELECT value::JSONB #>> '{data,lines,0,below_cost}' FROM _sp_values WHERE key = 'r_below_ref') = 'true'
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB #> '{data,lines,0,issues}' FROM _sp_values WHERE key = 'r_below_ref')) iss
    WHERE iss ->> 'code' = 'STK02'));

-- ---------------------------------------------------------------------------
-- Stok Toko saja per baris (Gudang 100 diabaikan), bukan galat total.
-- ---------------------------------------------------------------------------
INSERT INTO _sp_values (key, value)
SELECT 'r_stock', public.sale_preview(
  jsonb_build_array(
    pg_temp.sp_line((SELECT value::UUID FROM _sp_values WHERE key = 'p3'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '10'),
    pg_temp.sp_line((SELECT value::UUID FROM _sp_values WHERE key = 'p2'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'), '1')),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(20, 'Stok Toko saja: STK02 per baris, baris lain tetap terhitung, Gudang diabaikan',
  'ok=true; P3 issue STK02 avail=5; P2 tanpa issue; can=false',
  (SELECT value FROM _sp_values WHERE key = 'r_stock'),
  (SELECT value::JSONB ->> 'ok' FROM _sp_values WHERE key = 'r_stock') = 'true'
  AND (SELECT value::JSONB #>> '{data,lines,0,issues,0,code}' FROM _sp_values WHERE key = 'r_stock') = 'STK02'
  AND (SELECT value::JSONB #>> '{data,lines,0,store_available_base_quantity}' FROM _sp_values WHERE key = 'r_stock')::NUMERIC = 5
  AND jsonb_array_length((SELECT value::JSONB #> '{data,lines,1,issues}' FROM _sp_values WHERE key = 'r_stock')) = 0
  AND (SELECT value::JSONB #>> '{data,can_checkout}' FROM _sp_values WHERE key = 'r_stock') = 'false');

-- ---------------------------------------------------------------------------
-- Galat seluruh panggilan: ganda, tak ada, nonaktif, >100, desimal, konversi.
-- ---------------------------------------------------------------------------
INSERT INTO _sp_values (key, value)
SELECT 'r_dup', public.sale_preview(
  jsonb_build_array(
    pg_temp.sp_line((SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1'),
    pg_temp.sp_line((SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '2')),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(21, 'Produk ganda dua baris -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sp_values WHERE key = 'r_dup'), 'MD02');

INSERT INTO _sp_values (key, value)
SELECT 'r_missing_product', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(gen_random_uuid(),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(22, 'Produk tidak ada -> MD03',
  '{ok:false, MD03}', (SELECT value::JSONB FROM _sp_values WHERE key = 'r_missing_product'), 'MD03');

INSERT INTO _sp_values (key, value)
SELECT 'r_inactive_product', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p_inactive'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(23, 'Produk nonaktif -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sp_values WHERE key = 'r_inactive_product'), 'MD02');

INSERT INTO _sp_values (key, value)
SELECT 'r_many', public.sale_preview(
  (SELECT jsonb_agg(pg_temp.sp_line(
      (SELECT value::UUID FROM _sp_values WHERE key = 'p2'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'), '1'))
    FROM generate_series(1, 101)),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(24, 'Lebih dari 100 baris -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sp_values WHERE key = 'r_many'), 'MD02');

INSERT INTO _sp_values (key, value)
SELECT 'r_qty_dec', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1.2345')),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(25, 'Kuantitas lebih dari 3 desimal -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sp_values WHERE key = 'r_qty_dec'), 'MD02');

INSERT INTO _sp_values (key, value)
SELECT 'r_qty01', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p6'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_dus'), '0.001')),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(26, 'Base quantity >3 desimal -> masalah baris QTY01 (bukan galat total)',
  'ok=true issue=QTY01 can=false',
  (SELECT value FROM _sp_values WHERE key = 'r_qty01'),
  (SELECT value::JSONB ->> 'ok' FROM _sp_values WHERE key = 'r_qty01') = 'true'
  AND (SELECT value::JSONB #>> '{data,lines,0,issues,0,code}' FROM _sp_values WHERE key = 'r_qty01') = 'QTY01'
  AND (SELECT value::JSONB #>> '{data,can_checkout}' FROM _sp_values WHERE key = 'r_qty01') = 'false');

INSERT INTO _sp_values (key, value)
SELECT 'r_no_conversion', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_dus'), '1')),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(27, 'Satuan tanpa konversi untuk produk -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sp_values WHERE key = 'r_no_conversion'), 'MD02');

INSERT INTO _sp_values (key, value)
SELECT 'r_qty_number', public.sale_preview(
  jsonb_build_array(jsonb_build_object(
    'product_id', (SELECT value::UUID FROM _sp_values WHERE key = 'p2'),
    'unit_id', (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'),
    'quantity', 2)),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(28, 'Quantity sebagai angka JSON diterima',
  'subtotal=6000',
  (SELECT value FROM _sp_values WHERE key = 'r_qty_number'),
  (SELECT value::JSONB #>> '{data,lines,0,line_subtotal}' FROM _sp_values WHERE key = 'r_qty_number') = '6000');

-- Pembayaran: total_exact 12300 dari P1 qty2 diskon 7700 pada panggilan berikut.
INSERT INTO _sp_values (key, value)
SELECT 'r_pay_nocash', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '2', false, 7700)),
  NULL, '{"qris":12300}'::JSONB,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(29, 'QRIS penuh tanpa tunai: tidak dibulatkan',
  'total_final=12300 rounding=0 cash_due=0 valid',
  (SELECT value FROM _sp_values WHERE key = 'r_pay_nocash'),
  (SELECT value::JSONB #>> '{data,payment,total_final}' FROM _sp_values WHERE key = 'r_pay_nocash') = '12300'
  AND (SELECT value::JSONB #>> '{data,payment,rounding}' FROM _sp_values WHERE key = 'r_pay_nocash') = '0'
  AND (SELECT value::JSONB #>> '{data,payment,cash_due}' FROM _sp_values WHERE key = 'r_pay_nocash') = '0'
  AND (SELECT value::JSONB #>> '{data,payment,payment_valid}' FROM _sp_values WHERE key = 'r_pay_nocash') = 'true');

INSERT INTO _sp_values (key, value)
SELECT 'r_pay_mix', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '2', false, 7700)),
  NULL, '{"qris":5000,"cash_received":10000}'::JSONB,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(30, 'Contoh campuran wajib: 12300 + QRIS 5000 + tunai 10000',
  'final=12500 due=7500 change=2500 rounding=200 valid',
  (SELECT value FROM _sp_values WHERE key = 'r_pay_mix'),
  (SELECT value::JSONB #>> '{data,payment,total_final}' FROM _sp_values WHERE key = 'r_pay_mix') = '12500'
  AND (SELECT value::JSONB #>> '{data,payment,cash_due}' FROM _sp_values WHERE key = 'r_pay_mix') = '7500'
  AND (SELECT value::JSONB #>> '{data,payment,change}' FROM _sp_values WHERE key = 'r_pay_mix') = '2500'
  AND (SELECT value::JSONB #>> '{data,payment,rounding}' FROM _sp_values WHERE key = 'r_pay_mix') = '200'
  AND (SELECT value::JSONB #>> '{data,payment,payment_valid}' FROM _sp_values WHERE key = 'r_pay_mix') = 'true'
  AND (SELECT value::JSONB #>> '{data,can_checkout}' FROM _sp_values WHERE key = 'r_pay_mix') = 'true');

INSERT INTO _sp_values (key, value)
SELECT 'r_pay_cash_only', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '2', false, 7700)),
  NULL, '{"cash_received":20000}'::JSONB,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(31, 'Tunai saja dibulatkan ke atas 500: 12300 -> 12500, kembalian 7500',
  'final=12500 change=7500',
  (SELECT value FROM _sp_values WHERE key = 'r_pay_cash_only'),
  (SELECT value::JSONB #>> '{data,payment,total_final}' FROM _sp_values WHERE key = 'r_pay_cash_only') = '12500'
  AND (SELECT value::JSONB #>> '{data,payment,change}' FROM _sp_values WHERE key = 'r_pay_cash_only') = '7500');

INSERT INTO _sp_values (key, value)
SELECT 'r_round_12500', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '2', false, 7500)),
  NULL, '{"cash_received":20000}'::JSONB,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(32, 'Batas pembulatan: 12500 tetap 12500',
  'final=12500 rounding=0',
  (SELECT value FROM _sp_values WHERE key = 'r_round_12500'),
  (SELECT value::JSONB #>> '{data,payment,total_final}' FROM _sp_values WHERE key = 'r_round_12500') = '12500'
  AND (SELECT value::JSONB #>> '{data,payment,rounding}' FROM _sp_values WHERE key = 'r_round_12500') = '0');

INSERT INTO _sp_values (key, value)
SELECT 'r_round_12501', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '2', false, 7499)),
  NULL, '{"cash_received":20000}'::JSONB,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(33, 'Batas pembulatan: 12501 -> 13000',
  'final=13000 rounding=499 change=7000',
  (SELECT value FROM _sp_values WHERE key = 'r_round_12501'),
  (SELECT value::JSONB #>> '{data,payment,total_final}' FROM _sp_values WHERE key = 'r_round_12501') = '13000'
  AND (SELECT value::JSONB #>> '{data,payment,rounding}' FROM _sp_values WHERE key = 'r_round_12501') = '499'
  AND (SELECT value::JSONB #>> '{data,payment,change}' FROM _sp_values WHERE key = 'r_round_12501') = '7000');

INSERT INTO _sp_values (key, value)
SELECT 'r_pay01', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '2', false, 7700)),
  NULL, '{"qris":12600}'::JSONB,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(34, 'Non-tunai melebihi total final -> PAY01, payment_valid false',
  'valid=false issue=PAY01 can=false',
  (SELECT value FROM _sp_values WHERE key = 'r_pay01'),
  (SELECT value::JSONB #>> '{data,payment,payment_valid}' FROM _sp_values WHERE key = 'r_pay01') = 'false'
  AND (SELECT value::JSONB #>> '{data,payment,payment_issue,code}' FROM _sp_values WHERE key = 'r_pay01') = 'PAY01'
  AND (SELECT value::JSONB #>> '{data,can_checkout}' FROM _sp_values WHERE key = 'r_pay01') = 'false');

INSERT INTO _sp_values (key, value)
SELECT 'r_pay02', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '2', false, 7700)),
  NULL, '{"cash_received":1000}'::JSONB,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(35, 'Tunai kurang dari cash_due -> PAY02',
  'valid=false issue=PAY02',
  (SELECT value FROM _sp_values WHERE key = 'r_pay02'),
  (SELECT value::JSONB #>> '{data,payment,payment_valid}' FROM _sp_values WHERE key = 'r_pay02') = 'false'
  AND (SELECT value::JSONB #>> '{data,payment,payment_issue,code}' FROM _sp_values WHERE key = 'r_pay02') = 'PAY02');

INSERT INTO _sp_values (key, value)
SELECT 'r_pay_none', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '2', false, 7700)),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(36, 'Tanpa pembayaran: total_if_cash dan rounding_if_cash',
  'total_exact=12300 if_cash=12500 rounding=200 payment=null',
  (SELECT value FROM _sp_values WHERE key = 'r_pay_none'),
  (SELECT value::JSONB #>> '{data,total_exact}' FROM _sp_values WHERE key = 'r_pay_none') = '12300'
  AND (SELECT value::JSONB #>> '{data,total_if_cash}' FROM _sp_values WHERE key = 'r_pay_none') = '12500'
  AND (SELECT value::JSONB #>> '{data,rounding_if_cash}' FROM _sp_values WHERE key = 'r_pay_none') = '200'
  AND jsonb_typeof((SELECT value::JSONB #> '{data,payment}' FROM _sp_values WHERE key = 'r_pay_none')) = 'null');

-- ---------------------------------------------------------------------------
-- Peek sama dengan fn_stock_fifo_plan.
-- ---------------------------------------------------------------------------
INSERT INTO _sp_values (key, value)
SELECT 'peek_p1_150', pg_temp.sp_peek(
  (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'loc_store'), 150)::TEXT;
INSERT INTO _sp_values (key, value)
SELECT 'plan_p1_150', pg_temp.sp_fifo_plan(
  (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'loc_store'), 150)::TEXT;
SELECT pg_temp.catat(37, 'fn_sale_fifo_peek memilih batch sama dengan fn_stock_fifo_plan',
  'items sama; fifo_cost=1200000 (100x9000+50x6000)',
  (SELECT value FROM _sp_values WHERE key = 'peek_p1_150'),
  (SELECT value::JSONB #> '{data,items}' FROM _sp_values WHERE key = 'peek_p1_150')
      = (SELECT value::JSONB #> '{data,items}' FROM _sp_values WHERE key = 'plan_p1_150')
  AND (SELECT value::JSONB #>> '{data,fifo_cost}' FROM _sp_values WHERE key = 'peek_p1_150') = '1200000'
  AND (SELECT value::JSONB #>> '{data,available}' FROM _sp_values WHERE key = 'peek_p1_150')::NUMERIC = 200);

-- approvals_required lengkap + hash stabil dua panggilan.
INSERT INTO _sp_values (key, value)
SELECT 'r_appr_a', public.sale_preview(
  jsonb_build_array(
    pg_temp.sp_line((SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1', false, 1500),
    pg_temp.sp_line((SELECT value::UUID FROM _sp_values WHERE key = 'p2'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'), '2', false, 500)),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sp_values (key, value)
SELECT 'r_appr_b', public.sale_preview(
  jsonb_build_array(
    pg_temp.sp_line((SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1', false, 1500),
    pg_temp.sp_line((SELECT value::UUID FROM _sp_values WHERE key = 'p2'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'), '2', false, 500)),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(38, 'approvals_required lengkap (DISCOUNT+BELOW_COST) dan hash subjek stabil',
  'DISCOUNT amt=2000; BELOW amt=8500; dua panggilan identik',
  (SELECT value FROM _sp_values WHERE key = 'r_appr_a'),
  (SELECT value::JSONB #> '{data,approvals_required}' FROM _sp_values WHERE key = 'r_appr_a')
      = (SELECT value::JSONB #> '{data,approvals_required}' FROM _sp_values WHERE key = 'r_appr_b')
  AND array_length(ARRAY[1], 1) = 1
  AND (SELECT count(*) FROM jsonb_array_elements(
        (SELECT value::JSONB #> '{data,approvals_required}' FROM _sp_values WHERE key = 'r_appr_a'))) = 2
  AND (SELECT value::JSONB #>> '{data,approvals_required,0,amount}' FROM _sp_values WHERE key = 'r_appr_a') = '2000'
  AND (SELECT value::JSONB #>> '{data,approvals_required,1,action}' FROM _sp_values WHERE key = 'r_appr_a') = 'BELOW_COST_SALE'
  AND (SELECT value::JSONB #>> '{data,approvals_required,1,amount}' FROM _sp_values WHERE key = 'r_appr_a') = '8500');

-- Tidak ada kunci biaya/batch/HPP untuk kasir, admin, owner.
SELECT pg_temp.set_claims((SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'));
INSERT INTO _sp_values (key, value)
SELECT 'r_leak_admin', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
  NULL, NULL, NULL, NULL)::TEXT;
SELECT pg_temp.set_claims((SELECT user_id FROM _sp_fixture WHERE label = 'OWNER'));
INSERT INTO _sp_values (key, value)
SELECT 'r_leak_owner', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
  NULL, NULL, NULL, NULL)::TEXT;
SELECT pg_temp.set_claims((SELECT user_id FROM _sp_fixture WHERE label = 'CASHIER'));
INSERT INTO _sp_values (key, value)
SELECT 'r_leak_cashier', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(39, 'Tidak ada unit_cost/reference_cost/hpp/batch di JSON (kasir, admin, owner)',
  'ketiga hasil bersih dari kata terlarang',
  format('kasir=%s admin=%s owner=%s',
    position('unit_cost' IN (SELECT value FROM _sp_values WHERE key = 'r_leak_cashier')),
    position('unit_cost' IN (SELECT value FROM _sp_values WHERE key = 'r_leak_admin')),
    position('unit_cost' IN (SELECT value FROM _sp_values WHERE key = 'r_leak_owner'))),
  NOT ((SELECT value FROM _sp_values WHERE key = 'r_leak_cashier')
        ~ '(unit_cost|reference_cost|batch|hpp)')
  AND NOT ((SELECT value FROM _sp_values WHERE key = 'r_leak_admin')
        ~ '(unit_cost|reference_cost|batch|hpp)')
  AND NOT ((SELECT value FROM _sp_values WHERE key = 'r_leak_owner')
        ~ '(unit_cost|reference_cost|batch|hpp)'));

-- cash_session_open boolean sesuai keadaan (tanpa saldo).
SELECT pg_temp.catat(40, 'cash_session_open/needs_cash_session sesuai sesi kas terbuka',
  'boolean cocok hitungan sesi OPEN',
  (SELECT value::JSONB #>> '{data,cash_session_open}' FROM _sp_values WHERE key = 'r_leak_cashier'),
  ((SELECT value::JSONB #>> '{data,cash_session_open}' FROM _sp_values WHERE key = 'r_leak_cashier') = 'true')
      = (pg_temp.sp_cash_open_count() > 0)
  AND ((SELECT value::JSONB #>> '{data,needs_cash_session}' FROM _sp_values WHERE key = 'r_leak_cashier') = 'true')
      = (pg_temp.sp_cash_open_count() = 0));

-- ---------------------------------------------------------------------------
-- Preview tidak mengubah apa pun: snapshot sebelum/sesudah panggilan sah.
-- ---------------------------------------------------------------------------
RESET ROLE;
INSERT INTO _sp_values (key, value) VALUES
  ('snap_movements_before', (SELECT count(*)::TEXT FROM public.stock_movements)),
  ('snap_balance_before', (SELECT COALESCE(SUM(quantity), 0)::TEXT FROM public.inventory_batch_balances)),
  ('snap_audit_before', (SELECT count(*)::TEXT FROM public.audit_logs)),
  ('snap_consumed_before', (SELECT count(*)::TEXT FROM public.approval_grants WHERE consumed_at IS NOT NULL));
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _sp_fixture WHERE label = 'CASHIER'));
INSERT INTO _sp_values (key, value)
SELECT 'r_snapshot_preview', public.sale_preview(
  jsonb_build_array(
    pg_temp.sp_line((SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1', false, 1500),
    pg_temp.sp_line((SELECT value::UUID FROM _sp_values WHERE key = 'p2'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'), '2')),
  NULL, '{"cash_received":20000}'::JSONB,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
RESET ROLE;
INSERT INTO _sp_values (key, value) VALUES
  ('snap_movements_after', (SELECT count(*)::TEXT FROM public.stock_movements)),
  ('snap_balance_after', (SELECT COALESCE(SUM(quantity), 0)::TEXT FROM public.inventory_batch_balances)),
  ('snap_audit_after', (SELECT count(*)::TEXT FROM public.audit_logs)),
  ('snap_consumed_after', (SELECT count(*)::TEXT FROM public.approval_grants WHERE consumed_at IS NOT NULL));
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _sp_fixture WHERE label = 'CASHIER'));
SELECT pg_temp.catat(41, 'Preview tidak mengubah stok, audit, atau konsumsi approval',
  'movements/balance/audit/consumed sama sebelum-sesudah',
  format('mov %s->%s bal %s->%s audit %s->%s consumed %s->%s',
    (SELECT value FROM _sp_values WHERE key = 'snap_movements_before'),
    (SELECT value FROM _sp_values WHERE key = 'snap_movements_after'),
    (SELECT value FROM _sp_values WHERE key = 'snap_balance_before'),
    (SELECT value FROM _sp_values WHERE key = 'snap_balance_after'),
    (SELECT value FROM _sp_values WHERE key = 'snap_audit_before'),
    (SELECT value FROM _sp_values WHERE key = 'snap_audit_after'),
    (SELECT value FROM _sp_values WHERE key = 'snap_consumed_before'),
    (SELECT value FROM _sp_values WHERE key = 'snap_consumed_after')),
  (SELECT value FROM _sp_values WHERE key = 'snap_movements_before')
      = (SELECT value FROM _sp_values WHERE key = 'snap_movements_after')
  AND (SELECT value FROM _sp_values WHERE key = 'snap_balance_before')
      = (SELECT value FROM _sp_values WHERE key = 'snap_balance_after')
  AND (SELECT value FROM _sp_values WHERE key = 'snap_audit_before')
      = (SELECT value FROM _sp_values WHERE key = 'snap_audit_after')
  AND (SELECT value FROM _sp_values WHERE key = 'snap_consumed_before')
      = (SELECT value FROM _sp_values WHERE key = 'snap_consumed_after'));

-- ---------------------------------------------------------------------------
-- Otorisasi sesi kasir, pelanggan, AUTH1, profil nonaktif.
-- ---------------------------------------------------------------------------
INSERT INTO _sp_values (key, value)
SELECT 'r_no_cashier_session', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
  NULL, NULL, NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(42, 'Kasir tanpa p_cashier_session_id -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sp_values WHERE key = 'r_no_cashier_session'), 'MD02');

INSERT INTO _sp_values (key, value)
SELECT 'r_stale_epoch', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
  NULL, NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch') + 999)::TEXT;
SELECT pg_temp.catat_rpc(43, 'Kasir epoch usang -> SES02',
  '{ok:false, SES02}', (SELECT value::JSONB FROM _sp_values WHERE key = 'r_stale_epoch'), 'SES02');

SELECT pg_temp.set_claims((SELECT user_id FROM _sp_fixture WHERE label = 'OWNER'));
INSERT INTO _sp_values (key, value)
SELECT 'r_owner_no_session', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
  NULL, NULL, NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(44, 'OWNER tanpa sesi kasir -> ok',
  '{ok:true}', (SELECT value::JSONB FROM _sp_values WHERE key = 'r_owner_no_session'));

SELECT pg_temp.set_claims((SELECT user_id FROM _sp_fixture WHERE label = 'ADMIN'));
INSERT INTO _sp_values (key, value)
SELECT 'r_admin_no_session', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
  NULL, NULL, NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(45, 'ADMIN tanpa sesi kasir -> ok',
  '{ok:true}', (SELECT value::JSONB FROM _sp_values WHERE key = 'r_admin_no_session'));

SELECT pg_temp.set_claims((SELECT user_id FROM _sp_fixture WHERE label = 'CASHIER'));
INSERT INTO _sp_values (key, value)
SELECT 'r_bad_customer', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
  gen_random_uuid(), NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(46, 'Pelanggan tidak ada -> MD03',
  '{ok:false, MD03}', (SELECT value::JSONB FROM _sp_values WHERE key = 'r_bad_customer'), 'MD03');

INSERT INTO _sp_values (key, value)
SELECT 'r_inactive_customer', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
  (SELECT value::UUID FROM _sp_values WHERE key = 'cust_c'), NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sp_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(47, 'Pelanggan nonaktif -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sp_values WHERE key = 'r_inactive_customer'), 'MD02');

SELECT pg_temp.set_claims(NULL);
SELECT set_config('request.jwt.claims', '', true);
SELECT pg_temp.catat_rpc(48, 'Tanpa login sale_preview -> AUTH1', '{ok:false, AUTH1}',
  public.sale_preview(
    jsonb_build_array(pg_temp.sp_line(
      (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
    NULL, NULL, NULL, NULL), 'AUTH1');

SELECT pg_temp.set_claims((SELECT user_id FROM _sp_fixture WHERE label = 'CASHIER_BAD'));
INSERT INTO _sp_values (key, value)
SELECT 'r_inactive_profile', public.sale_preview(
  jsonb_build_array(pg_temp.sp_line(
    (SELECT value::UUID FROM _sp_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1')),
  NULL, NULL, NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(49, 'Profil nonaktif sale_preview -> AUTH1',
  '{ok:false, AUTH1}', (SELECT value::JSONB FROM _sp_values WHERE key = 'r_inactive_profile'), 'AUTH1');

RESET ROLE;

INSERT INTO _verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT 199, 'RINGKASAN', '0 gagal',
  format('%s lulus, %s gagal, %s total',
    count(*) FILTER (WHERE lulus),
    count(*) FILTER (WHERE lulus IS DISTINCT FROM TRUE),
    count(*)),
  count(*) FILTER (WHERE lulus IS DISTINCT FROM TRUE) = 0 AND count(*) > 0
FROM _verifikasi
WHERE urut < 199;

SELECT pemeriksaan, hasil_diharapkan, hasil_aktual, lulus
FROM _verifikasi ORDER BY urut;

ROLLBACK;
