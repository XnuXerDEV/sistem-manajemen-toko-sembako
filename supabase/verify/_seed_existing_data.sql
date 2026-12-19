-- ============================================================================
-- supabase/verify/_seed_existing_data.sql
-- BUKAN migration. Skrip bantu uji lokal "database berisi" untuk verifier 8a.
--
-- Jalankan SEKALI sebagai postgres pada database lokal baru setelah semua
-- migration diterapkan. Skrip ini COMMIT data permanen (pengguna + PIN uji,
-- master, batch Toko, pelanggan, sesi kas OPEN OWNER, sesi kasir ACTIVE,
-- penjualan tunai/kredit, dan satu retur) untuk meniru database Supabase yang
-- sudah berisi data pengguna asli sebelum verifier dijalankan.
--
-- Jangan dijalankan ke database produksi/remote. PIN di sini hanya PIN uji
-- lokal untuk fixture (dipasang lewat pin_set).
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _sd_fixture (
  label TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _sd_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

GRANT SELECT ON _sd_fixture TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON _sd_values TO authenticated;

CREATE OR REPLACE FUNCTION pg_temp.sd_claims(p_user UUID, p_amr_age_seconds INTEGER DEFAULT NULL)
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
CREATE OR REPLACE FUNCTION pg_temp.sd_line(
  p_product UUID, p_unit UUID, p_quantity TEXT,
  p_use_wholesale BOOLEAN DEFAULT false, p_discount BIGINT DEFAULT 0
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product, 'unit_id', p_unit, 'quantity', p_quantity,
    'use_wholesale', p_use_wholesale, 'discount_amount', p_discount)
$$;
CREATE OR REPLACE FUNCTION pg_temp.sd_item(
  p_item UUID, p_qty TEXT, p_cond TEXT DEFAULT 'SELLABLE', p_base TEXT DEFAULT NULL
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'sale_item_id', p_item,
    'quantity', p_qty,
    'base_quantity', COALESCE(p_base, p_qty),
    'condition', p_cond)
$$;
CREATE OR REPLACE FUNCTION pg_temp.sd_sale_item(p_sale UUID)
RETURNS UUID LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT id FROM public.sale_items WHERE sale_id = p_sale ORDER BY line_no LIMIT 1
$$;

GRANT EXECUTE ON FUNCTION pg_temp.sd_claims(UUID, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sd_line(UUID, UUID, TEXT, BOOLEAN, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sd_item(UUID, TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sd_sale_item(UUID) TO authenticated;

-- ---------------------------------------------------------------------------
-- Profil: OWNER/ADMIN/CASHIER1 pakai yang sudah ada bila ada, CASHIER2 baru.
-- Database lokal baru akan membuat keempatnya baru.
-- ---------------------------------------------------------------------------
DO $fixtures$
DECLARE
  v_label TEXT;
  v_uid UUID;
  v_role_id UUID;
  v_role TEXT;
BEGIN
  FOREACH v_label IN ARRAY ARRAY['OWNER', 'ADMIN', 'CASHIER1', 'CASHIER2'] LOOP
    v_role := CASE WHEN v_label IN ('CASHIER1', 'CASHIER2') THEN 'CASHIER' ELSE v_label END;
    IF v_label IN ('OWNER', 'ADMIN', 'CASHIER1') THEN
      SELECT user_id INTO v_uid FROM public.profiles
      WHERE role_code = v_role ORDER BY user_id LIMIT 1;
    ELSE
      v_uid := NULL;
    END IF;
    IF v_uid IS NULL THEN
      v_uid := gen_random_uuid();
      INSERT INTO auth.users (id, email, created_at, updated_at)
      VALUES (v_uid, 'seed8a-' || lower(v_label) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Seed 8a ' || v_label, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _sd_fixture VALUES (v_label, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

UPDATE public.user_credentials
SET pin_hash = NULL, pin_failed_attempts = 0, pin_locked_until = NULL, pin_updated_at = NULL
WHERE user_id IN (SELECT user_id FROM _sd_fixture);

INSERT INTO _sd_values (key, value) VALUES
  ('prefix', 'sd8a-' || replace(gen_random_uuid()::TEXT, '-', '')),
  ('phone1', '0812' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('phone2', '0812' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0'));

SET LOCAL ROLE authenticated;
SELECT pg_temp.sd_claims((SELECT user_id FROM _sd_fixture WHERE label = 'OWNER'), 0);
SELECT public.pin_set('402917', NULL);
SELECT pg_temp.sd_claims((SELECT user_id FROM _sd_fixture WHERE label = 'ADMIN'), 0);
SELECT public.pin_set('685230', NULL);
SELECT pg_temp.sd_claims((SELECT user_id FROM _sd_fixture WHERE label = 'CASHIER1'), 0);
SELECT public.pin_set('731854', NULL);
SELECT pg_temp.sd_claims((SELECT user_id FROM _sd_fixture WHERE label = 'CASHIER2'), 0);
SELECT public.pin_set('592468', NULL);

-- ---------------------------------------------------------------------------
-- Master satuan, kategori, produk, HPP, harga, konversi (oleh ADMIN).
-- ---------------------------------------------------------------------------
SELECT pg_temp.sd_claims((SELECT user_id FROM _sd_fixture WHERE label = 'ADMIN'));
INSERT INTO _sd_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sd_values WHERE key = 'prefix') || '-kg', 'Kilogram Seed', true, true, NULL) AS j) q;
INSERT INTO _sd_values (key, value)
SELECT 'u_pack', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sd_values WHERE key = 'prefix') || '-pack', 'Pak Seed', true, true, NULL) AS j) q;
INSERT INTO _sd_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert((SELECT value FROM _sd_values WHERE key = 'prefix') || '-Cat', NULL, true, NULL) AS j) q;

DO $prods$
DECLARE
  r RECORD;
  v_res JSONB;
  v_pid UUID;
  v_cat UUID := (SELECT value::UUID FROM _sd_values WHERE key = 'cat');
  v_unit UUID := (SELECT value::UUID FROM _sd_values WHERE key = 'u_kg');
  v_prefix TEXT := (SELECT value FROM _sd_values WHERE key = 'prefix');
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('p_a', 'Beras Seed', 6000::BIGINT, 10000::BIGINT),
    ('p_b', 'Gula Seed', 3000::BIGINT, 5000::BIGINT),
    ('p_c', 'Minyak Seed', 8000::BIGINT, 12000::BIGINT)
  ) AS t(key, nama, hpp, harga) LOOP
    v_res := public.master_product_create(v_prefix || ' ' || r.nama, v_cat, v_unit, v_unit, v_unit, 0, NULL);
    IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'Seed master_product_create gagal: %', v_res;
    END IF;
    v_pid := (v_res #>> '{data,id}')::UUID;
    INSERT INTO _sd_values (key, value) VALUES (r.key, v_pid::TEXT);
    PERFORM public.master_cost_set(v_pid, r.hpp, 'seed 8a');
    PERFORM public.master_price_set(v_pid, 'NORMAL', v_unit, NULL, r.harga, 'seed 8a');
  END LOOP;
  PERFORM public.master_conversion_set(
    (SELECT value::UUID FROM _sd_values WHERE key = 'p_a'),
    (SELECT value::UUID FROM _sd_values WHERE key = 'u_pack'), 2, 'seed 8a');
  PERFORM public.master_price_set(
    (SELECT value::UUID FROM _sd_values WHERE key = 'p_a'),
    'NORMAL', (SELECT value::UUID FROM _sd_values WHERE key = 'u_pack'), NULL, 22000, 'seed 8a');
END;
$prods$;

RESET ROLE;

INSERT INTO _sd_values (key, value)
VALUES ('loc_store', (SELECT id::TEXT FROM public.stock_locations WHERE code = 'STORE'));

-- Pelanggan.
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sd_values WHERE key = 'prefix') || ' CustCash',
    (SELECT value FROM _sd_values WHERE key = 'phone1'),
    (SELECT value FROM _sd_values WHERE key = 'phone1'), true,
    (SELECT user_id FROM _sd_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sd_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sd_values (key, value) SELECT 'cust_cash', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sd_values WHERE key = 'prefix') || ' CustCredit',
    (SELECT value FROM _sd_values WHERE key = 'phone2'),
    (SELECT value FROM _sd_values WHERE key = 'phone2'), true,
    (SELECT user_id FROM _sd_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sd_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sd_values (key, value) SELECT 'cust_credit', id::TEXT FROM ins;

-- Batch stok Toko.
DO $batches$
DECLARE
  r RECORD;
  v_id UUID;
  v_store UUID := (SELECT value::UUID FROM _sd_values WHERE key = 'loc_store');
  v_admin UUID := (SELECT user_id FROM _sd_fixture WHERE label = 'ADMIN');
BEGIN
  PERFORM set_config('app.stock_apply', 'on', true);
  FOR r IN SELECT * FROM (VALUES
    ('b_a', 'p_a'::TEXT, 6000::BIGINT, 20.000::NUMERIC, 3, DATE '2031-01-15'),
    ('b_b', 'p_b'::TEXT, 3000::BIGINT, 15.000::NUMERIC, 2, DATE '2031-06-30'),
    ('b_c', 'p_c'::TEXT, 8000::BIGINT, 10.000::NUMERIC, 1, DATE '2032-02-02')
  ) AS t(key, pkey, hpp, qty, age_days, exp_date) LOOP
    INSERT INTO public.inventory_batches (
      batch_code, product_id, source, unit_cost, quantity_received,
      received_at, expires_at, status, created_by, updated_by
    ) VALUES (
      'B-0000', (SELECT value::UUID FROM _sd_values WHERE key = r.pkey),
      'OPENING', r.hpp, r.qty,
      clock_timestamp() - make_interval(days => r.age_days), r.exp_date,
      'AVAILABLE', v_admin, v_admin
    ) RETURNING id INTO v_id;
    INSERT INTO _sd_values (key, value) VALUES (r.key, v_id::TEXT);
    INSERT INTO public.inventory_batch_balances (batch_id, location_id, quantity)
    VALUES (v_id, v_store, r.qty);
  END LOOP;
  PERFORM set_config('app.stock_apply', 'off', true);
END;
$batches$;

-- Kondisi awal sesi: tidak ada sesi kasir aktif / sesi kas OPEN (DB baru).
UPDATE public.cashier_session_guard SET active_session_id = NULL WHERE id = true;
UPDATE public.cashier_sessions
SET status = 'REVOKED', ended_at = clock_timestamp(), revocation_reason = 'seed 8a'
WHERE status = 'ACTIVE';

SET LOCAL ROLE authenticated;

-- Sesi kasir ACTIVE milik CASHIER1.
SELECT pg_temp.sd_claims((SELECT user_id FROM _sd_fixture WHERE label = 'CASHIER1'));
DO $cashier_session$
DECLARE
  v_open JSONB;
BEGIN
  v_open := public.cashier_session_open(
    'seed8a-dev-' || substr(gen_random_uuid()::TEXT, 1, 8), 'Seed 8a', 'ua', 'sql');
  IF v_open->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Seed cashier_session_open gagal: %', v_open;
  END IF;
  INSERT INTO _sd_values (key, value) VALUES
    ('cashier_session', v_open #>> '{data,session_id}'),
    ('cashier_epoch', v_open #>> '{data,epoch}');
END;
$cashier_session$;

-- Sesi kas OPEN milik OWNER dengan saldo (float 5.000.000, lalu bertambah dari
-- penjualan tunai dan berkurang oleh refund retur).
SELECT pg_temp.sd_claims((SELECT user_id FROM _sd_fixture WHERE label = 'OWNER'));
DO $cash_session$
DECLARE
  v_open JSONB;
BEGIN
  v_open := public.cash_session_open('402917', 5000000, gen_random_uuid(), NULL, NULL);
  IF v_open->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Seed cash_session_open gagal: %', v_open;
  END IF;
  INSERT INTO _sd_values (key, value) VALUES
    ('cash_session', v_open #>> '{data,cash_session_id}');
END;
$cash_session$;

-- Penjualan tunai (3) dan kredit (1) lewat RPC sale_create oleh CASHIER1.
SELECT pg_temp.sd_claims((SELECT user_id FROM _sd_fixture WHERE label = 'CASHIER1'));
DO $sales$
DECLARE
  v_res JSONB;
  v_pa UUID := (SELECT value::UUID FROM _sd_values WHERE key = 'p_a');
  v_pb UUID := (SELECT value::UUID FROM _sd_values WHERE key = 'p_b');
  v_pc UUID := (SELECT value::UUID FROM _sd_values WHERE key = 'p_c');
  v_kg UUID := (SELECT value::UUID FROM _sd_values WHERE key = 'u_kg');
  v_cs UUID := (SELECT value::UUID FROM _sd_values WHERE key = 'cashier_session');
  v_epoch BIGINT := (SELECT value::BIGINT FROM _sd_values WHERE key = 'cashier_epoch');
BEGIN
  v_res := public.sale_create(
    jsonb_build_array(pg_temp.sd_line(v_pa, v_kg, '2')),
    (SELECT value::UUID FROM _sd_values WHERE key = 'cust_cash'),
    '{"cash_received":50000}'::JSONB, NULL, gen_random_uuid(), v_cs, v_epoch);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Seed sale_cash1 gagal: %', v_res;
  END IF;
  INSERT INTO _sd_values (key, value) VALUES ('sale_cash1', v_res #>> '{data,sale_id}');

  v_res := public.sale_create(
    jsonb_build_array(pg_temp.sd_line(v_pb, v_kg, '3')),
    (SELECT value::UUID FROM _sd_values WHERE key = 'cust_cash'),
    '{"cash_received":20000}'::JSONB, NULL, gen_random_uuid(), v_cs, v_epoch);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Seed sale_cash2 gagal: %', v_res;
  END IF;
  INSERT INTO _sd_values (key, value) VALUES ('sale_cash2', v_res #>> '{data,sale_id}');

  v_res := public.sale_create(
    jsonb_build_array(
      pg_temp.sd_line(v_pa, v_kg, '1'),
      pg_temp.sd_line(v_pb, v_kg, '2')),
    (SELECT value::UUID FROM _sd_values WHERE key = 'cust_cash'),
    '{"cash_received":25000}'::JSONB, NULL, gen_random_uuid(), v_cs, v_epoch);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Seed sale_cash3 gagal: %', v_res;
  END IF;
  INSERT INTO _sd_values (key, value) VALUES ('sale_cash3', v_res #>> '{data,sale_id}');

  v_res := public.sale_create(
    jsonb_build_array(pg_temp.sd_line(v_pc, v_kg, '2')),
    (SELECT value::UUID FROM _sd_values WHERE key = 'cust_credit'),
    '{"credit":24000}'::JSONB, NULL, gen_random_uuid(), v_cs, v_epoch);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Seed sale_credit gagal: %', v_res;
  END IF;
  INSERT INTO _sd_values (key, value) VALUES ('sale_credit', v_res #>> '{data,sale_id}');
END;
$sales$;

-- Satu retur tunai parsial oleh OWNER atas sale_cash1 (1 kg), menambah nomor RET.
SELECT pg_temp.sd_claims((SELECT user_id FROM _sd_fixture WHERE label = 'OWNER'));
DO $retur$
DECLARE
  v_res JSONB;
  v_sale UUID := (SELECT value::UUID FROM _sd_values WHERE key = 'sale_cash1');
  v_item UUID;
BEGIN
  v_item := pg_temp.sd_sale_item(v_sale);
  v_res := public.sale_return_create(
    v_sale, jsonb_build_array(pg_temp.sd_item(v_item, '1')),
    'CASH', 'seed retur awal', NULL, gen_random_uuid(), NULL, NULL);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Seed sale_return_create gagal: %', v_res;
  END IF;
  INSERT INTO _sd_values (key, value) VALUES ('sale_return1', v_res #>> '{data,return_id}');
END;
$retur$;

RESET ROLE;
COMMIT;

-- Ringkasan data permanen hasil seed (tanpa PIN).
SELECT 'seed_existing_data' AS status,
  (SELECT count(*) FROM public.profiles WHERE is_active) AS profiles_active,
  (SELECT count(*) FROM public.profiles WHERE role_code = 'OWNER') AS owner_rows,
  (SELECT count(*) FROM public.profiles WHERE role_code = 'ADMIN') AS admin_rows,
  (SELECT count(*) FROM public.profiles WHERE role_code = 'CASHIER') AS cashier_rows,
  (SELECT count(*) FROM public.sales) AS sales_rows,
  (SELECT count(*) FROM public.receivables) AS receivable_rows,
  (SELECT count(*) FROM public.sale_returns) AS return_rows,
  (SELECT count(*) FROM public.cash_sessions WHERE status = 'OPEN') AS cash_open_rows,
  (SELECT count(*) FROM public.cashier_sessions WHERE status = 'ACTIVE') AS cashier_active_rows;
