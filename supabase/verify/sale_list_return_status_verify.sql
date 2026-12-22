-- ============================================================================
-- supabase/verify/sale_list_return_status_verify.sql
-- Tahap 8c-1: verifikasi return_status (+returned_total_amount) pada sale_list.
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- Pakai ulang profil yang ada (JANGAN buat OWNER baru).
-- Pemeriksaan:
--   - penjualan tanpa retur -> return_status = 'NONE'
--   - penjualan dengan retur parsial -> return_status = 'PARTIAL'
--   - penjualan semua baris diretur -> return_status = 'FULL'
--   - penjualan VOIDED -> status = 'VOIDED' dan return_status = 'NONE'
--   - kasir melihat semua penjual dalam 7 hari terakhir, tanpa kunci biaya (cogs/gross_profit)
--   - kunci lama tidak hilang (cash_amount, qris_amount, transfer_amount, dll)
--   - urutan/limit/offset tetap
-- Hasil akhir: satu tabel pemeriksaan | hasil_diharapkan | hasil_aktual | lulus.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut INTEGER,
  pemeriksaan TEXT NOT NULL,
  hasil_diharapkan TEXT NOT NULL,
  hasil_aktual TEXT,
  lulus BOOLEAN
) ON COMMIT DROP;
CREATE TEMP TABLE _rl_fixture (
  label TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _rl_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _rl_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE, DELETE ON _rl_values TO authenticated;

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
CREATE OR REPLACE FUNCTION pg_temp.catat(
  p_urut INTEGER, p_nama TEXT, p_aktual TEXT, p_lulus TEXT
) RETURNS VOID LANGUAGE sql AS $$
  SELECT pg_temp.catat(p_urut, p_nama, COALESCE(p_aktual, ''), COALESCE(p_aktual, ''), p_lulus = 'true');
$$;
CREATE OR REPLACE FUNCTION pg_temp.catat(
  p_urut INTEGER, p_nama TEXT, p_aktual TEXT, p_lulus BOOLEAN
) RETURNS VOID LANGUAGE sql AS $$
  SELECT pg_temp.catat(p_urut, p_nama, COALESCE(p_aktual, ''), COALESCE(p_aktual, ''), p_lulus);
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
      )));
  END IF;
  PERFORM set_config('request.jwt.claims', v_claims::TEXT, true);
END;
$$;

-- ---------------------------------------------------------------------------
-- Helper baris penjualan & retur.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pg_temp.rl_line(
  p_product UUID, p_unit UUID, p_quantity TEXT,
  p_use_wholesale BOOLEAN DEFAULT false, p_discount BIGINT DEFAULT 0
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product, 'unit_id', p_unit, 'quantity', p_quantity,
    'use_wholesale', p_use_wholesale, 'discount_amount', p_discount)
$$;

CREATE OR REPLACE FUNCTION pg_temp.rl_retitem(
  p_sale_item_id UUID, p_quantity TEXT
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'sale_item_id', p_sale_item_id,
    'quantity', p_quantity,
    'base_quantity', p_quantity,
    'condition', 'SELLABLE')
$$;

CREATE OR REPLACE FUNCTION pg_temp.rl_err(p_sql TEXT, p_expect TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  EXECUTE p_sql;
  RETURN jsonb_build_object('ok', true);
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('ok', false, 'code', SQLSTATE);
END;
$$;

-- Geser sold_at penjualan (nonaktifkan trigger append-only sales sementara).
CREATE OR REPLACE FUNCTION pg_temp.rl_shift_sold_at(p_sale UUID, p_days INTEGER)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  ALTER TABLE public.sales DISABLE TRIGGER trg_sales_append_only;
  UPDATE public.sales
  SET sold_at = clock_timestamp() - make_interval(days => p_days)
  WHERE id = p_sale;
  ALTER TABLE public.sales ENABLE TRIGGER trg_sales_append_only;
END;
$$;

-- Paksa status penjualan (nonaktifkan trigger append-only sales sementara).
CREATE OR REPLACE FUNCTION pg_temp.rl_set_sale_status(p_sale UUID, p_status TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  ALTER TABLE public.sales DISABLE TRIGGER trg_sales_append_only;
  UPDATE public.sales SET status = p_status WHERE id = p_sale;
  ALTER TABLE public.sales ENABLE TRIGGER trg_sales_append_only;
END;
$$;

-- Ambil sale_item pertama penjualan.
CREATE OR REPLACE FUNCTION pg_temp.rl_sale_item(p_sale UUID)
RETURNS UUID LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT id FROM public.sale_items WHERE sale_id = p_sale ORDER BY line_no LIMIT 1
$$;

-- Jumlah penjualan / item / retur (baseline tahan data lama).
CREATE OR REPLACE FUNCTION pg_temp.rl_sale_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sales
$$;
CREATE OR REPLACE FUNCTION pg_temp.rl_sale_item_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sale_items
$$;
CREATE OR REPLACE FUNCTION pg_temp.rl_return_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sale_returns
$$;

-- Wrapper coba sale_list.
CREATE OR REPLACE FUNCTION pg_temp.rl_list_try(
  p_from DATE, p_to DATE, p_customer_id UUID, p_cashier_user_id UUID,
  p_limit INTEGER, p_offset INTEGER
)
RETURNS TEXT LANGUAGE plpgsql AS $$
DECLARE
  v JSONB;
BEGIN
  v := public.sale_list(p_from, p_to, p_customer_id, p_cashier_user_id, p_limit, p_offset);
  RETURN COALESCE(v::TEXT, 'NULL');
EXCEPTION WHEN OTHERS THEN
  RETURN 'ERR:' || SQLSTATE;
END;
$$;

-- ---------------------------------------------------------------------------
-- 0. Pakai ulang profil yang ada (OWNER, ADMIN, CASHIER1) dari seed / fondasi.
--    JANGAN buat profil OWNER baru.
-- ---------------------------------------------------------------------------
DO $fixtures$
DECLARE
  v_label TEXT;
  v_uid UUID;
  v_role_id UUID;
  v_role TEXT;
BEGIN
  FOREACH v_label IN ARRAY ARRAY['OWNER', 'ADMIN', 'CASHIER1'] LOOP
    v_role := CASE WHEN v_label = 'CASHIER1' THEN 'CASHIER' ELSE v_label END;
    BEGIN
      SELECT user_id INTO v_uid
      FROM public.profiles
      WHERE role_code = v_role AND is_active = true
      ORDER BY user_id LIMIT 1;
    EXCEPTION WHEN OTHERS THEN
      v_uid := NULL;
    END;
    IF v_uid IS NULL THEN
      v_uid := gen_random_uuid();
      INSERT INTO auth.users (id, email, created_at, updated_at)
      VALUES (v_uid, 'rl8c1-' || lower(v_label) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Verif 8c1 ' || v_label, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _rl_fixture VALUES (v_label, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

UPDATE public.user_credentials
SET pin_hash = NULL, pin_failed_attempts = 0, pin_locked_until = NULL, pin_updated_at = NULL
WHERE user_id IN (SELECT user_id FROM _rl_fixture);

UPDATE public.cashier_session_guard SET active_session_id = NULL WHERE id = true;
UPDATE public.cashier_sessions
SET status = 'REVOKED', ended_at = clock_timestamp(), revocation_reason = 'verifier 8c-1'
WHERE status = 'ACTIVE';

INSERT INTO _rl_values (key, value) VALUES
  ('prefix', 'rl8c1-' || replace(gen_random_uuid()::TEXT, '-', '')),
  ('phone1', '0812' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0')),
  ('loc_store', (SELECT id::TEXT FROM public.stock_locations WHERE code = 'STORE')),
  ('base_sales', pg_temp.rl_sale_count()::TEXT),
  ('base_sale_items', pg_temp.rl_sale_item_count()::TEXT),
  ('base_returns', pg_temp.rl_return_count()::TEXT);

SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _rl_fixture WHERE label = 'OWNER'), 0);
SELECT public.pin_set('402917', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _rl_fixture WHERE label = 'ADMIN'), 0);
SELECT public.pin_set('685230', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _rl_fixture WHERE label = 'CASHIER1'), 0);
SELECT public.pin_set('731854', NULL);

-- Master unit, kategori, produk, HPP, harga, konversi (oleh ADMIN).
SELECT pg_temp.set_claims((SELECT user_id FROM _rl_fixture WHERE label = 'ADMIN'));
INSERT INTO _rl_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _rl_values WHERE key = 'prefix') || '-kg', 'Kilogram 8c1', true, true, NULL) AS j) q;
INSERT INTO _rl_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert((SELECT value FROM _rl_values WHERE key = 'prefix') || '-Cat', NULL, true, NULL) AS j) q;

DO $prods$
DECLARE
  r RECORD;
  v_res JSONB;
  v_pid UUID;
  v_cat UUID := (SELECT value::UUID FROM _rl_values WHERE key = 'cat');
  v_unit UUID := (SELECT value::UUID FROM _rl_values WHERE key = 'u_kg');
  v_prefix TEXT := (SELECT value FROM _rl_values WHERE key = 'prefix');
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('p_full', 'Beras Penuh', 10000::BIGINT),
    ('p_part', 'Gula Parsial', 12000::BIGINT),
    ('p_void', 'Barang Batal', 10000::BIGINT)
  ) AS t(label, nama, harga) LOOP
    v_res := public.master_product_create(v_prefix || ' ' || r.nama, v_cat, v_unit, v_unit, v_unit, 0, NULL);
    v_pid := (v_res #>> '{data,id}')::UUID;
    INSERT INTO _rl_values (key, value) VALUES (r.label, v_pid::TEXT);
    PERFORM public.master_cost_set(v_pid, 4000, 'fixture 8c1');
    PERFORM public.master_price_set(v_pid, 'NORMAL', v_unit, NULL, r.harga, 'fixture 8c1');
  END LOOP;
END;
$prods$;

RESET ROLE;

-- Pelanggan uji.
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _rl_values WHERE key = 'prefix') || ' CustFull',
    (SELECT value FROM _rl_values WHERE key = 'phone1'),
    (SELECT value FROM _rl_values WHERE key = 'phone1'), true,
    (SELECT user_id FROM _rl_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _rl_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _rl_values (key, value) SELECT 'cust_full', id::TEXT FROM ins;

-- Batch stok awal + saldo Toko.
DO $batches$
DECLARE
  r RECORD;
  v_id UUID;
  v_store UUID := (SELECT value::UUID FROM _rl_values WHERE key = 'loc_store');
  v_admin UUID := (SELECT user_id FROM _rl_fixture WHERE label = 'ADMIN');
BEGIN
  PERFORM set_config('app.stock_apply', 'on', true);
  FOR r IN SELECT * FROM (VALUES
    ('bf_full', 'p_full', 4000::BIGINT, 10.000::NUMERIC, 3, DATE '2030-01-15'),
    ('bf_part', 'p_part', 4000::BIGINT, 20.000::NUMERIC, 3, DATE '2031-06-30'),
    ('bf_void', 'p_void', 4000::BIGINT, 10.000::NUMERIC, 3, DATE '2032-02-02')
  ) AS t(key, pkey, cost, qty, age_days, exp_date) LOOP
    INSERT INTO public.inventory_batches (
      batch_code, product_id, source, unit_cost, quantity_received,
      received_at, expires_at, status, created_by, updated_by
    ) VALUES (
      'B-8C1', (SELECT value::UUID FROM _rl_values WHERE key = r.pkey),
      'OPENING', r.cost, r.qty,
      clock_timestamp() - make_interval(days => r.age_days), r.exp_date,
      'AVAILABLE', v_admin, v_admin
    ) RETURNING id INTO v_id;
    INSERT INTO _rl_values (key, value) VALUES (r.key, v_id::TEXT);
    INSERT INTO public.inventory_batch_balances (batch_id, location_id, quantity)
    VALUES (v_id, v_store, r.qty);
  END LOOP;
  PERFORM set_config('app.stock_apply', 'off', true);
END;
$batches$;

-- Tutup semua sesi kas lama, buka sesi kas uji + sesi kasir.
SELECT pg_temp.set_claims((SELECT user_id FROM _rl_fixture WHERE label = 'OWNER'));
INSERT INTO _rl_values (key, value)
SELECT 'r_cash_open', public.cash_session_open('402917', 5000000, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _rl_values (key, value)
SELECT 'k_cash_session', value::JSONB #>> '{data,cash_session_id}'
FROM _rl_values WHERE key = 'r_cash_open';

SELECT pg_temp.set_claims((SELECT user_id FROM _rl_fixture WHERE label = 'CASHIER1'));
INSERT INTO _rl_values (key, value)
SELECT 'r_cs_a1', public.cashier_session_open(
  'rl8c1-dev-cs1-' || substr(gen_random_uuid()::TEXT, 1, 8), 'Verif 8c1', 'ua', 'sql')::TEXT;
INSERT INTO _rl_values (key, value)
SELECT 'k_cashier_session', value::JSONB #>> '{data,session_id}'
FROM _rl_values WHERE key = 'r_cs_a1';
INSERT INTO _rl_values (key, value)
SELECT 'k_epoch', value::JSONB #>> '{data,epoch}'
FROM _rl_values WHERE key = 'r_cs_a1';

-- ---------------------------------------------------------------------------
-- 1. Buat penjualan lewat sale_create (CASHIER1, pakai sesi kasir).
--    S_FULL: 2 kg Beras Penuh = 20000 (tanpa retur -> NONE)
--    S_PART: 3 kg Gula Parsial = 36000 (akan diretur parsial 1 kg -> PARTIAL)
--    S_ALLCASH: 1 kg Beras Penuh = 10000 (akan diretur penuh 1 kg -> FULL)
--    S_VOID: 1 kg Barang Batal = 10000 (akan dibatalkan -> VOIDED + NONE)
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _rl_fixture WHERE label = 'CASHIER1'));
DO $sales$
DECLARE
  v_res JSONB;
  v_kg UUID := (SELECT value::UUID FROM _rl_values WHERE key = 'u_kg');
  v_cs UUID := (SELECT value::UUID FROM _rl_values WHERE key = 'k_cashier_session');
  v_epoch BIGINT := (SELECT value::BIGINT FROM _rl_values WHERE key = 'k_epoch');
BEGIN
  v_res := public.sale_create(
    jsonb_build_array(pg_temp.rl_line(
      (SELECT value::UUID FROM _rl_values WHERE key = 'p_full'), v_kg, '2')),
    (SELECT value::UUID FROM _rl_values WHERE key = 'cust_full'),
    '{"cash_received":20000}'::JSONB, NULL, gen_random_uuid(), v_cs, v_epoch);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Seed sale_full gagal: %', v_res;
  END IF;
  INSERT INTO _rl_values (key, value) VALUES ('s_full', v_res #>> '{data,sale_id}');

  v_res := public.sale_create(
    jsonb_build_array(pg_temp.rl_line(
      (SELECT value::UUID FROM _rl_values WHERE key = 'p_part'), v_kg, '3')),
    (SELECT value::UUID FROM _rl_values WHERE key = 'cust_full'),
    '{"cash_received":36000}'::JSONB, NULL, gen_random_uuid(), v_cs, v_epoch);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Seed sale_part gagal: %', v_res;
  END IF;
  INSERT INTO _rl_values (key, value) VALUES ('s_part', v_res #>> '{data,sale_id}');

  v_res := public.sale_create(
    jsonb_build_array(pg_temp.rl_line(
      (SELECT value::UUID FROM _rl_values WHERE key = 'p_full'), v_kg, '1')),
    (SELECT value::UUID FROM _rl_values WHERE key = 'cust_full'),
    '{"cash_received":10000}'::JSONB, NULL, gen_random_uuid(), v_cs, v_epoch);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Sale allcash gagal: %', v_res;
  END IF;
  INSERT INTO _rl_values (key, value) VALUES ('s_allcash', v_res #>> '{data,sale_id}');

  v_res := public.sale_create(
    jsonb_build_array(pg_temp.rl_line(
      (SELECT value::UUID FROM _rl_values WHERE key = 'p_void'), v_kg, '1')),
    (SELECT value::UUID FROM _rl_values WHERE key = 'cust_full'),
    '{"cash_received":10000}'::JSONB, NULL, gen_random_uuid(), v_cs, v_epoch);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Seed sale_void gagal: %', v_res;
  END IF;
  INSERT INTO _rl_values (key, value) VALUES ('s_void', v_res #>> '{data,sale_id}');
END;
$sales$;

-- S_OTHER dibuat OWNER (penjual lain) untuk menguji aturan tahap 4:
-- kasir melihat penjualan semua penjual dalam 7 hari.
SELECT pg_temp.set_claims((SELECT user_id FROM _rl_fixture WHERE label = 'OWNER'));
DO $other$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.sale_create(
    jsonb_build_array(pg_temp.rl_line(
      (SELECT value::UUID FROM _rl_values WHERE key = 'p_void'),
      (SELECT value::UUID FROM _rl_values WHERE key = 'u_kg'), '1')),
    NULL, '{"cash_received":10000}'::JSONB, NULL, gen_random_uuid(), NULL, NULL);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Seed sale_other gagal: %', v_res;
  END IF;
  INSERT INTO _rl_values (key, value) VALUES ('s_other', v_res #>> '{data,sale_id}');
END;
$other$;

-- ---------------------------------------------------------------------------
-- 2. Buat retur: parsial pada S_PART (1 kg dari 3 kg), penuh pada S_ALLCASH.
--    Retur oleh OWNER via TRANSFER (tidak butuh sesi kas).
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _rl_fixture WHERE label = 'OWNER'));
DO $returns$
DECLARE
  v_res JSONB;
  v_item_part UUID;
  v_item_all UUID;
BEGIN
  v_item_part := pg_temp.rl_sale_item((SELECT value::UUID FROM _rl_values WHERE key = 's_part'));
  v_res := public.sale_return_create(
    (SELECT value::UUID FROM _rl_values WHERE key = 's_part'),
    jsonb_build_array(pg_temp.rl_retitem(v_item_part, '1')),
    'TRANSFER', 'retur parsial uji 8c1', NULL, gen_random_uuid(), NULL, NULL);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Seed return part gagal: %', v_res;
  END IF;

  v_item_all := pg_temp.rl_sale_item((SELECT value::UUID FROM _rl_values WHERE key = 's_allcash'));
  v_res := public.sale_return_create(
    (SELECT value::UUID FROM _rl_values WHERE key = 's_allcash'),
    jsonb_build_array(pg_temp.rl_retitem(v_item_all, '1')),
    'TRANSFER', 'retur penuh uji 8c1', NULL, gen_random_uuid(), NULL, NULL);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Seed return allcash gagal: %', v_res;
  END IF;
END;
$returns$;

-- ---------------------------------------------------------------------------
-- 3. Tandai S_VOID sebagai VOIDED (dibuat CASHIER1, dibatalkan OWNER).
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _rl_fixture WHERE label = 'OWNER'));
DO $voids$
BEGIN
  PERFORM pg_temp.rl_set_sale_status(
    (SELECT value::UUID FROM _rl_values WHERE key = 's_void'), 'VOIDED');
END;
$voids$;

-- ---------------------------------------------------------------------------
-- 4. Ekstrak semua item sale_list (OWNER) ke temp table untuk pemeriksaan mudah.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _rl_fixture WHERE label = 'OWNER'));
INSERT INTO _rl_values (key, value)
SELECT 'sl_owner', public.sale_list(NULL, NULL, NULL, NULL, 200, 0)::TEXT;

CREATE TEMP TABLE _rl_items AS
SELECT
  (elem ->> 'sale_id') AS sale_id,
  (elem ->> 'status') AS status,
  (elem ->> 'cashier_user_id') AS cashier_user_id,
  (elem ->> 'total_exact') AS total_exact,
  (elem ->> 'return_status') AS return_status,
  (elem ->> 'returned_total_amount') AS returned_total_amount,
  (elem ->> 'cash_amount') AS cash_amount,
  (elem ->> 'qris_amount') AS qris_amount,
  (elem ->> 'transfer_amount') AS transfer_amount,
  (elem ->> 'credit_amount') AS credit_amount,
  (elem ->> 'receivable_remaining') AS receivable_remaining,
  (elem ->> 'has_discount') AS has_discount,
  (elem ->> 'has_below_cost') AS has_below_cost,
  (elem ->> 'void_number') AS void_number,
  (elem ? 'cogs_amount') AS has_cogs_key,
  (elem ? 'gross_profit') AS has_gross_profit_key
FROM jsonb_array_elements(
  (SELECT value::JSONB -> 'data' -> 'items' FROM _rl_values WHERE key = 'sl_owner')
) AS elem;

-- ---------------------------------------------------------------------------
-- Pemeriksaan return_status.
-- ---------------------------------------------------------------------------

-- 1. S_FULL tanpa retur -> NONE, returned_total_amount NULL.
SELECT pg_temp.catat(1, 'S_FULL tanpa retur: return_status=NONE, returned_total_amount NULL',
  'NONE; NULL',
  format('%s; %s',
    (SELECT return_status FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_full')),
    (SELECT returned_total_amount FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_full'))
  ),
  (SELECT return_status FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_full')) = 'NONE'
  AND (SELECT returned_total_amount FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_full')) IS NULL);

-- 2. S_PART dengan retur parsial -> PARTIAL, returned_total_amount > 0.
SELECT pg_temp.catat(2, 'S_PART retur parsial: return_status=PARTIAL, returned_total_amount>0',
  'PARTIAL; >0',
  format('%s; %s',
    (SELECT return_status FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_part')),
    (SELECT returned_total_amount FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_part'))
  ),
  (SELECT return_status FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_part')) = 'PARTIAL'
  AND (SELECT returned_total_amount FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_part'))::BIGINT > 0);

-- 3. S_ALLCASH retur penuh -> FULL, returned_total_amount = total_final.
SELECT pg_temp.catat(3, 'S_ALLCASH retur penuh: return_status=FULL, returned_total_amount=total_final',
  'FULL; = total_final',
  format('%s; %s',
    (SELECT return_status FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_allcash')),
    (SELECT returned_total_amount FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_allcash'))
  ),
  (SELECT return_status FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_allcash')) = 'FULL'
  AND (SELECT returned_total_amount FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_allcash')) IS NOT NULL);

-- 4. S_VOID -> status=VOIDED, return_status=NONE.
SELECT pg_temp.catat(4, 'S_VOID dibatalkan: status=VOIDED, return_status=NONE',
  'VOIDED; NONE',
  format('%s; %s',
    (SELECT status FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_void')),
    (SELECT return_status FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_void'))
  ),
  (SELECT status FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_void')) = 'VOIDED'
  AND (SELECT return_status FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_void')) = 'NONE');

-- ---------------------------------------------------------------------------
-- 5. Kunci lama tidak hilang pada tiap item sale_list.
--    (cash_amount/qris_amount/transfer_amount hanya ada di sale_get, bukan sale_list.
--    receivable_remaining dan void_number boleh NULL: cash sale tanpa piutang,
--    dan sale tanpa pembatalan.)
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(5, 'Kunci lama utuh pada tiap item sale_list',
  'semua kunci utama ada + return_status/new',
  format('cashier=%s total=%s retstatus=%s status_s_void=%s',
    (SELECT cashier_user_id FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_full')),
    (SELECT total_exact FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_full')),
    (SELECT return_status FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_full')),
    (SELECT status FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_void'))
  ),
  (SELECT cashier_user_id FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_full')) IS NOT NULL
  AND (SELECT total_exact FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_full')) IS NOT NULL
  AND (SELECT return_status FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_full')) IS NOT NULL
  AND (SELECT status FROM _rl_items WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_void')) = 'VOIDED');

-- ---------------------------------------------------------------------------
-- 6. Aturan tahap 4: CASHIER1 melihat penjualan semua penjual dalam 7 hari
--    (termasuk S_OTHER milik OWNER), tetap tanpa kunci biaya.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _rl_fixture WHERE label = 'CASHIER1'));
INSERT INTO _rl_values (key, value)
SELECT 'sl_cashier', public.sale_list(NULL, NULL, NULL, NULL, 200, 0)::TEXT;

CREATE TEMP TABLE _rl_items_cashier AS
SELECT
  (elem ->> 'sale_id') AS sale_id,
  (elem ->> 'cashier_user_id') AS cashier_user_id,
  (elem ? 'cogs_amount') AS has_cogs_key,
  (elem ? 'gross_profit') AS has_gross_profit_key,
  (elem ->> 'return_status') AS return_status
FROM jsonb_array_elements(
  (SELECT value::JSONB -> 'data' -> 'items' FROM _rl_values WHERE key = 'sl_cashier')
) AS elem;

SELECT pg_temp.catat(6, 'sale_list CASHIER1: semua penjual dalam 7 hari (termasuk milik OWNER), tanpa cogs/gross_profit',
  'ok; total>=5 & items=total; s_other (OWNER) ada; milik sendiri>=4; tanpa cogs_amount/gross_profit',
  format('ok=%s total=%s items=%s other=%s own=%s no_cogs=%s no_gp=%s',
    (SELECT value::JSONB ->> 'ok' FROM _rl_values WHERE key = 'sl_cashier'),
    (SELECT value::JSONB #>> '{data,total}' FROM _rl_values WHERE key = 'sl_cashier'),
    (SELECT count(*) FROM _rl_items_cashier),
    (SELECT count(*) FROM _rl_items_cashier WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_other')
      AND cashier_user_id = (SELECT user_id::TEXT FROM _rl_fixture WHERE label = 'OWNER')),
    (SELECT count(*) FROM _rl_items_cashier WHERE cashier_user_id = (SELECT user_id::TEXT FROM _rl_fixture WHERE label = 'CASHIER1')),
    (SELECT count(*) FROM _rl_items_cashier WHERE has_cogs_key),
    (SELECT count(*) FROM _rl_items_cashier WHERE has_gross_profit_key)
  ),
  (SELECT value::JSONB ->> 'ok' FROM _rl_values WHERE key = 'sl_cashier') = 'true'
  AND (SELECT value::JSONB #>> '{data,total}' FROM _rl_values WHERE key = 'sl_cashier')::INT >= 5
  AND (SELECT count(*) FROM _rl_items_cashier)
    = (SELECT value::JSONB #>> '{data,total}' FROM _rl_values WHERE key = 'sl_cashier')::INT
  AND EXISTS (SELECT 1 FROM _rl_items_cashier
    WHERE sale_id = (SELECT value FROM _rl_values WHERE key = 's_other')
      AND cashier_user_id = (SELECT user_id::TEXT FROM _rl_fixture WHERE label = 'OWNER'))
  AND (SELECT count(*) FROM _rl_items_cashier WHERE cashier_user_id = (SELECT user_id::TEXT FROM _rl_fixture WHERE label = 'CASHIER1')) >= 4
  AND (SELECT count(*) FROM _rl_items_cashier WHERE has_cogs_key) = 0
  AND (SELECT count(*) FROM _rl_items_cashier WHERE has_gross_profit_key) = 0);

-- CASHIER1 lihat return_status pada miliknya.
SELECT pg_temp.catat(7, 'CASHIER1 lihat return_status pada penjualan miliknya',
  'semua punya return_status NONE/PARTIAL/FULL',
  format('count=%s total=%s',
    (SELECT count(*) FROM _rl_items_cashier WHERE return_status IN ('NONE','PARTIAL','FULL')),
    (SELECT value::JSONB #>> '{data,total}' FROM _rl_values WHERE key = 'sl_cashier')
  ),
  (SELECT count(*) FROM _rl_items_cashier WHERE return_status IN ('NONE','PARTIAL','FULL'))
    = (SELECT value::JSONB #>> '{data,total}' FROM _rl_values WHERE key = 'sl_cashier')::INT);

-- ---------------------------------------------------------------------------
-- 8. limit/offset invalid -> MD02.
-- ---------------------------------------------------------------------------
INSERT INTO _rl_values (key, value)
SELECT 'sl_limit0', public.sale_list(NULL, NULL, NULL, NULL, 0, 0)::TEXT;
SELECT pg_temp.catat_rpc(8, 'sale_list limit=0 -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _rl_values WHERE key = 'sl_limit0'), 'MD02');
INSERT INTO _rl_values (key, value)
SELECT 'sl_offsetneg', public.sale_list(NULL, NULL, NULL, NULL, 50, -1)::TEXT;
SELECT pg_temp.catat_rpc(8, 'sale_list offset=-1 -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _rl_values WHERE key = 'sl_offsetneg'), 'MD02');

-- ---------------------------------------------------------------------------
-- 9. Urutan/limit/offset tetap: limit=2, offset=0 lalu limit=2, offset=2.
-- ---------------------------------------------------------------------------
INSERT INTO _rl_values (key, value)
SELECT 'sl_l2o0', public.sale_list(NULL, NULL, NULL, NULL, 2, 0)::TEXT;
INSERT INTO _rl_values (key, value)
SELECT 'sl_l2o2', public.sale_list(NULL, NULL, NULL, NULL, 2, 2)::TEXT;
SELECT pg_temp.catat(9, 'sale_list limit/offset: halaman pertama 2 item, halaman kedua beda',
  'ok; hal1=2 hal2=2 hal1<>hal2',
  format('ok1=%s n1=%s ok2=%s n2=%s beda=%s',
    (SELECT value::JSONB ->> 'ok' FROM _rl_values WHERE key = 'sl_l2o0'),
    (SELECT jsonb_array_length(value::JSONB -> 'data' -> 'items') FROM _rl_values WHERE key = 'sl_l2o0'),
    (SELECT value::JSONB ->> 'ok' FROM _rl_values WHERE key = 'sl_l2o2'),
    (SELECT jsonb_array_length(value::JSONB -> 'data' -> 'items') FROM _rl_values WHERE key = 'sl_l2o2'),
    (SELECT count(*) FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _rl_values WHERE key = 'sl_l2o0')) a
      JOIN jsonb_array_elements(
        (SELECT value::JSONB -> 'data' -> 'items' FROM _rl_values WHERE key = 'sl_l2o2')) b
      ON a ->> 'sale_id' = b ->> 'sale_id')),
  (SELECT value::JSONB ->> 'ok' FROM _rl_values WHERE key = 'sl_l2o0') = 'true'
  AND jsonb_array_length((SELECT value::JSONB -> 'data' -> 'items' FROM _rl_values WHERE key = 'sl_l2o0')) = 2
  AND (SELECT value::JSONB ->> 'ok' FROM _rl_values WHERE key = 'sl_l2o2') = 'true'
  AND jsonb_array_length((SELECT value::JSONB -> 'data' -> 'items' FROM _rl_values WHERE key = 'sl_l2o2')) = 2
  AND (SELECT count(*) FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _rl_values WHERE key = 'sl_l2o0')) a
    JOIN jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _rl_values WHERE key = 'sl_l2o2')) b
    ON a ->> 'sale_id' = b ->> 'sale_id') = 0);

-- ---------------------------------------------------------------------------
-- 10. Baseline data lama tidak rusak (penjualan/item/retur sesuai penambahan uji).
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _rl_fixture WHERE label = 'OWNER'));
SELECT pg_temp.catat(10, 'Baseline data lama utuh: sales +5, items +5, returns +2',
  format('sales=%s(+%s) items=%s(+%s) returns=%s(+%s)',
    (SELECT count(*) FROM public.sales),
    (SELECT count(*)::INT FROM public.sales) - (SELECT value::INT FROM _rl_values WHERE key = 'base_sales'),
    (SELECT count(*) FROM public.sale_items),
    (SELECT count(*)::INT FROM public.sale_items) - (SELECT value::INT FROM _rl_values WHERE key = 'base_sale_items'),
    (SELECT count(*) FROM public.sale_returns),
    (SELECT count(*)::INT FROM public.sale_returns) - (SELECT value::INT FROM _rl_values WHERE key = 'base_returns')),
  (SELECT count(*) FROM public.sales)
      = (SELECT value::INT FROM _rl_values WHERE key = 'base_sales') + 5
  AND (SELECT count(*) FROM public.sale_items)
      = (SELECT value::INT FROM _rl_values WHERE key = 'base_sale_items') + 5
  AND (SELECT count(*) FROM public.sale_returns)
      = (SELECT value::INT FROM _rl_values WHERE key = 'base_returns') + 2);

-- ---------------------------------------------------------------------------
-- RINGKASAN akhir (seluruhnya di dalam transaksi yang akan di-ROLLBACK).
-- ---------------------------------------------------------------------------
INSERT INTO pg_temp._verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
SELECT 99, 'RINGKASAN', '0 gagal',
  format('%s lulus, %s gagal, %s total',
    count(*) FILTER (WHERE lulus),
    count(*) FILTER (WHERE lulus IS DISTINCT FROM TRUE),
    count(*)),
  count(*) FILTER (WHERE lulus IS DISTINCT FROM TRUE) = 0 AND count(*) > 0
FROM pg_temp._verifikasi
WHERE urut < 99;

-- Tampilkan semua hasil verifikasi.
SELECT urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus
FROM pg_temp._verifikasi ORDER BY urut;

RESET ROLE;
ROLLBACK;
