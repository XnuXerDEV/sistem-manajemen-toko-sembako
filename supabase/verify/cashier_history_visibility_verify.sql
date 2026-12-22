-- ============================================================================
-- supabase/verify/cashier_history_visibility_verify.sql
-- Tahap 8c-1 tahap 4: KASIR melihat penjualan/retur/pembatalan SEMUA penjual
-- dalam 7 hari terakhir (sold_at >= hari ini - 6, kalender WIB), tanpa data
-- biaya/HPP/laba; hak aksi retur/void tetap milik sendiri.
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- Pakai ulang profil yang ada (JANGAN membuat OWNER baru bila sudah ada).
-- Cakupan:
--   (a) kasir A melihat penjualan kasir B, OWNER, dan ADMIN pada sale_list/get
--   (b) penjualan >7 hari tidak terlihat kasir (list/get), tetap terlihat
--       OWNER/ADMIN
--   (c) kasir tidak menerima kunci biaya di 6 RPC baca (list/get penjualan,
--       retur, pembatalan); detektor diuji juga pada respons manajer
--   (d) p_from sebelum batas di-clamp ke hari ini-6; p_to tidak melewati hari
--       ini; filter p_cashier_user_id/p_customer_id bekerja untuk kasir
--   (e) kasir tetap ditolak retur/void penjualan orang lain (RET03/AUTH2) dan
--       tetap bisa retur/void miliknya (dengan approval)
--   (f) kunci lama sale_list/sale_get + return_status/returned_total_amount utuh
--   (g) retur & pembatalan list/get terlihat semua penjual dalam 7 hari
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
CREATE TEMP TABLE _chv_fixture (
  label TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _chv_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _chv_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE, DELETE ON _chv_values TO authenticated;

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
CREATE OR REPLACE FUNCTION pg_temp.chv_line(
  p_product UUID, p_unit UUID, p_quantity TEXT,
  p_use_wholesale BOOLEAN DEFAULT false, p_discount BIGINT DEFAULT 0
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product, 'unit_id', p_unit, 'quantity', p_quantity,
    'use_wholesale', p_use_wholesale, 'discount_amount', p_discount)
$$;

CREATE OR REPLACE FUNCTION pg_temp.chv_retitem(
  p_sale_item_id UUID, p_quantity TEXT
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'sale_item_id', p_sale_item_id,
    'quantity', p_quantity,
    'base_quantity', p_quantity,
    'condition', 'SELLABLE')
$$;

CREATE OR REPLACE FUNCTION pg_temp.chv_grant(
  p_requester UUID, p_approver UUID, p_approver_pin TEXT,
  p_action TEXT, p_subject JSONB, p_amount BIGINT
)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_res JSONB;
BEGIN
  IF p_subject IS NULL THEN
    RAISE EXCEPTION 'Fixture approval: subject NULL';
  END IF;
  PERFORM pg_temp.set_claims(p_requester);
  v_res := public.approval_grant(p_approver, p_approver_pin, p_action, p_subject, p_amount, NULL);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture approval_grant gagal: %', v_res;
  END IF;
  RETURN v_res #>> '{data,approval_id}';
END;
$$;

-- Geser sold_at penjualan (nonaktifkan trigger append-only sales sementara).
CREATE OR REPLACE FUNCTION pg_temp.chv_shift_sold_at(p_sale UUID, p_days INTEGER)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  ALTER TABLE public.sales DISABLE TRIGGER trg_sales_append_only;
  UPDATE public.sales
  SET sold_at = clock_timestamp() - make_interval(days => p_days)
  WHERE id = p_sale;
  ALTER TABLE public.sales ENABLE TRIGGER trg_sales_append_only;
END;
$$;

-- Ambil sale_item pertama penjualan.
CREATE OR REPLACE FUNCTION pg_temp.chv_sale_item(p_sale UUID)
RETURNS UUID LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT id FROM public.sale_items WHERE sale_id = p_sale ORDER BY line_no LIMIT 1
$$;

-- Ambil void_id berdasarkan sale_id.
CREATE OR REPLACE FUNCTION pg_temp.chv_void_of_sale(p_sale UUID)
RETURNS UUID LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT id FROM public.sale_voids WHERE sale_id = p_sale LIMIT 1
$$;

-- Jumlah baris (baseline tahan data lama; SECURITY DEFINER agar RLS aman).
CREATE OR REPLACE FUNCTION pg_temp.chv_sale_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sales
$$;
CREATE OR REPLACE FUNCTION pg_temp.chv_sale_item_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sale_items
$$;
CREATE OR REPLACE FUNCTION pg_temp.chv_return_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sale_returns
$$;
CREATE OR REPLACE FUNCTION pg_temp.chv_void_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sale_voids
$$;

-- Detektor rekursif kunci biaya: cogs_amount, gross_profit, loss_amount,
-- unit_cost, allocations, below_cost. Menghitung kemunculan kunci di seluruh
-- objek/array JSON (nilai null tetap dihitung karena kunci ada).
CREATE OR REPLACE FUNCTION pg_temp.chv_cost_keys(p_json JSONB)
RETURNS INTEGER LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
  v_count INTEGER := 0;
  v_elem JSONB;
  v_key TEXT;
BEGIN
  IF p_json IS NULL THEN
    RETURN 0;
  END IF;
  IF jsonb_typeof(p_json) = 'object' THEN
    FOR v_key IN SELECT jsonb_object_keys(p_json) LOOP
      IF v_key IN ('cogs_amount', 'gross_profit', 'loss_amount',
                   'unit_cost', 'allocations', 'below_cost') THEN
        v_count := v_count + 1;
      END IF;
      v_count := v_count + pg_temp.chv_cost_keys(p_json -> v_key);
    END LOOP;
  ELSIF jsonb_typeof(p_json) = 'array' THEN
    FOR v_elem IN SELECT jsonb_array_elements(p_json) LOOP
      v_count := v_count + pg_temp.chv_cost_keys(v_elem);
    END LOOP;
  END IF;
  RETURN v_count;
END;
$$;

-- Tutup semua sesi kas lama (DB berisi) agar bisa membuka sesi kas uji.
CREATE OR REPLACE FUNCTION pg_temp.chv_close_cash_all(p_owner UUID)
RETURNS INTEGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_s RECORD;
  v_count INTEGER := 0;
BEGIN
  FOR v_s IN SELECT * FROM public.cash_sessions WHERE status IN ('OPEN', 'COUNTED') LOOP
    IF v_s.status = 'OPEN' THEN
      INSERT INTO public.cash_counts (cash_session_id, counted_amount, expected_amount, difference, counted_by)
      SELECT v_s.id, 0, 0, 0, p_owner
      WHERE NOT EXISTS (SELECT 1 FROM public.cash_counts WHERE cash_session_id = v_s.id);
      PERFORM set_config('app.cash_session_write', 'on', true);
      UPDATE public.cash_sessions
      SET status = 'COUNTED', expected_amount = 0, counted_amount = 0, difference = 0
      WHERE id = v_s.id;
      PERFORM set_config('app.cash_session_write', 'off', true);
    END IF;
    PERFORM set_config('app.cash_session_write', 'on', true);
    UPDATE public.cash_sessions
    SET status = 'CLOSED', closed_at = clock_timestamp(), closed_by = p_owner
    WHERE id = v_s.id;
    PERFORM set_config('app.cash_session_write', 'off', true);
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END;
$$;

-- Cabut semua sesi kasir aktif (guard global hanya izinkan satu sesi aktif).
CREATE OR REPLACE FUNCTION pg_temp.chv_revoke_cashier_sessions()
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  UPDATE public.cashier_session_guard SET active_session_id = NULL WHERE id = true;
  UPDATE public.cashier_sessions
  SET status = 'REVOKED', ended_at = clock_timestamp(),
      revocation_reason = 'verifier 8c1 tahap 4'
  WHERE status = 'ACTIVE';
END;
$$;

GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.set_claims(UUID, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.chv_line(UUID, UUID, TEXT, BOOLEAN, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.chv_retitem(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.chv_grant(UUID, UUID, TEXT, TEXT, JSONB, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.chv_shift_sold_at(UUID, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.chv_sale_item(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.chv_void_of_sale(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.chv_sale_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.chv_sale_item_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.chv_return_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.chv_void_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.chv_cost_keys(JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.chv_close_cash_all(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.chv_revoke_cashier_sessions() TO authenticated;

-- ---------------------------------------------------------------------------
-- 0. Fixture profil (pakai ulang OWNER/ADMIN/CASHIER1/CASHIER2 yang ada;
--    buat hanya bila belum ada; JANGAN membuat OWNER baru bila sudah ada).
-- ---------------------------------------------------------------------------
DO $fixtures$
DECLARE
  v_label TEXT;
  v_role TEXT;
  v_uid UUID;
  v_c1 UUID;
  v_role_id UUID;
BEGIN
  FOREACH v_label IN ARRAY ARRAY['OWNER', 'ADMIN', 'CASHIER1', 'CASHIER2'] LOOP
    v_role := CASE WHEN v_label LIKE 'CASHIER%' THEN 'CASHIER' ELSE v_label END;
    v_uid := NULL;
    IF v_label = 'CASHIER2' THEN
      SELECT user_id INTO v_c1
      FROM public.profiles
      WHERE role_code = 'CASHIER' AND is_active = true
      ORDER BY user_id LIMIT 1;
      SELECT user_id INTO v_uid
      FROM public.profiles
      WHERE role_code = 'CASHIER' AND is_active = true AND user_id <> v_c1
      ORDER BY user_id LIMIT 1;
    ELSE
      SELECT user_id INTO v_uid
      FROM public.profiles
      WHERE role_code = v_role AND is_active = true
      ORDER BY user_id LIMIT 1;
    END IF;
    IF v_uid IS NULL THEN
      v_uid := gen_random_uuid();
      INSERT INTO auth.users (id, email, created_at, updated_at)
      VALUES (v_uid, 'chv8c1-t4-' || lower(v_label) || '-'
        || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Verif 8c1 T4 ' || v_label, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _chv_fixture VALUES (v_label, v_uid);
  END LOOP;
END;
$fixtures$;

UPDATE public.user_credentials
SET pin_hash = NULL, pin_failed_attempts = 0, pin_locked_until = NULL, pin_updated_at = NULL
WHERE user_id IN (SELECT user_id FROM _chv_fixture);

SELECT pg_temp.chv_revoke_cashier_sessions();
SELECT pg_temp.chv_close_cash_all((SELECT user_id FROM _chv_fixture WHERE label = 'OWNER'));

INSERT INTO _chv_values (key, value) VALUES
  ('prefix', 'chv8c1-' || replace(gen_random_uuid()::TEXT, '-', '')),
  ('phone_chv', '0899' || lpad((floor(random()*100000000))::BIGINT::TEXT, 8, '0')),
  ('loc_store', (SELECT id::TEXT FROM public.stock_locations WHERE code = 'STORE')),
  ('today', ((clock_timestamp() AT TIME ZONE 'Asia/Jakarta')::DATE)::TEXT),
  ('base_sales', pg_temp.chv_sale_count()::TEXT),
  ('base_sale_items', pg_temp.chv_sale_item_count()::TEXT),
  ('base_returns', pg_temp.chv_return_count()::TEXT),
  ('base_voids', pg_temp.chv_void_count()::TEXT);

SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _chv_fixture WHERE label = 'OWNER'), 0);
SELECT public.pin_set('402917', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _chv_fixture WHERE label = 'ADMIN'), 0);
SELECT public.pin_set('685230', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _chv_fixture WHERE label = 'CASHIER1'), 0);
SELECT public.pin_set('731854', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _chv_fixture WHERE label = 'CASHIER2'), 0);
SELECT public.pin_set('846213', NULL);

-- Master unit, kategori, produk, HPP 4000, harga 10000 (oleh ADMIN).
SELECT pg_temp.set_claims((SELECT user_id FROM _chv_fixture WHERE label = 'ADMIN'));
INSERT INTO _chv_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _chv_values WHERE key = 'prefix') || '-kg',
  'Kilogram 8c1 T4', true, true, NULL) AS j) q;
INSERT INTO _chv_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _chv_values WHERE key = 'prefix') || '-Cat',
  NULL, true, NULL) AS j) q;
DO $produk$
DECLARE
  v_res JSONB;
  v_pid UUID;
  v_cat UUID := (SELECT value::UUID FROM _chv_values WHERE key = 'cat');
  v_unit UUID := (SELECT value::UUID FROM _chv_values WHERE key = 'u_kg');
  v_prefix TEXT := (SELECT value FROM _chv_values WHERE key = 'prefix');
BEGIN
  v_res := public.master_product_create(
    v_prefix || ' Beras Riwayat', v_cat, v_unit, v_unit, v_unit, 0, NULL);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture master_product_create gagal: %', v_res;
  END IF;
  v_pid := (v_res #>> '{data,id}')::UUID;
  INSERT INTO _chv_values (key, value) VALUES ('p_item', v_pid::TEXT);
  v_res := public.master_cost_set(v_pid, 4000, 'fixture 8c1 tahap 4');
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture master_cost_set gagal: %', v_res;
  END IF;
  v_res := public.master_price_set(v_pid, 'NORMAL', v_unit, NULL, 10000, 'fixture 8c1 tahap 4');
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture master_price_set gagal: %', v_res;
  END IF;
END;
$produk$;

RESET ROLE;

-- Pelanggan uji.
WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _chv_values WHERE key = 'prefix') || ' CustCHV',
    (SELECT value FROM _chv_values WHERE key = 'phone_chv'),
    (SELECT value FROM _chv_values WHERE key = 'phone_chv'), true,
    (SELECT user_id FROM _chv_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _chv_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _chv_values (key, value) SELECT 'cust_chv', id::TEXT FROM ins;

-- Batch stok awal 100 kg di Toko.
DO $batch$
DECLARE
  v_id UUID;
  v_store UUID := (SELECT value::UUID FROM _chv_values WHERE key = 'loc_store');
  v_admin UUID := (SELECT user_id FROM _chv_fixture WHERE label = 'ADMIN');
BEGIN
  PERFORM set_config('app.stock_apply', 'on', true);
  INSERT INTO public.inventory_batches (
    batch_code, product_id, source, unit_cost, quantity_received,
    received_at, expires_at, status, created_by, updated_by
  ) VALUES (
    'B-CHV-' || substr(replace(gen_random_uuid()::TEXT, '-', ''), 1, 8),
    (SELECT value::UUID FROM _chv_values WHERE key = 'p_item'),
    'OPENING', 4000, 100.000,
    clock_timestamp() - interval '3 days', DATE '2032-02-02',
    'AVAILABLE', v_admin, v_admin
  ) RETURNING id INTO v_id;
  INSERT INTO _chv_values (key, value) VALUES ('batch_chv', v_id::TEXT);
  INSERT INTO public.inventory_batch_balances (batch_id, location_id, quantity)
  VALUES (v_id, v_store, 100.000);
  PERFORM set_config('app.stock_apply', 'off', true);
END;
$batch$;

SET LOCAL ROLE authenticated;

-- Buka sesi kas uji (OWNER, float 5.000.000).
SELECT pg_temp.set_claims((SELECT user_id FROM _chv_fixture WHERE label = 'OWNER'));
INSERT INTO _chv_values (key, value)
SELECT 'r_cash_open',
  public.cash_session_open('402917', 5000000, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'k_cash_session', value::JSONB #>> '{data,cash_session_id}'
FROM _chv_values WHERE key = 'r_cash_open';
DO $cek_kas$
BEGIN
  IF (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'r_cash_open') IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture cash_session_open gagal: %',
      (SELECT value FROM _chv_values WHERE key = 'r_cash_open');
  END IF;
END;
$cek_kas$;

-- ---------------------------------------------------------------------------
-- 1. CASHIER2 membuat S_C2 (dengan pelanggan) & S_C2_VOID, lalu retur
--    parsial S_C2 (dengan approval OWNER) = RET_C2.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _chv_fixture WHERE label = 'CASHIER2'));
DO $c2$
DECLARE
  v_open JSONB;
  v_res JSONB;
  v_cs UUID;
  v_epoch BIGINT;
  v_sale UUID;
  v_item UUID;
  v_appr UUID;
  v_uid UUID := (SELECT user_id FROM _chv_fixture WHERE label = 'CASHIER2');
  v_owner UUID := (SELECT user_id FROM _chv_fixture WHERE label = 'OWNER');
  v_kg UUID := (SELECT value::UUID FROM _chv_values WHERE key = 'u_kg');
  v_product UUID := (SELECT value::UUID FROM _chv_values WHERE key = 'p_item');
  v_cust UUID := (SELECT value::UUID FROM _chv_values WHERE key = 'cust_chv');
BEGIN
  v_open := public.cashier_session_open(
    'chv8c1-t4-c2-' || substr(gen_random_uuid()::TEXT, 1, 8),
    'Verif T4 C2', 'ua', 'sql');
  IF v_open->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture cashier_session_open CASHIER2 gagal: %', v_open;
  END IF;
  v_cs := (v_open #>> '{data,session_id}')::UUID;
  v_epoch := (v_open #>> '{data,epoch}')::BIGINT;
  INSERT INTO _chv_values (key, value) VALUES
    ('k_cs_c2', v_cs::TEXT), ('k_epoch_c2', v_epoch::TEXT);

  v_res := public.sale_create(
    jsonb_build_array(pg_temp.chv_line(v_product, v_kg, '2')),
    v_cust, '{"cash_received":20000}'::JSONB, NULL, gen_random_uuid(), v_cs, v_epoch);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture sale_create S_C2 gagal: %', v_res;
  END IF;
  v_sale := (v_res #>> '{data,sale_id}')::UUID;
  INSERT INTO _chv_values (key, value) VALUES ('s_c2', v_sale::TEXT);

  v_res := public.sale_create(
    jsonb_build_array(pg_temp.chv_line(v_product, v_kg, '1')),
    NULL, '{"cash_received":10000}'::JSONB, NULL, gen_random_uuid(), v_cs, v_epoch);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture sale_create S_C2_VOID gagal: %', v_res;
  END IF;
  v_sale := (v_res #>> '{data,sale_id}')::UUID;
  INSERT INTO _chv_values (key, value) VALUES ('s_c2_void', v_sale::TEXT);

  -- Retur parsial 1 kg oleh CASHIER2 (approval RETURN dari OWNER).
  v_item := pg_temp.chv_sale_item((SELECT value::UUID FROM _chv_values WHERE key = 's_c2'));
  INSERT INTO _chv_values (key, value) VALUES ('it_c2', v_item::TEXT);
  v_res := public.sale_return_preview(
    (SELECT value::UUID FROM _chv_values WHERE key = 's_c2'),
    jsonb_build_array(pg_temp.chv_retitem(v_item, '1')),
    'TRANSFER', v_cs, v_epoch);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture preview RET_C2 gagal: %', v_res;
  END IF;
  INSERT INTO _chv_values (key, value) VALUES ('pv_ret_c2', v_res::TEXT);
  v_appr := pg_temp.chv_grant(v_uid, v_owner, '402917', 'RETURN',
    v_res #> '{data,approvals_required,0,subject}',
    (v_res #>> '{data,approvals_required,0,amount}')::BIGINT)::UUID;
  v_res := public.sale_return_create(
    (SELECT value::UUID FROM _chv_values WHERE key = 's_c2'),
    jsonb_build_array(pg_temp.chv_retitem(v_item, '1')),
    'TRANSFER', 'retur kasir dua', v_appr, gen_random_uuid(), v_cs, v_epoch);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture sale_return_create RET_C2 gagal: %', v_res;
  END IF;
  INSERT INTO _chv_values (key, value) VALUES ('ret_c2', v_res #>> '{data,return_id}');
END;
$c2$;

-- ---------------------------------------------------------------------------
-- 2. Ganti sesi kasir ke CASHIER1; buat 6 penjualan CASHIER1 + retur milik
--    sendiri (RET_C1, approval OWNER) + percobaan retur milik CASHIER2.
-- ---------------------------------------------------------------------------
SELECT pg_temp.chv_revoke_cashier_sessions();
SELECT pg_temp.set_claims((SELECT user_id FROM _chv_fixture WHERE label = 'CASHIER1'));
DO $c1$
DECLARE
  v_open JSONB;
  v_res JSONB;
  v_cs UUID;
  v_epoch BIGINT;
  v_sale UUID;
  v_item UUID;
  v_appr UUID;
  v_uid UUID := (SELECT user_id FROM _chv_fixture WHERE label = 'CASHIER1');
  v_owner UUID := (SELECT user_id FROM _chv_fixture WHERE label = 'OWNER');
  v_kg UUID := (SELECT value::UUID FROM _chv_values WHERE key = 'u_kg');
  v_product UUID := (SELECT value::UUID FROM _chv_values WHERE key = 'p_item');
BEGIN
  v_open := public.cashier_session_open(
    'chv8c1-t4-c1-' || substr(gen_random_uuid()::TEXT, 1, 8),
    'Verif T4 C1', 'ua', 'sql');
  IF v_open->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture cashier_session_open CASHIER1 gagal: %', v_open;
  END IF;
  v_cs := (v_open #>> '{data,session_id}')::UUID;
  v_epoch := (v_open #>> '{data,epoch}')::BIGINT;
  INSERT INTO _chv_values (key, value) VALUES
    ('k_cs_c1', v_cs::TEXT), ('k_epoch_c1', v_epoch::TEXT),
    ('uid_c1', v_uid::TEXT), ('uid_c2', (SELECT user_id::TEXT FROM _chv_fixture WHERE label = 'CASHIER2')),
    ('uid_owner', v_owner::TEXT), ('uid_admin', (SELECT user_id::TEXT FROM _chv_fixture WHERE label = 'ADMIN'));

  DECLARE
    r RECORD;
  BEGIN
    FOR r IN SELECT * FROM (VALUES
      ('s_c1', '1'),
      ('s_c1_void', '1'),
      ('s_c1_old', '1'),
      ('s_c1_boundary', '1'),
      ('s_c1_old_ret', '1'),
      ('s_c1_old_void', '1')
    ) AS t(k, qty) LOOP
      v_res := public.sale_create(
        jsonb_build_array(pg_temp.chv_line(v_product, v_kg, r.qty)),
        NULL,
        jsonb_build_object('cash_received', (r.qty::INT * 10000)),
        NULL, gen_random_uuid(), v_cs, v_epoch);
      IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
        RAISE EXCEPTION 'Fixture sale_create % gagal: %', r.k, v_res;
      END IF;
      v_sale := (v_res #>> '{data,sale_id}')::UUID;
      INSERT INTO _chv_values (key, value) VALUES (r.k, v_sale::TEXT);
      INSERT INTO _chv_values (key, value)
      VALUES ('it_' || substr(r.k, 3), pg_temp.chv_sale_item(v_sale)::TEXT);
    END LOOP;
  END;

  -- Retur penuh 1 kg S_C1 oleh CASHIER1 (approval RETURN dari OWNER).
  v_item := (SELECT value::UUID FROM _chv_values WHERE key = 'it_c1');
  v_res := public.sale_return_preview(
    (SELECT value::UUID FROM _chv_values WHERE key = 's_c1'),
    jsonb_build_array(pg_temp.chv_retitem(v_item, '1')),
    'TRANSFER', v_cs, v_epoch);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture preview RET_C1 gagal: %', v_res;
  END IF;
  INSERT INTO _chv_values (key, value) VALUES ('pv_ret_c1', v_res::TEXT);
  v_appr := pg_temp.chv_grant(v_uid, v_owner, '402917', 'RETURN',
    v_res #> '{data,approvals_required,0,subject}',
    (v_res #>> '{data,approvals_required,0,amount}')::BIGINT)::UUID;
  v_res := public.sale_return_create(
    (SELECT value::UUID FROM _chv_values WHERE key = 's_c1'),
    jsonb_build_array(pg_temp.chv_retitem(v_item, '1')),
    'TRANSFER', 'retur kasir satu', v_appr, gen_random_uuid(), v_cs, v_epoch);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture sale_return_create RET_C1 gagal: %', v_res;
  END IF;
  INSERT INTO _chv_values (key, value) VALUES ('ret_c1', v_res #>> '{data,return_id}');

  -- CASHIER1 coba retur S_C2 milik CASHIER2 -> RET03 (sisa 1 kg).
  v_res := public.sale_return_create(
    (SELECT value::UUID FROM _chv_values WHERE key = 's_c2'),
    jsonb_build_array(pg_temp.chv_retitem((SELECT value::UUID FROM _chv_values WHERE key = 'it_c2'), '1')),
    'TRANSFER', 'uji retur milik kasir lain', NULL, gen_random_uuid(), v_cs, v_epoch);
  INSERT INTO _chv_values (key, value) VALUES ('r_c1_ret_other', v_res::TEXT);
END;
$c1$;

-- ---------------------------------------------------------------------------
-- 3. OWNER: S_OWNER + retur parsial RET_OWNER; void S_C2_VOID (VOID_TODAY);
--    retur RET_OLD pada S_C1_OLD_RET; void VOID_OLD pada S_C1_OLD_VOID.
--    ADMIN: S_ADMIN.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _chv_fixture WHERE label = 'OWNER'));
DO $owner$
DECLARE
  v_res JSONB;
  v_sale UUID;
  v_item UUID;
  v_kg UUID := (SELECT value::UUID FROM _chv_values WHERE key = 'u_kg');
  v_product UUID := (SELECT value::UUID FROM _chv_values WHERE key = 'p_item');
BEGIN
  v_res := public.sale_create(
    jsonb_build_array(pg_temp.chv_line(v_product, v_kg, '2')),
    NULL, '{"cash_received":20000}'::JSONB, NULL, gen_random_uuid(), NULL, NULL);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture sale_create S_OWNER gagal: %', v_res;
  END IF;
  v_sale := (v_res #>> '{data,sale_id}')::UUID;
  INSERT INTO _chv_values (key, value) VALUES ('s_owner', v_sale::TEXT);
  v_item := pg_temp.chv_sale_item(v_sale);
  INSERT INTO _chv_values (key, value) VALUES ('it_owner', v_item::TEXT);

  v_res := public.sale_return_create(
    v_sale, jsonb_build_array(pg_temp.chv_retitem(v_item, '1')),
    'TRANSFER', 'retur pemilik', NULL, gen_random_uuid(), NULL, NULL);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture sale_return_create RET_OWNER gagal: %', v_res;
  END IF;
  INSERT INTO _chv_values (key, value) VALUES ('ret_owner', v_res #>> '{data,return_id}');

  -- Void oleh OWNER atas S_C2_VOID milik CASHIER2 (hari ini).
  v_res := public.sale_void(
    (SELECT value::UUID FROM _chv_values WHERE key = 's_c2_void'),
    'uji batal penjualan kasir dua', NULL, gen_random_uuid(), NULL, NULL);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture sale_void VOID_TODAY gagal: %', v_res;
  END IF;
  INSERT INTO _chv_values (key, value) VALUES
    ('v_today', v_res::TEXT),
    ('void_today', pg_temp.chv_void_of_sale(
      (SELECT value::UUID FROM _chv_values WHERE key = 's_c2_void'))::TEXT);

  -- Retur atas S_C1_OLD_RET (akan digeser > 7 hari setelah retur dibuat).
  v_res := public.sale_return_create(
    (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_old_ret'),
    jsonb_build_array(pg_temp.chv_retitem((SELECT value::UUID FROM _chv_values WHERE key = 'it_c1_old_ret'), '1')),
    'TRANSFER', 'retur penjualan lama', NULL, gen_random_uuid(), NULL, NULL);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture sale_return_create RET_OLD gagal: %', v_res;
  END IF;
  INSERT INTO _chv_values (key, value) VALUES ('ret_old', v_res #>> '{data,return_id}');

  -- Void atas S_C1_OLD_VOID (akan digeser > 7 hari setelah void dibuat).
  v_res := public.sale_void(
    (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_old_void'),
    'uji batal penjualan lama', NULL, gen_random_uuid(), NULL, NULL);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture sale_void VOID_OLD gagal: %', v_res;
  END IF;
  INSERT INTO _chv_values (key, value) VALUES
    ('v_old', v_res::TEXT),
    ('void_old', pg_temp.chv_void_of_sale(
      (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_old_void'))::TEXT);
END;
$owner$;

SELECT pg_temp.set_claims((SELECT user_id FROM _chv_fixture WHERE label = 'ADMIN'));
DO $admin$
DECLARE
  v_res JSONB;
BEGIN
  v_res := public.sale_create(
    jsonb_build_array(pg_temp.chv_line(
      (SELECT value::UUID FROM _chv_values WHERE key = 'p_item'),
      (SELECT value::UUID FROM _chv_values WHERE key = 'u_kg'), '1')),
    NULL, '{"cash_received":10000}'::JSONB, NULL, gen_random_uuid(), NULL, NULL);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture sale_create S_ADMIN gagal: %', v_res;
  END IF;
  INSERT INTO _chv_values (key, value) VALUES ('s_admin', v_res #>> '{data,sale_id}');
END;
$admin$;

-- ---------------------------------------------------------------------------
-- 4. CASHIER1: void milik sendiri S_C1_VOID dengan approval OWNER (sukses);
--    void milik OWNER S_OWNER dengan approval (ditolak AUTH2);
--    sale_returnable_get/sale_void_preview milik OWNER (ditolak AUTH2).
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _chv_fixture WHERE label = 'CASHIER1'));
DO $aksi$
DECLARE
  v_res JSONB;
  v_appr UUID;
  v_cs UUID := (SELECT value::UUID FROM _chv_values WHERE key = 'k_cs_c1');
  v_epoch BIGINT := (SELECT value::BIGINT FROM _chv_values WHERE key = 'k_epoch_c1');
  v_c1 UUID := (SELECT user_id FROM _chv_fixture WHERE label = 'CASHIER1');
  v_owner UUID := (SELECT user_id FROM _chv_fixture WHERE label = 'OWNER');
  v_sale_void UUID := (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_void');
  v_sale_owner UUID := (SELECT value::UUID FROM _chv_values WHERE key = 's_owner');
BEGIN
  v_appr := pg_temp.chv_grant(v_c1, v_owner, '402917', 'VOID_CORRECTION',
    jsonb_build_object('op', 'SALE_VOID', 'sale_id', v_sale_void), 10000)::UUID;
  v_res := public.sale_void(v_sale_void, 'uji batal kasir sendiri', v_appr,
    gen_random_uuid(), v_cs, v_epoch);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture sale_void VOID_C1 gagal: %', v_res;
  END IF;
  INSERT INTO _chv_values (key, value) VALUES
    ('v_c1_own', v_res::TEXT),
    ('void_c1', pg_temp.chv_void_of_sale(v_sale_void)::TEXT);

  v_appr := pg_temp.chv_grant(v_c1, v_owner, '402917', 'VOID_CORRECTION',
    jsonb_build_object('op', 'SALE_VOID', 'sale_id', v_sale_owner), 20000)::UUID;
  v_res := public.sale_void(v_sale_owner, 'uji batal milik orang lain', v_appr,
    gen_random_uuid(), v_cs, v_epoch);
  INSERT INTO _chv_values (key, value) VALUES ('v_c1_other', v_res::TEXT);

  v_res := public.sale_returnable_get(v_sale_owner, v_cs, v_epoch);
  INSERT INTO _chv_values (key, value) VALUES ('ret_get_other', v_res::TEXT);

  v_res := public.sale_void_preview(v_sale_owner, v_cs, v_epoch);
  INSERT INTO _chv_values (key, value) VALUES ('vprev_other', v_res::TEXT);
END;
$aksi$;

-- ---------------------------------------------------------------------------
-- 5. Geser tanggal: 8 hari (> 7 hari) dan 6 hari (batas hari ini-6).
-- ---------------------------------------------------------------------------
SELECT pg_temp.chv_shift_sold_at((SELECT value::UUID FROM _chv_values WHERE key = 's_c1_old'), 8);
SELECT pg_temp.chv_shift_sold_at((SELECT value::UUID FROM _chv_values WHERE key = 's_c1_old_ret'), 8);
SELECT pg_temp.chv_shift_sold_at((SELECT value::UUID FROM _chv_values WHERE key = 's_c1_old_void'), 8);
SELECT pg_temp.chv_shift_sold_at((SELECT value::UUID FROM _chv_values WHERE key = 's_c1_boundary'), 6);

-- ---------------------------------------------------------------------------
-- 6. Kumpulkan hasil semua RPC baca untuk diperiksa.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pg_temp.chv_deny(p_json JSONB, p_code TEXT)
RETURNS BOOLEAN LANGUAGE sql IMMUTABLE AS $$
  SELECT COALESCE(p_json ->> 'ok', '') = 'false'
    AND COALESCE(p_json ->> 'code', p_json -> 'error' ->> 'code') = p_code
$$;
GRANT EXECUTE ON FUNCTION pg_temp.chv_deny(JSONB, TEXT) TO authenticated;

-- Sebagai CASHIER1 (sesi perangkat CASHIER1 aktif).
SELECT pg_temp.set_claims((SELECT user_id FROM _chv_fixture WHERE label = 'CASHIER1'));
INSERT INTO _chv_values (key, value)
SELECT 'sl_c1_default', public.sale_list(NULL, NULL, NULL, NULL, 200, 0)::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'sl_c1_clamp1', public.sale_list(
  (SELECT value::DATE FROM _chv_values WHERE key = 'today') - 10,
  (SELECT value::DATE FROM _chv_values WHERE key = 'today'),
  NULL, NULL, 200, 0)::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'sl_c1_clamp2', public.sale_list(
  (SELECT value::DATE FROM _chv_values WHERE key = 'today') - 10,
  (SELECT value::DATE FROM _chv_values WHERE key = 'today') + 10,
  NULL, NULL, 200, 0)::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'sl_c1_filter_cashier', public.sale_list(
  NULL, NULL, NULL,
  (SELECT user_id FROM _chv_fixture WHERE label = 'CASHIER2'), 200, 0)::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'sl_c1_filter_cust', public.sale_list(
  NULL, NULL,
  (SELECT value::UUID FROM _chv_values WHERE key = 'cust_chv'), NULL, 200, 0)::TEXT;

INSERT INTO _chv_values (key, value)
SELECT 'sg_c1_c2', public.sale_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 's_c2'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'sg_c1_owner', public.sale_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 's_owner'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'sg_c1_admin', public.sale_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 's_admin'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'sg_c1_old', public.sale_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_old'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'sg_c1_old_ret', public.sale_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_old_ret'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'sg_c1_old_void', public.sale_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_old_void'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'sg_c1_boundary', public.sale_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_boundary'))::TEXT;

INSERT INTO _chv_values (key, value)
SELECT 'rlist_c1', public.sale_return_list(NULL, NULL, NULL, 200, 0,
  (SELECT value::UUID FROM _chv_values WHERE key = 'k_cs_c1'),
  (SELECT value::BIGINT FROM _chv_values WHERE key = 'k_epoch_c1'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'rlist_c1_old', public.sale_return_list(
  (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_old_ret'),
  NULL, NULL, 200, 0,
  (SELECT value::UUID FROM _chv_values WHERE key = 'k_cs_c1'),
  (SELECT value::BIGINT FROM _chv_values WHERE key = 'k_epoch_c1'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'rget_c1_c2', public.sale_return_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 'ret_c2'),
  (SELECT value::UUID FROM _chv_values WHERE key = 'k_cs_c1'),
  (SELECT value::BIGINT FROM _chv_values WHERE key = 'k_epoch_c1'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'rget_c1_owner', public.sale_return_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 'ret_owner'),
  (SELECT value::UUID FROM _chv_values WHERE key = 'k_cs_c1'),
  (SELECT value::BIGINT FROM _chv_values WHERE key = 'k_epoch_c1'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'rget_c1_c1', public.sale_return_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 'ret_c1'),
  (SELECT value::UUID FROM _chv_values WHERE key = 'k_cs_c1'),
  (SELECT value::BIGINT FROM _chv_values WHERE key = 'k_epoch_c1'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'rget_c1_old', public.sale_return_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 'ret_old'),
  (SELECT value::UUID FROM _chv_values WHERE key = 'k_cs_c1'),
  (SELECT value::BIGINT FROM _chv_values WHERE key = 'k_epoch_c1'))::TEXT;

INSERT INTO _chv_values (key, value)
SELECT 'vlist_c1', public.sale_void_list(NULL, NULL, NULL, 200, 0,
  (SELECT value::UUID FROM _chv_values WHERE key = 'k_cs_c1'),
  (SELECT value::BIGINT FROM _chv_values WHERE key = 'k_epoch_c1'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'vlist_c1_old_sale', public.sale_void_list(
  (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_old_void'),
  NULL, NULL, 200, 0,
  (SELECT value::UUID FROM _chv_values WHERE key = 'k_cs_c1'),
  (SELECT value::BIGINT FROM _chv_values WHERE key = 'k_epoch_c1'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'vget_c1_today', public.sale_void_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 'void_today'),
  (SELECT value::UUID FROM _chv_values WHERE key = 'k_cs_c1'),
  (SELECT value::BIGINT FROM _chv_values WHERE key = 'k_epoch_c1'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'vget_c1_c1', public.sale_void_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 'void_c1'),
  (SELECT value::UUID FROM _chv_values WHERE key = 'k_cs_c1'),
  (SELECT value::BIGINT FROM _chv_values WHERE key = 'k_epoch_c1'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'vget_c1_old', public.sale_void_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 'void_old'),
  (SELECT value::UUID FROM _chv_values WHERE key = 'k_cs_c1'),
  (SELECT value::BIGINT FROM _chv_values WHERE key = 'k_epoch_c1'))::TEXT;

-- Sebagai OWNER (manajer).
SELECT pg_temp.set_claims((SELECT user_id FROM _chv_fixture WHERE label = 'OWNER'));
INSERT INTO _chv_values (key, value)
SELECT 'sl_owner', public.sale_list(NULL, NULL, NULL, NULL, 200, 0)::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'sg_owner_old', public.sale_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_old'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'sg_owner_owner', public.sale_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 's_owner'))::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'rget_owner_old', public.sale_return_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 'ret_old'), NULL, NULL)::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'rget_owner_owner', public.sale_return_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 'ret_owner'), NULL, NULL)::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'rlist_owner_all', public.sale_return_list(NULL, NULL, NULL, 200, 0, NULL, NULL)::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'rlist_owner_sale_old', public.sale_return_list(
  (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_old_ret'),
  NULL, NULL, 200, 0, NULL, NULL)::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'rlist_owner_today', public.sale_return_list(
  NULL,
  (SELECT value::DATE FROM _chv_values WHERE key = 'today'),
  (SELECT value::DATE FROM _chv_values WHERE key = 'today'),
  200, 0, NULL, NULL)::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'vget_owner_old', public.sale_void_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 'void_old'), NULL, NULL)::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'vlist_owner_sale_old', public.sale_void_list(
  (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_old_void'),
  NULL, NULL, 200, 0, NULL, NULL)::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'vlist_owner_today', public.sale_void_list(
  NULL,
  (SELECT value::DATE FROM _chv_values WHERE key = 'today'),
  (SELECT value::DATE FROM _chv_values WHERE key = 'today'),
  200, 0, NULL, NULL)::TEXT;

-- Sebagai ADMIN.
SELECT pg_temp.set_claims((SELECT user_id FROM _chv_fixture WHERE label = 'ADMIN'));
INSERT INTO _chv_values (key, value)
SELECT 'sl_admin', public.sale_list(NULL, NULL, NULL, NULL, 200, 0)::TEXT;
INSERT INTO _chv_values (key, value)
SELECT 'sg_admin_old', public.sale_get(
  (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_old'))::TEXT;

-- ---------------------------------------------------------------------------
-- 7. Pemeriksaan fixture.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(1, 'Fixture 10 penjualan sukses, 3 VOIDED, tanggal lama 8 hari & batas 6 hari',
  'sales=10 valid; voided=3; old=3 hari-8; boundary=hari-6',
  format('valid=%s voided=%s old8=%s boundary6=%s',
    (SELECT count(*) FROM _chv_values WHERE key IN
      ('s_c2','s_c2_void','s_c1','s_c1_void','s_c1_old','s_c1_boundary',
       's_c1_old_ret','s_c1_old_void','s_owner','s_admin')
      AND value ~ '^[0-9a-f-]{36}$'),
    (SELECT count(*) FROM public.sales WHERE id IN (
      SELECT value::UUID FROM _chv_values WHERE key IN ('s_c2_void','s_c1_void','s_c1_old_void'))
      AND status = 'VOIDED'),
    (SELECT count(*) FROM public.sales WHERE id IN (
      SELECT value::UUID FROM _chv_values WHERE key IN ('s_c1_old','s_c1_old_ret','s_c1_old_void'))
      AND (sold_at AT TIME ZONE 'Asia/Jakarta')::DATE
        = (SELECT value::DATE FROM _chv_values WHERE key = 'today') - 8),
    (SELECT count(*) FROM public.sales WHERE id = (
      SELECT value::UUID FROM _chv_values WHERE key = 's_c1_boundary')
      AND (sold_at AT TIME ZONE 'Asia/Jakarta')::DATE
        = (SELECT value::DATE FROM _chv_values WHERE key = 'today') - 6)),
  (SELECT count(*) FROM _chv_values WHERE key IN
    ('s_c2','s_c2_void','s_c1','s_c1_void','s_c1_old','s_c1_boundary',
     's_c1_old_ret','s_c1_old_void','s_owner','s_admin')
    AND value ~ '^[0-9a-f-]{36}$') = 10
  AND (SELECT count(*) FROM public.sales WHERE id IN (
    SELECT value::UUID FROM _chv_values WHERE key IN ('s_c2_void','s_c1_void','s_c1_old_void'))
    AND status = 'VOIDED') = 3
  AND (SELECT count(*) FROM public.sales WHERE id IN (
    SELECT value::UUID FROM _chv_values WHERE key IN ('s_c1_old','s_c1_old_ret','s_c1_old_void'))
    AND (sold_at AT TIME ZONE 'Asia/Jakarta')::DATE
      = (SELECT value::DATE FROM _chv_values WHERE key = 'today') - 8) = 3
  AND (SELECT count(*) FROM public.sales WHERE id = (
    SELECT value::UUID FROM _chv_values WHERE key = 's_c1_boundary')
    AND (sold_at AT TIME ZONE 'Asia/Jakarta')::DATE
      = (SELECT value::DATE FROM _chv_values WHERE key = 'today') - 6) = 1);

SELECT pg_temp.catat(2, 'Fixture 4 retur & 3 void sukses (ID valid; void_old/ret_old punya returned_at/voided_at hari ini)',
  'returns=4; voids=3; old ids valid',
  format('ret_valid=%s void_valid=%s ret_old=today void_old=today',
    (SELECT count(*) FROM _chv_values WHERE key IN ('ret_c2','ret_c1','ret_owner','ret_old')
      AND value ~ '^[0-9a-f-]{36}$'),
    (SELECT count(*) FROM _chv_values WHERE key IN ('void_today','void_c1','void_old')
      AND value ~ '^[0-9a-f-]{36}$')),
  (SELECT count(*) FROM _chv_values WHERE key IN ('ret_c2','ret_c1','ret_owner','ret_old')
    AND value ~ '^[0-9a-f-]{36}$') = 4
  AND (SELECT count(*) FROM _chv_values WHERE key IN ('void_today','void_c1','void_old')
    AND value ~ '^[0-9a-f-]{36}$') = 3
  AND (SELECT (returned_at AT TIME ZONE 'Asia/Jakarta')::DATE FROM public.sale_returns
       WHERE id = (SELECT value::UUID FROM _chv_values WHERE key = 'ret_old'))
      = (SELECT value::DATE FROM _chv_values WHERE key = 'today')
  AND (SELECT (voided_at AT TIME ZONE 'Asia/Jakarta')::DATE FROM public.sale_voids
       WHERE id = (SELECT value::UUID FROM _chv_values WHERE key = 'void_old'))
      = (SELECT value::DATE FROM _chv_values WHERE key = 'today'));

-- ---------------------------------------------------------------------------
-- 8. (a) Kasir A melihat penjualan kasir B, OWNER, dan ADMIN.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(3, '(a) sale_list CASHIER1 memuat penjualan CASHIER2, OWNER, ADMIN, dan sendiri; >=4 penjual',
  'ok; s_c2,s_owner,s_admin,s_c1 ada; distinct_cashier>=4',
  format('ok=%s s_c2=%s s_owner=%s s_admin=%s s_c1=%s distinct=%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sl_c1_default'),
    EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e
      WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c2')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e
      WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_owner')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e
      WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_admin')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e
      WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1')),
    (SELECT count(DISTINCT e ->> 'cashier_user_id') FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e)),
  (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sl_c1_default') = 'true'
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e
    WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c2'))
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e
    WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_owner'))
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e
    WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_admin'))
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e
    WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1'))
  AND (SELECT count(DISTINCT e ->> 'cashier_user_id') FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e) >= 4);

SELECT pg_temp.catat(4, '(a) sale_get CASHIER1 pada penjualan CASHIER2, OWNER, ADMIN berhasil & penjual sesuai',
  'ok semua; cashier_user_id cocok',
  format('c2=%s/%s owner=%s/%s admin=%s/%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sg_c1_c2'),
    (SELECT value::JSONB #>> '{data,cashier_user_id}' FROM _chv_values WHERE key = 'sg_c1_c2'),
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sg_c1_owner'),
    (SELECT value::JSONB #>> '{data,cashier_user_id}' FROM _chv_values WHERE key = 'sg_c1_owner'),
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sg_c1_admin'),
    (SELECT value::JSONB #>> '{data,cashier_user_id}' FROM _chv_values WHERE key = 'sg_c1_admin')),
  (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sg_c1_c2') = 'true'
  AND (SELECT value::JSONB #>> '{data,cashier_user_id}' FROM _chv_values WHERE key = 'sg_c1_c2')
      = (SELECT user_id::TEXT FROM _chv_fixture WHERE label = 'CASHIER2')
  AND (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sg_c1_owner') = 'true'
  AND (SELECT value::JSONB #>> '{data,cashier_user_id}' FROM _chv_values WHERE key = 'sg_c1_owner')
      = (SELECT user_id::TEXT FROM _chv_fixture WHERE label = 'OWNER')
  AND (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sg_c1_admin') = 'true'
  AND (SELECT value::JSONB #>> '{data,cashier_user_id}' FROM _chv_values WHERE key = 'sg_c1_admin')
      = (SELECT user_id::TEXT FROM _chv_fixture WHERE label = 'ADMIN'));

-- ---------------------------------------------------------------------------
-- 9. (b) > 7 hari tidak terlihat kasir; tetap terlihat OWNER/ADMIN.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(5, '(b) sale_list CASHIER1: penjualan >7 hari tidak ada; batas hari-6 tetap ada',
  'ok; lama tidak ada (3); boundary ada',
  format('ok=%s old=%s boundary=%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sl_c1_default'),
    (SELECT count(*) FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e
      WHERE e ->> 'sale_id' IN (
        SELECT value FROM _chv_values WHERE key IN ('s_c1_old','s_c1_old_ret','s_c1_old_void'))),
    EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e
      WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1_boundary'))),
  (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sl_c1_default') = 'true'
  AND (SELECT count(*) FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e
    WHERE e ->> 'sale_id' IN (
      SELECT value FROM _chv_values WHERE key IN ('s_c1_old','s_c1_old_ret','s_c1_old_void'))) = 0
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e
    WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1_boundary'))
  AND (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sg_c1_boundary') = 'true');

SELECT pg_temp.catat(6, '(b) sale_get CASHIER1 penjualan >7 hari -> AUTH2 (3 penjualan)',
  'AUTH2 semua',
  format('old=%s old_ret=%s old_void=%s',
    (SELECT value::JSONB #>> '{code}' FROM _chv_values WHERE key = 'sg_c1_old'),
    (SELECT value::JSONB #>> '{code}' FROM _chv_values WHERE key = 'sg_c1_old_ret'),
    (SELECT value::JSONB #>> '{code}' FROM _chv_values WHERE key = 'sg_c1_old_void')),
  pg_temp.chv_deny((SELECT value::JSONB FROM _chv_values WHERE key = 'sg_c1_old'), 'AUTH2')
  AND pg_temp.chv_deny((SELECT value::JSONB FROM _chv_values WHERE key = 'sg_c1_old_ret'), 'AUTH2')
  AND pg_temp.chv_deny((SELECT value::JSONB FROM _chv_values WHERE key = 'sg_c1_old_void'), 'AUTH2'));

SELECT pg_temp.catat(7, '(b) OWNER & ADMIN tetap melihat penjualan lama (list & get)',
  'semua ok; s_c1_old ada di list keduanya',
  format('owner_get=%s admin_get=%s owner_list=%s admin_list=%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sg_owner_old'),
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sg_admin_old'),
    EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_owner')) e
      WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1_old')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_admin')) e
      WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1_old'))),
  (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sg_owner_old') = 'true'
  AND (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sg_admin_old') = 'true'
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_owner')) e
    WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1_old'))
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_admin')) e
    WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1_old')));

-- ---------------------------------------------------------------------------
-- 10. (c) Kunci biaya tidak boleh diterima kasir di 6 RPC baca.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(8, '(c) Detektor kunci biaya terbukti mendeteksi pada respons manajer (bukan vakum)',
  'semua > 0: sale_list, sale_get, return_list, return_get',
  format('sale_list=%s sale_get=%s ret_list=%s ret_get=%s',
    pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'sl_owner')),
    pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'sg_owner_owner')),
    pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'rlist_owner_all')),
    pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'rget_owner_owner'))),
  pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'sl_owner')) > 0
  AND pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'sg_owner_owner')) > 0
  AND pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'rlist_owner_all')) > 0
  AND pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'rget_owner_owner')) > 0);

SELECT pg_temp.catat(9, '(c) CASHIER1 tidak menerima kunci biaya di sale_list/get, return_list/get, void_list/get',
  'semua 0; data sale_get tanpa kunci gross_profit; lines tanpa kunci biaya',
  format('sl=%s sg_c2=%s sg_owner=%s sg_admin=%s rl=%s rg=%s vl=%s vg=%s',
    pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'sl_c1_default')),
    pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'sg_c1_c2')),
    pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'sg_c1_owner')),
    pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'sg_c1_admin')),
    pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'rlist_c1')),
    pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'rget_c1_c2')),
    pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'vlist_c1')),
    pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'vget_c1_today'))),
  pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'sl_c1_default')) = 0
  AND pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'sg_c1_c2')) = 0
  AND pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'sg_c1_owner')) = 0
  AND pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'sg_c1_admin')) = 0
  AND pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'rlist_c1')) = 0
  AND pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'rget_c1_c2')) = 0
  AND pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'vlist_c1')) = 0
  AND pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'vget_c1_today')) = 0
  AND NOT ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'sg_c1_c2') ? 'gross_profit')
  AND (SELECT count(*) FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e
    WHERE (e ? 'cogs_amount') OR (e ? 'gross_profit')) = 0
  AND (SELECT count(*) FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'lines' FROM _chv_values WHERE key = 'sg_c1_c2')) e
    WHERE (e ? 'cogs_amount') OR (e ? 'gross_profit') OR (e ? 'below_cost') OR (e ? 'allocations')) = 0);

-- ---------------------------------------------------------------------------
-- 11. (d) Clamp p_from/p_to dan filter penjual/pelanggan untuk kasir.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(10, '(d) sale_list CASHIER1 p_from=hari-10 di-clamp ke hari-6: boundary ada, lama tidak ada, semua tanggal dalam 7 hari',
  'ok; boundary ada; old tidak ada; semua tanggal [today-6, today]',
  format('ok=%s boundary=%s old=%s luar=%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sl_c1_clamp1'),
    EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_clamp1')) e
      WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1_boundary')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_clamp1')) e
      WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1_old')),
    (SELECT count(*) FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_clamp1')) e
      WHERE ((e ->> 'sold_at')::TIMESTAMPTZ AT TIME ZONE 'Asia/Jakarta')::DATE
        NOT BETWEEN ((SELECT value::DATE FROM _chv_values WHERE key = 'today') - 6)
                AND (SELECT value::DATE FROM _chv_values WHERE key = 'today'))),
  (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sl_c1_clamp1') = 'true'
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_clamp1')) e
    WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1_boundary'))
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_clamp1')) e
    WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1_old'))
  AND (SELECT count(*) FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_clamp1')) e
    WHERE ((e ->> 'sold_at')::TIMESTAMPTZ AT TIME ZONE 'Asia/Jakarta')::DATE
      NOT BETWEEN ((SELECT value::DATE FROM _chv_values WHERE key = 'today') - 6)
              AND (SELECT value::DATE FROM _chv_values WHERE key = 'today')) = 0);

SELECT pg_temp.catat(11, '(d) sale_list CASHIER1 p_to=hari+10 di-clamp ke hari ini: sukses, semua tanggal <= hari ini',
  'ok; s_c1 ada; semua tanggal [today-6, today]',
  format('ok=%s s_c1=%s luar=%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sl_c1_clamp2'),
    EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_clamp2')) e
      WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1')),
    (SELECT count(*) FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_clamp2')) e
      WHERE ((e ->> 'sold_at')::TIMESTAMPTZ AT TIME ZONE 'Asia/Jakarta')::DATE
        NOT BETWEEN ((SELECT value::DATE FROM _chv_values WHERE key = 'today') - 6)
                AND (SELECT value::DATE FROM _chv_values WHERE key = 'today'))),
  (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sl_c1_clamp2') = 'true'
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_clamp2')) e
    WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1'))
  AND (SELECT count(*) FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_clamp2')) e
    WHERE ((e ->> 'sold_at')::TIMESTAMPTZ AT TIME ZONE 'Asia/Jakarta')::DATE
      NOT BETWEEN ((SELECT value::DATE FROM _chv_values WHERE key = 'today') - 6)
              AND (SELECT value::DATE FROM _chv_values WHERE key = 'today')) = 0);

SELECT pg_temp.catat(12, '(d) Filter p_cashier_user_id & p_customer_id bekerja untuk sale_list kasir',
  'filter kasir: semua=CASHIER2 & s_c2 ada; filter pelanggan: semua=cust & s_c2 ada',
  format('fc_ok=%s fc_semua_c2=%s fc_s_c2=%s fcust_ok=%s fcust_semua=%s fcust_s_c2=%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sl_c1_filter_cashier'),
    (SELECT count(*) FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_filter_cashier')) e
      WHERE e ->> 'cashier_user_id' <> (SELECT user_id::TEXT FROM _chv_fixture WHERE label = 'CASHIER2')) = 0,
    EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_filter_cashier')) e
      WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c2')),
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sl_c1_filter_cust'),
    (SELECT count(*) FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_filter_cust')) e
      WHERE e ->> 'customer_id' IS DISTINCT FROM (SELECT value FROM _chv_values WHERE key = 'cust_chv')) = 0,
    EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_filter_cust')) e
      WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c2'))),
  (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sl_c1_filter_cashier') = 'true'
  AND (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'sl_c1_filter_cashier')::INT >= 1
  AND (SELECT count(*) FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_filter_cashier')) e
    WHERE e ->> 'cashier_user_id' = (SELECT user_id::TEXT FROM _chv_fixture WHERE label = 'CASHIER2'))
    = (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'sl_c1_filter_cashier')::INT
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_filter_cashier')) e
    WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c2'))
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_filter_cashier')) e
    WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1'))
  AND (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'sl_c1_filter_cust') = 'true'
  AND (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'sl_c1_filter_cust')::INT >= 1
  AND (SELECT count(*) FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_filter_cust')) e
    WHERE e ->> 'customer_id' = (SELECT value FROM _chv_values WHERE key = 'cust_chv'))
    = (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'sl_c1_filter_cust')::INT
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_filter_cust')) e
    WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c2'))
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_filter_cust')) e
    WHERE e ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1')));

-- ---------------------------------------------------------------------------
-- 12. (e) Hak aksi tetap milik sendiri (RPC aksi tidak berubah).
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(13, '(e) CASHIER1 retur penjualan CASHIER2 -> RET03',
  'RET03',
  format('ok=%s code=%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'r_c1_ret_other'),
    (SELECT value::JSONB #>> '{code}' FROM _chv_values WHERE key = 'r_c1_ret_other')),
  pg_temp.chv_deny((SELECT value::JSONB FROM _chv_values WHERE key = 'r_c1_ret_other'), 'RET03'));

SELECT pg_temp.catat(14, '(e) CASHIER1 void penjualan OWNER -> AUTH2',
  'AUTH2',
  format('ok=%s code=%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'v_c1_other'),
    (SELECT value::JSONB #>> '{code}' FROM _chv_values WHERE key = 'v_c1_other')),
  pg_temp.chv_deny((SELECT value::JSONB FROM _chv_values WHERE key = 'v_c1_other'), 'AUTH2'));

SELECT pg_temp.catat(15, '(e) CASHIER1 sale_returnable_get & sale_void_preview penjualan OWNER -> AUTH2',
  'AUTH2 keduanya',
  format('returnable=%s preview=%s',
    (SELECT value::JSONB #>> '{code}' FROM _chv_values WHERE key = 'ret_get_other'),
    (SELECT value::JSONB #>> '{code}' FROM _chv_values WHERE key = 'vprev_other')),
  pg_temp.chv_deny((SELECT value::JSONB FROM _chv_values WHERE key = 'ret_get_other'), 'AUTH2')
  AND pg_temp.chv_deny((SELECT value::JSONB FROM _chv_values WHERE key = 'vprev_other'), 'AUTH2'));

SELECT pg_temp.catat(16, '(e) CASHIER1 tetap bisa retur & void (dengan approval) penjualan miliknya',
  'retur ok returned_by=CASHIER1; void ok status VOIDED',
  format('ret_ok=%s ret_by=%s void_ok=%s status=%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'rget_c1_c1'),
    (SELECT value::JSONB #>> '{data,returned_by}' FROM _chv_values WHERE key = 'rget_c1_c1'),
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'vget_c1_c1'),
    (SELECT status FROM public.sales
      WHERE id = (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_void'))),
  (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'rget_c1_c1') = 'true'
  AND (SELECT value::JSONB #>> '{data,returned_by}' FROM _chv_values WHERE key = 'rget_c1_c1')
      = (SELECT user_id::TEXT FROM _chv_fixture WHERE label = 'CASHIER1')
  AND (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'vget_c1_c1') = 'true'
  AND (SELECT status FROM public.sales
       WHERE id = (SELECT value::UUID FROM _chv_values WHERE key = 's_c1_void')) = 'VOIDED');

-- ---------------------------------------------------------------------------
-- 13. (f) Kunci lama + return_status/returned_total_amount utuh.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE _chv_sl_items AS
SELECT 'c1'::TEXT AS src, e AS item
FROM jsonb_array_elements(
  (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_c1_default')) e
UNION ALL
SELECT 'mgr'::TEXT, e
FROM jsonb_array_elements(
  (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'sl_owner')) e;

CREATE TEMP TABLE _chv_rlist_items AS
SELECT 'c1'::TEXT AS src, e AS item
FROM jsonb_array_elements(
  (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'rlist_c1')) e
UNION ALL
SELECT 'mgr'::TEXT, e
FROM jsonb_array_elements(
  (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'rlist_owner_all')) e;

CREATE TEMP TABLE _chv_vlist_items AS
SELECT 'c1'::TEXT AS src, e AS item
FROM jsonb_array_elements(
  (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'vlist_c1')) e
UNION ALL
SELECT 'mgr'::TEXT, e
FROM jsonb_array_elements(
  (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'vlist_owner_today')) e;

SELECT pg_temp.catat(17, '(f) sale_list: semua item kasir & manajer memiliki kunci lama + return_status + returned_total_amount',
  'missing kasir=0; missing manajer=0; hanya manajer punya cogs_amount/gross_profit',
  format('items_kasir=%s miss_kasir=%s items_mgr=%s miss_mgr=%s byr_cogs=%s mgr_cogs=%s',
    (SELECT count(*) FROM _chv_sl_items WHERE src = 'c1'),
    (SELECT count(*) FROM _chv_sl_items WHERE src = 'c1' AND NOT (item ?& ARRAY[
      'sale_id','sale_number','sold_at','status','cashier_user_id','cashier_user_name',
      'cash_session_id','customer_id','customer_name','total_exact','rounding_amount',
      'total_final','credit_amount','void_number','voided_at','void_reason','voided_by',
      'voided_by_name','receivable_remaining','has_discount','has_below_cost',
      'return_status','returned_total_amount'])),
    (SELECT count(*) FROM _chv_sl_items WHERE src = 'mgr'),
    (SELECT count(*) FROM _chv_sl_items WHERE src = 'mgr' AND NOT (item ?& ARRAY[
      'sale_id','sale_number','sold_at','status','cashier_user_id','cashier_user_name',
      'cash_session_id','customer_id','customer_name','total_exact','rounding_amount',
      'total_final','credit_amount','void_number','voided_at','void_reason','voided_by',
      'voided_by_name','receivable_remaining','has_discount','has_below_cost',
      'return_status','returned_total_amount'])),
    (SELECT count(*) FROM _chv_sl_items WHERE src = 'c1' AND ((item ? 'cogs_amount') OR (item ? 'gross_profit'))),
    (SELECT count(*) FROM _chv_sl_items WHERE src = 'mgr' AND (item ? 'cogs_amount') AND (item ? 'gross_profit'))),
  (SELECT count(*) FROM _chv_sl_items WHERE src = 'c1') > 0
  AND (SELECT count(*) FROM _chv_sl_items WHERE src = 'c1' AND NOT (item ?& ARRAY[
    'sale_id','sale_number','sold_at','status','cashier_user_id','cashier_user_name',
    'cash_session_id','customer_id','customer_name','total_exact','rounding_amount',
    'total_final','credit_amount','void_number','voided_at','void_reason','voided_by',
    'voided_by_name','receivable_remaining','has_discount','has_below_cost',
    'return_status','returned_total_amount'])) = 0
  AND (SELECT count(*) FROM _chv_sl_items WHERE src = 'mgr' AND NOT (item ?& ARRAY[
    'sale_id','sale_number','sold_at','status','cashier_user_id','cashier_user_name',
    'cash_session_id','customer_id','customer_name','total_exact','rounding_amount',
    'total_final','credit_amount','void_number','voided_at','void_reason','voided_by',
    'voided_by_name','receivable_remaining','has_discount','has_below_cost',
    'return_status','returned_total_amount'])) = 0
  AND (SELECT count(*) FROM _chv_sl_items WHERE src = 'c1'
    AND ((item ? 'cogs_amount') OR (item ? 'gross_profit'))) = 0
  AND (SELECT count(*) FROM _chv_sl_items WHERE src = 'mgr'
    AND (item ? 'cogs_amount') AND (item ? 'gross_profit')) > 0);

SELECT pg_temp.catat(18, '(f) sale_get: kunci lama utuh; kasir tanpa gross_profit/allocations/cogs; manajer tetap punya',
  'semua kunci lama ada; kasir tanpa kunci biaya (data & lines); manajer punya gross_profit/cogs/allocations',
  format('c1_keys=%s mgr_keys=%s c1_gp=%s mgr_gp=%s c1_line_lama=%s mgr_line_lama=%s c1_line_biaya=%s mgr_line_biaya=%s',
    ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'sg_c1_c2') ?& ARRAY[
      'sale_id','sale_number','sold_at','status','cashier_user_id','cashier_user_name',
      'cash_session_id','customer_id','customer_name','subtotal','discount_total',
      'total_exact','rounding_amount','total_final','cash_received','cash_due','change_given',
      'qris_amount','transfer_amount','credit_amount','void_number','voided_at','void_reason',
      'voided_by','voided_by_name','receivable_id','receivable_remaining','receivable_status',
      'return_status','has_discount','has_below_cost','payments','lines']),
    ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'sg_owner_owner') ?& ARRAY[
      'sale_id','sale_number','sold_at','status','cashier_user_id','cashier_user_name',
      'cash_session_id','customer_id','customer_name','subtotal','discount_total',
      'total_exact','rounding_amount','total_final','cash_received','cash_due','change_given',
      'qris_amount','transfer_amount','credit_amount','void_number','voided_at','void_reason',
      'voided_by','voided_by_name','receivable_id','receivable_remaining','receivable_status',
      'return_status','has_discount','has_below_cost','payments','lines']),
    ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'sg_c1_c2') ? 'gross_profit'),
    ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'sg_owner_owner') ? 'gross_profit'),
    ((SELECT value::JSONB #> '{data,lines,0}' FROM _chv_values WHERE key = 'sg_c1_c2') ?& ARRAY[
      'line_no','product_id','sku','product_name','unit_id','quantity','base_quantity',
      'returned_quantity','price_source','unit_price','line_subtotal','discount_amount','line_net']),
    ((SELECT value::JSONB #> '{data,lines,0}' FROM _chv_values WHERE key = 'sg_owner_owner') ?& ARRAY[
      'line_no','product_id','sku','product_name','unit_id','quantity','base_quantity',
      'returned_quantity','price_source','unit_price','line_subtotal','discount_amount','line_net']),
    ((SELECT value::JSONB #> '{data,lines,0}' FROM _chv_values WHERE key = 'sg_c1_c2') ?| ARRAY[
      'cogs_amount','gross_profit','below_cost','allocations']),
    ((SELECT value::JSONB #> '{data,lines,0}' FROM _chv_values WHERE key = 'sg_owner_owner') ?& ARRAY[
      'cogs_amount','gross_profit','below_cost','allocations'])),
  ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'sg_c1_c2') ?& ARRAY[
    'sale_id','sale_number','sold_at','status','cashier_user_id','cashier_user_name',
    'cash_session_id','customer_id','customer_name','subtotal','discount_total',
    'total_exact','rounding_amount','total_final','cash_received','cash_due','change_given',
    'qris_amount','transfer_amount','credit_amount','void_number','voided_at','void_reason',
    'voided_by','voided_by_name','receivable_id','receivable_remaining','receivable_status',
    'return_status','has_discount','has_below_cost','payments','lines'])
  AND ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'sg_owner_owner') ?& ARRAY[
    'sale_id','sale_number','sold_at','status','cashier_user_id','cashier_user_name',
    'cash_session_id','customer_id','customer_name','subtotal','discount_total',
    'total_exact','rounding_amount','total_final','cash_received','cash_due','change_given',
    'qris_amount','transfer_amount','credit_amount','void_number','voided_at','void_reason',
    'voided_by','voided_by_name','receivable_id','receivable_remaining','receivable_status',
    'return_status','has_discount','has_below_cost','payments','lines'])
  AND NOT ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'sg_c1_c2') ? 'gross_profit')
  AND ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'sg_owner_owner') ? 'gross_profit')
  AND ((SELECT value::JSONB #> '{data,lines,0}' FROM _chv_values WHERE key = 'sg_c1_c2') ?& ARRAY[
    'line_no','product_id','sku','product_name','unit_id','quantity','base_quantity',
    'returned_quantity','price_source','unit_price','line_subtotal','discount_amount','line_net'])
  AND NOT ((SELECT value::JSONB #> '{data,lines,0}' FROM _chv_values WHERE key = 'sg_c1_c2') ?| ARRAY[
    'cogs_amount','gross_profit','below_cost','allocations'])
  AND ((SELECT value::JSONB #> '{data,lines,0}' FROM _chv_values WHERE key = 'sg_owner_owner') ?& ARRAY[
    'line_no','product_id','sku','product_name','unit_id','quantity','base_quantity',
    'returned_quantity','price_source','unit_price','line_subtotal','discount_amount','line_net',
    'cogs_amount','gross_profit','below_cost','allocations'])
  AND (SELECT count(*) FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'lines' FROM _chv_values WHERE key = 'sg_c1_c2')) e
    WHERE (e ?| ARRAY['cogs_amount','gross_profit','below_cost','allocations'])) = 0
  AND (SELECT count(*) FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'lines' FROM _chv_values WHERE key = 'sg_owner_owner')) e
    WHERE NOT (e ?& ARRAY['cogs_amount','gross_profit','below_cost','allocations'])) = 0);

SELECT pg_temp.catat(19, '(f) return_status/returned_total_amount benar & sama kasir vs manajer (s_c2, s_c1, s_owner, s_admin, s_c1_void)',
  's_c2 PARTIAL/10000; s_c1 FULL/10000; s_owner PARTIAL/10000; s_admin NONE/null; s_c1_void VOIDED/NONE',
  format('c2=%s/%s c1=%s/%s owner=%s/%s admin=%s/%s void=%s beda=%s',
    (SELECT item ->> 'return_status' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c2')),
    (SELECT item ->> 'returned_total_amount' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c2')),
    (SELECT item ->> 'return_status' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1')),
    (SELECT item ->> 'returned_total_amount' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1')),
    (SELECT item ->> 'return_status' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_owner')),
    (SELECT item ->> 'returned_total_amount' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_owner')),
    (SELECT item ->> 'return_status' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_admin')),
    COALESCE((SELECT item ->> 'returned_total_amount' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_admin')), 'null'),
    (SELECT (item ->> 'status') || '/' || (item ->> 'return_status') FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1_void')),
    (SELECT count(*) FROM _chv_values k CROSS JOIN LATERAL (
       SELECT item ->> 'return_status' AS c_rs, item ->> 'returned_total_amount' AS c_ra
       FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = k.value) c
     CROSS JOIN LATERAL (
       SELECT item ->> 'return_status' AS m_rs, item ->> 'returned_total_amount' AS m_ra
       FROM _chv_sl_items WHERE src = 'mgr' AND item ->> 'sale_id' = k.value) m
     WHERE k.key IN ('s_c2','s_c1','s_owner','s_admin','s_c1_void')
       AND (c.c_rs IS DISTINCT FROM m.m_rs OR c.c_ra IS DISTINCT FROM m.m_ra))),
  (SELECT item ->> 'return_status' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c2')) = 'PARTIAL'
  AND (SELECT item ->> 'returned_total_amount' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c2'))::BIGINT = 10000
  AND (SELECT item ->> 'return_status' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1')) = 'FULL'
  AND (SELECT item ->> 'returned_total_amount' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1'))::BIGINT = 10000
  AND (SELECT item ->> 'return_status' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_owner')) = 'PARTIAL'
  AND (SELECT item ->> 'returned_total_amount' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_owner'))::BIGINT = 10000
  AND (SELECT item ->> 'return_status' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_admin')) = 'NONE'
  AND (SELECT item ->> 'returned_total_amount' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_admin')) IS NULL
  AND (SELECT item ->> 'status' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1_void')) = 'VOIDED'
  AND (SELECT item ->> 'return_status' FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = (SELECT value FROM _chv_values WHERE key = 's_c1_void')) = 'NONE'
  AND (SELECT count(*) FROM _chv_values k CROSS JOIN LATERAL (
       SELECT item ->> 'return_status' AS c_rs, item ->> 'returned_total_amount' AS c_ra
       FROM _chv_sl_items WHERE src = 'c1' AND item ->> 'sale_id' = k.value) c
     CROSS JOIN LATERAL (
       SELECT item ->> 'return_status' AS m_rs, item ->> 'returned_total_amount' AS m_ra
       FROM _chv_sl_items WHERE src = 'mgr' AND item ->> 'sale_id' = k.value) m
     WHERE k.key IN ('s_c2','s_c1','s_owner','s_admin','s_c1_void')
       AND (c.c_rs IS DISTINCT FROM m.m_rs OR c.c_ra IS DISTINCT FROM m.m_ra)) = 0);

SELECT pg_temp.catat(20, '(f) Kunci lama retur & void list/get utuh; kasir tanpa loss_amount/alokasi; manajer tetap punya',
  'semua kunci lama ada; kasir tanpa kunci biaya; manajer return_get punya loss_amount + allocations',
  format('rl_c1_miss=%s rl_mgr_loss=%s rg_c1_miss=%s rg_c1_cost=%s rg_mgr_loss=%s rg_mgr_alloc=%s vg_c1_miss=%s vg_mgr_miss=%s vl_c1_miss=%s vl_mgr_miss=%s',
    (SELECT count(*) FROM _chv_rlist_items WHERE src = 'c1' AND NOT (item ?& ARRAY[
      'return_id','return_number','sale_id','sale_number','returned_at','returned_by',
      'returned_by_name','refund_method','refund_total','credit_reduction','payout_amount',
      'rounding_refunded','reason'])),
    (SELECT count(*) FROM _chv_rlist_items WHERE src = 'mgr' AND NOT (item ? 'loss_amount')),
    CASE WHEN ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'rget_c1_c2') ?& ARRAY[
      'return_id','return_number','sale_id','sale_number','returned_at','returned_by',
      'returned_by_name','customer_id','reason','refund_method','refund_total',
      'credit_reduction','payout_amount','rounding_refunded','is_full_return','items']) THEN 0 ELSE 1 END,
    pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'rget_c1_c2')),
    ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'rget_owner_owner') ? 'loss_amount'),
    ((SELECT value::JSONB #> '{data,items,0}' FROM _chv_values WHERE key = 'rget_owner_owner') ?& ARRAY['loss_amount','allocations']),
    CASE WHEN ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'vget_c1_today') ?& ARRAY[
      'void_id','void_number','sale_id','sale_number','sold_at','voided_at','voided_by',
      'voided_by_name','reason','total_final','cash_refund','non_cash_refund',
      'non_cash_refund_qris','non_cash_refund_transfer','credit_cancelled',
      'cash_session_id','has_approval']) THEN 0 ELSE 1 END,
    CASE WHEN ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'vget_owner_old') ?& ARRAY[
      'void_id','void_number','sale_id','sale_number','sold_at','voided_at','voided_by',
      'voided_by_name','reason','total_final','cash_refund','non_cash_refund',
      'non_cash_refund_qris','non_cash_refund_transfer','credit_cancelled',
      'cash_session_id','has_approval']) THEN 0 ELSE 1 END,
    (SELECT count(*) FROM _chv_vlist_items WHERE src = 'c1' AND NOT (item ?& ARRAY[
      'void_id','void_number','sale_id','sale_number','voided_at','voided_by','voided_by_name',
      'reason','total_final','cash_refund','non_cash_refund','non_cash_refund_qris',
      'non_cash_refund_transfer','credit_cancelled','cash_session_id','has_approval'])),
    (SELECT count(*) FROM _chv_vlist_items WHERE src = 'mgr' AND NOT (item ?& ARRAY[
      'void_id','void_number','sale_id','sale_number','voided_at','voided_by','voided_by_name',
      'reason','total_final','cash_refund','non_cash_refund','non_cash_refund_qris',
      'non_cash_refund_transfer','credit_cancelled','cash_session_id','has_approval']))),
  (SELECT count(*) FROM _chv_rlist_items WHERE src = 'c1') > 0
  AND (SELECT count(*) FROM _chv_rlist_items WHERE src = 'c1' AND NOT (item ?& ARRAY[
    'return_id','return_number','sale_id','sale_number','returned_at','returned_by',
    'returned_by_name','refund_method','refund_total','credit_reduction','payout_amount',
    'rounding_refunded','reason'])) = 0
  AND (SELECT count(*) FROM _chv_rlist_items WHERE src = 'mgr'
    AND NOT (item ? 'loss_amount')) = 0
  AND ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'rget_c1_c2') ?& ARRAY[
    'return_id','return_number','sale_id','sale_number','returned_at','returned_by',
    'returned_by_name','customer_id','reason','refund_method','refund_total',
    'credit_reduction','payout_amount','rounding_refunded','is_full_return','items'])
  AND pg_temp.chv_cost_keys((SELECT value::JSONB FROM _chv_values WHERE key = 'rget_c1_c2')) = 0
  AND NOT ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'rget_c1_c2') ? 'loss_amount')
  AND ((SELECT value::JSONB #> '{data,items,0}' FROM _chv_values WHERE key = 'rget_c1_c2') ?& ARRAY[
    'sale_item_id','product_id','product_name','quantity','condition','refund_amount'])
  AND NOT ((SELECT value::JSONB #> '{data,items,0}' FROM _chv_values WHERE key = 'rget_c1_c2') ?| ARRAY[
    'loss_amount','allocations','unit_cost'])
  AND ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'rget_owner_owner') ? 'loss_amount')
  AND ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'rget_owner_owner') ?& ARRAY[
    'return_id','return_number','sale_id','sale_number','returned_at','returned_by',
    'returned_by_name','customer_id','reason','refund_method','refund_total',
    'credit_reduction','payout_amount','rounding_refunded','is_full_return','items'])
  AND ((SELECT value::JSONB #> '{data,items,0}' FROM _chv_values WHERE key = 'rget_owner_owner') ?& ARRAY[
    'loss_amount','allocations'])
  AND ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'vget_c1_today') ?& ARRAY[
    'void_id','void_number','sale_id','sale_number','sold_at','voided_at','voided_by',
    'voided_by_name','reason','total_final','cash_refund','non_cash_refund',
    'non_cash_refund_qris','non_cash_refund_transfer','credit_cancelled',
    'cash_session_id','has_approval'])
  AND ((SELECT value::JSONB -> 'data' FROM _chv_values WHERE key = 'vget_owner_old') ?& ARRAY[
    'void_id','void_number','sale_id','sale_number','sold_at','voided_at','voided_by',
    'voided_by_name','reason','total_final','cash_refund','non_cash_refund',
    'non_cash_refund_qris','non_cash_refund_transfer','credit_cancelled',
    'cash_session_id','has_approval'])
  AND (SELECT count(*) FROM _chv_vlist_items WHERE src = 'c1') > 0
  AND (SELECT count(*) FROM _chv_vlist_items WHERE src = 'c1' AND NOT (item ?& ARRAY[
    'void_id','void_number','sale_id','sale_number','voided_at','voided_by','voided_by_name',
    'reason','total_final','cash_refund','non_cash_refund','non_cash_refund_qris',
    'non_cash_refund_transfer','credit_cancelled','cash_session_id','has_approval'])) = 0
  AND (SELECT count(*) FROM _chv_vlist_items WHERE src = 'mgr' AND NOT (item ?& ARRAY[
    'void_id','void_number','sale_id','sale_number','voided_at','voided_by','voided_by_name',
    'reason','total_final','cash_refund','non_cash_refund','non_cash_refund_qris',
    'non_cash_refund_transfer','credit_cancelled','cash_session_id','has_approval'])) = 0);

-- ---------------------------------------------------------------------------
-- 14. (g) Retur & pembatalan list/get terlihat semua penjual dalam 7 hari.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(21, '(g) sale_return_list CASHIER1 memuat retur CASHIER2, OWNER, sendiri; retur >7 hari tidak ada',
  'ok; ret_c2, ret_owner, ret_c1 ada; ret_old tidak ada; total>=3',
  format('ok=%s total=%s ret_c2=%s ret_owner=%s ret_c1=%s ret_old=%s total_old=%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'rlist_c1'),
    (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'rlist_c1'),
    EXISTS (SELECT 1 FROM _chv_rlist_items WHERE src = 'c1' AND item ->> 'return_id' = (SELECT value FROM _chv_values WHERE key = 'ret_c2')),
    EXISTS (SELECT 1 FROM _chv_rlist_items WHERE src = 'c1' AND item ->> 'return_id' = (SELECT value FROM _chv_values WHERE key = 'ret_owner')),
    EXISTS (SELECT 1 FROM _chv_rlist_items WHERE src = 'c1' AND item ->> 'return_id' = (SELECT value FROM _chv_values WHERE key = 'ret_c1')),
    EXISTS (SELECT 1 FROM _chv_rlist_items WHERE src = 'c1' AND item ->> 'return_id' = (SELECT value FROM _chv_values WHERE key = 'ret_old')),
    (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'rlist_c1_old')),
  (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'rlist_c1') = 'true'
  AND (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'rlist_c1')::INT >= 3
  AND EXISTS (SELECT 1 FROM _chv_rlist_items WHERE src = 'c1' AND item ->> 'return_id' = (SELECT value FROM _chv_values WHERE key = 'ret_c2'))
  AND EXISTS (SELECT 1 FROM _chv_rlist_items WHERE src = 'c1' AND item ->> 'return_id' = (SELECT value FROM _chv_values WHERE key = 'ret_owner'))
  AND EXISTS (SELECT 1 FROM _chv_rlist_items WHERE src = 'c1' AND item ->> 'return_id' = (SELECT value FROM _chv_values WHERE key = 'ret_c1'))
  AND NOT EXISTS (SELECT 1 FROM _chv_rlist_items WHERE src = 'c1' AND item ->> 'return_id' = (SELECT value FROM _chv_values WHERE key = 'ret_old'))
  AND (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'rlist_c1_old')::INT = 0);

SELECT pg_temp.catat(22, '(g) sale_return_get CASHIER1 retur penjual lain (CASHIER2, OWNER) & sendiri ok; retur >7 hari AUTH2',
  'ret_c2 ok; ret_owner ok; ret_c1 ok; ret_old AUTH2',
  format('c2=%s owner=%s c1=%s old=%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'rget_c1_c2'),
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'rget_c1_owner'),
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'rget_c1_c1'),
    (SELECT value::JSONB #>> '{code}' FROM _chv_values WHERE key = 'rget_c1_old')),
  (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'rget_c1_c2') = 'true'
  AND (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'rget_c1_owner') = 'true'
  AND (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'rget_c1_c1') = 'true'
  AND pg_temp.chv_deny((SELECT value::JSONB FROM _chv_values WHERE key = 'rget_c1_old'), 'AUTH2'));

SELECT pg_temp.catat(23, '(g) OWNER tetap lihat retur lama; filter tanggal daftar retur tetap returned_at (ret_old ikut hari ini)',
  'get_old ok & sale cocok; list_old total=1; list hari ini memuat ret_old, ret_c2, ret_owner, ret_c1',
  format('ok=%s sale=%s list_old=%s today=%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'rget_owner_old'),
    (SELECT value::JSONB #>> '{data,sale_id}' FROM _chv_values WHERE key = 'rget_owner_old'),
    (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'rlist_owner_sale_old'),
    (SELECT count(*) FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'rlist_owner_today')) e
      WHERE e ->> 'return_id' IN (
        SELECT value FROM _chv_values WHERE key IN ('ret_old','ret_c2','ret_owner','ret_c1')))),
  (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'rget_owner_old') = 'true'
  AND (SELECT value::JSONB #>> '{data,sale_id}' FROM _chv_values WHERE key = 'rget_owner_old')
      = (SELECT value FROM _chv_values WHERE key = 's_c1_old_ret')
  AND (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'rlist_owner_sale_old')::INT = 1
  AND (SELECT count(*) FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'rlist_owner_today')) e
    WHERE e ->> 'return_id' IN (
      SELECT value FROM _chv_values WHERE key IN ('ret_old','ret_c2','ret_owner','ret_c1'))) = 4);

SELECT pg_temp.catat(24, '(g) sale_void_list CASHIER1 memuat void penjualan CASHIER2 & sendiri; void >7 hari tidak ada',
  'ok; void_today, void_c1 ada; void_old tidak ada; total>=2; total_old=0',
  format('ok=%s total=%s today=%s c1=%s old=%s total_old=%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'vlist_c1'),
    (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'vlist_c1'),
    EXISTS (SELECT 1 FROM _chv_vlist_items WHERE src = 'c1' AND item ->> 'void_id' = (SELECT value FROM _chv_values WHERE key = 'void_today')),
    EXISTS (SELECT 1 FROM _chv_vlist_items WHERE src = 'c1' AND item ->> 'void_id' = (SELECT value FROM _chv_values WHERE key = 'void_c1')),
    EXISTS (SELECT 1 FROM _chv_vlist_items WHERE src = 'c1' AND item ->> 'void_id' = (SELECT value FROM _chv_values WHERE key = 'void_old')),
    (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'vlist_c1_old_sale')),
  (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'vlist_c1') = 'true'
  AND (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'vlist_c1')::INT >= 2
  AND EXISTS (SELECT 1 FROM _chv_vlist_items WHERE src = 'c1' AND item ->> 'void_id' = (SELECT value FROM _chv_values WHERE key = 'void_today'))
  AND EXISTS (SELECT 1 FROM _chv_vlist_items WHERE src = 'c1' AND item ->> 'void_id' = (SELECT value FROM _chv_values WHERE key = 'void_c1'))
  AND NOT EXISTS (SELECT 1 FROM _chv_vlist_items WHERE src = 'c1' AND item ->> 'void_id' = (SELECT value FROM _chv_values WHERE key = 'void_old'))
  AND (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'vlist_c1_old_sale')::INT = 0);

SELECT pg_temp.catat(25, '(g) sale_void_get CASHIER1 void penjualan CASHIER2 & sendiri ok; void >7 hari AUTH2',
  'void_today ok; void_c1 ok; void_old AUTH2',
  format('today=%s c1=%s old=%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'vget_c1_today'),
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'vget_c1_c1'),
    (SELECT value::JSONB #>> '{code}' FROM _chv_values WHERE key = 'vget_c1_old')),
  (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'vget_c1_today') = 'true'
  AND (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'vget_c1_c1') = 'true'
  AND pg_temp.chv_deny((SELECT value::JSONB FROM _chv_values WHERE key = 'vget_c1_old'), 'AUTH2'));

SELECT pg_temp.catat(26, '(g) OWNER tetap lihat void lama; filter tanggal daftar void tetap voided_at (void_old ikut hari ini)',
  'get_old ok & sale cocok; list_old total=1; list hari ini memuat void_old, void_today, void_c1',
  format('ok=%s sale=%s list_old=%s today=%s',
    (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'vget_owner_old'),
    (SELECT value::JSONB #>> '{data,sale_id}' FROM _chv_values WHERE key = 'vget_owner_old'),
    (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'vlist_owner_sale_old'),
    (SELECT count(*) FROM jsonb_array_elements(
      (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'vlist_owner_today')) e
      WHERE e ->> 'void_id' IN (
        SELECT value FROM _chv_values WHERE key IN ('void_old','void_today','void_c1')))),
  (SELECT value::JSONB ->> 'ok' FROM _chv_values WHERE key = 'vget_owner_old') = 'true'
  AND (SELECT value::JSONB #>> '{data,sale_id}' FROM _chv_values WHERE key = 'vget_owner_old')
      = (SELECT value FROM _chv_values WHERE key = 's_c1_old_void')
  AND (SELECT value::JSONB #>> '{data,total}' FROM _chv_values WHERE key = 'vlist_owner_sale_old')::INT = 1
  AND (SELECT count(*) FROM jsonb_array_elements(
    (SELECT value::JSONB -> 'data' -> 'items' FROM _chv_values WHERE key = 'vlist_owner_today')) e
    WHERE e ->> 'void_id' IN (
      SELECT value FROM _chv_values WHERE key IN ('void_old','void_today','void_c1'))) = 3);

-- ---------------------------------------------------------------------------
-- 15. Baseline data lama utuh.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(27, 'Baseline data lama utuh: sales +10, sale_items +10, returns +4, voids +3',
  format('sales=%s(+%s) items=%s(+%s) returns=%s(+%s) voids=%s(+%s)',
    pg_temp.chv_sale_count(),
    pg_temp.chv_sale_count() - (SELECT value::INT FROM _chv_values WHERE key = 'base_sales'),
    pg_temp.chv_sale_item_count(),
    pg_temp.chv_sale_item_count() - (SELECT value::INT FROM _chv_values WHERE key = 'base_sale_items'),
    pg_temp.chv_return_count(),
    pg_temp.chv_return_count() - (SELECT value::INT FROM _chv_values WHERE key = 'base_returns'),
    pg_temp.chv_void_count(),
    pg_temp.chv_void_count() - (SELECT value::INT FROM _chv_values WHERE key = 'base_voids')),
  pg_temp.chv_sale_count() = (SELECT value::INT FROM _chv_values WHERE key = 'base_sales') + 10
  AND pg_temp.chv_sale_item_count() = (SELECT value::INT FROM _chv_values WHERE key = 'base_sale_items') + 10
  AND pg_temp.chv_return_count() = (SELECT value::INT FROM _chv_values WHERE key = 'base_returns') + 4
  AND pg_temp.chv_void_count() = (SELECT value::INT FROM _chv_values WHERE key = 'base_voids') + 3);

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
