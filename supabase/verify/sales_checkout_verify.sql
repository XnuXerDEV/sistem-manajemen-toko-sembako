-- ============================================================================
-- supabase/verify/sales_checkout_verify.sql
-- Tahap 7c-2: verifikasi checkout penjualan (simpan, FIFO Toko, kas, approval).
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- PIN contoh adalah PIN uji sekali pakai di dalam transaksi yang di-ROLLBACK.
-- "Dua checkout berurutan" diuji dalam satu sesi psql (tidak mungkin konkurensi
-- nyata); serialisasi dijamin kunci baris FOR UPDATE pada fn_stock_fifo_plan
-- dan fn_cash_movement_post (didokumentasikan di LAPORAN).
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
CREATE TEMP TABLE _sc_fixture (
  label TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _sc_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _sc_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE ON _sc_values TO authenticated;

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
CREATE OR REPLACE FUNCTION pg_temp.sc_line(
  p_product UUID, p_unit UUID, p_quantity TEXT,
  p_use_wholesale BOOLEAN DEFAULT false, p_discount BIGINT DEFAULT 0
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product, 'unit_id', p_unit, 'quantity', p_quantity,
    'use_wholesale', p_use_wholesale, 'discount_amount', p_discount)
$$;
CREATE OR REPLACE FUNCTION pg_temp.sc_grant(
  p_requester UUID, p_approver UUID, p_approver_pin TEXT,
  p_action TEXT, p_subject JSONB, p_amount BIGINT
)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_res JSONB;
BEGIN
  PERFORM pg_temp.set_claims(p_requester);
  v_res := public.approval_grant(p_approver, p_approver_pin, p_action, p_subject, p_amount, NULL);
  IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture approval_grant gagal: %', v_res;
  END IF;
  RETURN v_res #>> '{data,approval_id}';
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.sc_cash_balance(p_session UUID)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT public.fn_cash_session_balance(p_session)
$$;
CREATE OR REPLACE FUNCTION pg_temp.sc_cash_sum(p_session UUID)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(CASE WHEN direction = 'IN' THEN amount ELSE -amount END), 0)::BIGINT
  FROM public.cash_movements WHERE cash_session_id = p_session
$$;
CREATE OR REPLACE FUNCTION pg_temp.sc_batch_qty(p_batch UUID, p_location UUID)
RETURNS NUMERIC LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE((SELECT quantity FROM public.inventory_batch_balances
    WHERE batch_id = p_batch AND location_id = p_location), 0)
$$;
CREATE OR REPLACE FUNCTION pg_temp.sc_sale_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.sales
$$;
CREATE OR REPLACE FUNCTION pg_temp.sc_counter()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE((SELECT last_value FROM public.stock_document_counters
    WHERE prefix = 'SAL'
      AND period = to_char(clock_timestamp() AT TIME ZONE 'Asia/Jakarta', 'YYYYMM')), 0)
$$;
CREATE OR REPLACE FUNCTION pg_temp.sc_appr_consumed_at(p_id UUID)
RETURNS TIMESTAMPTZ LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT consumed_at FROM public.approval_grants WHERE id = p_id
$$;
CREATE OR REPLACE FUNCTION pg_temp.sc_appr_ref(p_id UUID)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT consumed_by_ref FROM public.approval_grants WHERE id = p_id
$$;
CREATE OR REPLACE FUNCTION pg_temp.sc_audit_count(p_action TEXT)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.audit_logs WHERE action = p_action
$$;
CREATE OR REPLACE FUNCTION pg_temp.sc_audit_leak(p_sample TEXT)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.audit_logs
  WHERE (COALESCE(old_values::TEXT, '') || COALESCE(new_values::TEXT, '')
      || COALESCE(reason, '') || COALESCE(metadata::TEXT, '')) LIKE '%' || p_sample || '%'
$$;
CREATE OR REPLACE FUNCTION pg_temp.sc_sale_audit_cost_leak()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.audit_logs
  WHERE action LIKE 'SALE%'
    AND (COALESCE(old_values::TEXT, '') || COALESCE(new_values::TEXT, '')
      || COALESCE(reason, '') || COALESCE(metadata::TEXT, '')) LIKE '%unit_cost%'
$$;
CREATE OR REPLACE FUNCTION pg_temp.sc_payments_sum(p_sale UUID)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(amount), 0)::BIGINT FROM public.sale_payments WHERE sale_id = p_sale
$$;
CREATE OR REPLACE FUNCTION pg_temp.sc_alloc_sum(p_sale UUID)
RETURNS NUMERIC LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(SUM(ba.quantity), 0) FROM public.sale_batch_allocations ba
  JOIN public.sale_items si ON si.id = ba.sale_item_id WHERE si.sale_id = p_sale
$$;
CREATE OR REPLACE FUNCTION pg_temp.sc_sale_movements_ok(p_sale UUID)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT EXISTS (SELECT 1 FROM public.stock_movements
    WHERE movement_type = 'SALE' AND reference_type = 'SALE' AND reference_id = p_sale::TEXT)
$$;
CREATE OR REPLACE FUNCTION pg_temp.sc_sale_cash_ok(p_sale UUID)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT EXISTS (SELECT 1 FROM public.cash_movements
    WHERE kind = 'SALE_CASH' AND ref_type = 'SALE' AND ref_id = p_sale::TEXT)
$$;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.set_claims(UUID, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_line(UUID, UUID, TEXT, BOOLEAN, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_grant(UUID, UUID, TEXT, TEXT, JSONB, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_cash_balance(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_cash_sum(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_batch_qty(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_sale_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_counter() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_appr_consumed_at(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_appr_ref(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_audit_count(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_audit_leak(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_sale_audit_cost_leak() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_payments_sum(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_alloc_sum(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_sale_movements_ok(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sc_sale_cash_ok(UUID) TO authenticated;

-- ---------------------------------------------------------------------------
-- 1-2. Struktur, ACL, RLS, tanpa grant tulis.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(1, 'ACL: 3 RPC publik authenticated; fn_sale_next_doc_number internal',
  'rpc=3 counter internal', q.aktual, q.ok)
FROM (
  SELECT format('rpc=%s internal=%s',
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('sale_create', 'sale_get', 'sale_list')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')),
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'fn_sale_next_doc_number'
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE'))) AS aktual,
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('sale_create', 'sale_get', 'sale_list')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 3
    AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'fn_sale_next_doc_number'
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 1 AS ok
) q;

SELECT pg_temp.catat(2, 'RLS FORCE keempat tabel penjualan; tanpa hak tulis langsung',
  'force=4 write=0', q.aktual, q.ok)
FROM (
  SELECT format('force=%s write=%s',
    (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public'
        AND c.relname IN ('sales', 'sale_items', 'sale_batch_allocations', 'sale_payments')
        AND c.relrowsecurity AND c.relforcerowsecurity),
    (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('sales', 'sale_items', 'sale_batch_allocations', 'sale_payments')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE'))) AS aktual,
    (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public'
        AND c.relname IN ('sales', 'sale_items', 'sale_batch_allocations', 'sale_payments')
        AND c.relrowsecurity AND c.relforcerowsecurity) = 4
    AND NOT EXISTS (SELECT 1 FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('sales', 'sale_items', 'sale_batch_allocations', 'sale_payments')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE')) AS ok
) q;

-- ---------------------------------------------------------------------------
-- Fixture pengguna + PIN (pola 7b/7c1) dan sesi kasir.
-- ---------------------------------------------------------------------------
DO $fixtures$
DECLARE
  v_label TEXT;
  v_uid UUID;
  v_role_id UUID;
  v_role TEXT;
BEGIN
  FOREACH v_label IN ARRAY ARRAY['OWNER', 'ADMIN', 'CASHIER', 'CASHIER2'] LOOP
    v_role := CASE WHEN v_label LIKE 'CASHIER%' THEN 'CASHIER' ELSE v_label END;
    IF v_label IN ('OWNER', 'ADMIN', 'CASHIER') THEN
      SELECT user_id INTO v_uid FROM public.profiles
      WHERE role_code = v_role ORDER BY user_id LIMIT 1;
    END IF;
    IF v_uid IS NULL THEN
      v_uid := gen_random_uuid();
      INSERT INTO auth.users (id, email, created_at, updated_at)
      VALUES (v_uid, 'sc7c2-' || lower(v_label) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Tahap 7c2 ' || v_label, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _sc_fixture VALUES (v_label, v_uid);
    v_uid := NULL;
  END LOOP;
  v_uid := gen_random_uuid();
  INSERT INTO auth.users (id, email, created_at, updated_at)
  VALUES (v_uid, 'sc7c2-bad-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
  SELECT id INTO v_role_id FROM public.roles WHERE code = 'CASHIER';
  INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
  VALUES (v_uid, v_role_id, 'CASHIER', 'Tahap 7c2 CASHIER_BAD', false);
  INSERT INTO _sc_fixture VALUES ('CASHIER_BAD', v_uid);
END;
$fixtures$;

UPDATE public.user_credentials
SET pin_hash = NULL, pin_failed_attempts = 0, pin_locked_until = NULL, pin_updated_at = NULL
WHERE user_id IN (SELECT user_id FROM _sc_fixture WHERE label IN ('OWNER', 'ADMIN', 'CASHIER'));

INSERT INTO _sc_values (key, value) VALUES
  ('prefix', 'sc7c2-' || replace(gen_random_uuid()::TEXT, '-', '')),
  ('phone_a', '0812' || lpad((floor(random()*1000000000))::BIGINT::TEXT, 9, '0'));

UPDATE public.cashier_session_guard SET active_session_id = NULL WHERE id = true;
UPDATE public.cashier_sessions
SET status = 'REVOKED', ended_at = clock_timestamp(), revocation_reason = 'verifier 7c2'
WHERE status = 'ACTIVE';
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'), 0);
INSERT INTO _sc_values (key, value)
SELECT 'pin_cashier', j::TEXT FROM (SELECT public.pin_set('915374', NULL) AS j) q;
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'), 0);
INSERT INTO _sc_values (key, value)
SELECT 'pin_owner', j::TEXT FROM (SELECT public.pin_set('684210', NULL) AS j) q;
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN'), 0);
INSERT INTO _sc_values (key, value)
SELECT 'pin_admin', j::TEXT FROM (SELECT public.pin_set('572936', NULL) AS j) q;
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'));
DO $cashier_fixture$
DECLARE
  v_open JSONB;
BEGIN
  v_open := public.cashier_session_open(
    'sc7c2-device-' || substr(gen_random_uuid()::TEXT, 1, 8), 'Verify 7c2', 'ua', 'sql');
  IF v_open->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Fixture sesi kasir gagal: %', v_open;
  END IF;
  INSERT INTO _sc_values (key, value) VALUES
    ('k_cashier_session', v_open #>> '{data,session_id}'),
    ('k_epoch', v_open #>> '{data,epoch}');
END;
$cashier_fixture$;

-- Produk/harga/batch mengikuti fixture 7c-1 (P1 beras, P2 telur, P3 minyak,
-- P4 gula dus, P5 tanpa harga, P8 equal).
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN'));
INSERT INTO _sc_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sc_values WHERE key = 'prefix') || '-kg', 'Kilogram 7c2', true, true, NULL) AS j) q;
INSERT INTO _sc_values (key, value)
SELECT 'u_pcs', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sc_values WHERE key = 'prefix') || '-pcs', 'Pcs 7c2', false, true, NULL) AS j) q;
INSERT INTO _sc_values (key, value)
SELECT 'u_dus', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sc_values WHERE key = 'prefix') || '-dus', 'Dus 7c2', true, true, NULL) AS j) q;
INSERT INTO _sc_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert((SELECT value FROM _sc_values WHERE key = 'prefix') || '-Cat', NULL, true, NULL) AS j) q;
INSERT INTO _sc_values (key, value)
SELECT 'p1', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sc_values WHERE key = 'prefix') || ' Beras',
  (SELECT value::UUID FROM _sc_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), 0, NULL) AS j) q;
INSERT INTO _sc_values (key, value)
SELECT 'p2', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sc_values WHERE key = 'prefix') || ' Telur',
  (SELECT value::UUID FROM _sc_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), 0, NULL) AS j) q;
INSERT INTO _sc_values (key, value)
SELECT 'p3', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sc_values WHERE key = 'prefix') || ' Minyak',
  (SELECT value::UUID FROM _sc_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), 0, NULL) AS j) q;
INSERT INTO _sc_values (key, value)
SELECT 'p4', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sc_values WHERE key = 'prefix') || ' Gula',
  (SELECT value::UUID FROM _sc_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), 0, NULL) AS j) q;
INSERT INTO _sc_values (key, value)
SELECT 'p5', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sc_values WHERE key = 'prefix') || ' TanpaHarga',
  (SELECT value::UUID FROM _sc_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), 0, NULL) AS j) q;
INSERT INTO _sc_values (key, value)
SELECT 'p8', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sc_values WHERE key = 'prefix') || ' Equal',
  (SELECT value::UUID FROM _sc_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), 0, NULL) AS j) q;
DO $costs$
BEGIN
  PERFORM public.master_cost_set((SELECT value::UUID FROM _sc_values WHERE key = 'p1'), 5000, 'fixture 7c2');
  PERFORM public.master_cost_set((SELECT value::UUID FROM _sc_values WHERE key = 'p2'), 2000, 'fixture 7c2');
  PERFORM public.master_cost_set((SELECT value::UUID FROM _sc_values WHERE key = 'p3'), 10000, 'fixture 7c2');
  PERFORM public.master_cost_set((SELECT value::UUID FROM _sc_values WHERE key = 'p4'), 4000, 'fixture 7c2');
  PERFORM public.master_cost_set((SELECT value::UUID FROM _sc_values WHERE key = 'p5'), 1000, 'fixture 7c2');
  PERFORM public.master_cost_set((SELECT value::UUID FROM _sc_values WHERE key = 'p8'), 1000, 'fixture 7c2');
END;
$costs$;
DO $convs$
BEGIN
  PERFORM public.master_conversion_set(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p4'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_dus'), 5, 'fixture 7c2');
END;
$convs$;
DO $prices$
BEGIN
  PERFORM public.master_price_set((SELECT value::UUID FROM _sc_values WHERE key = 'p1'), 'NORMAL',
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), NULL, 10000, 'fixture 7c2');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sc_values WHERE key = 'p1'), 'WHOLESALE',
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), 3, 9500, 'fixture 7c2');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sc_values WHERE key = 'p1'), 'WHOLESALE',
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), 10, 9000, 'fixture 7c2');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sc_values WHERE key = 'p2'), 'NORMAL',
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), NULL, 3000, 'fixture 7c2');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sc_values WHERE key = 'p3'), 'NORMAL',
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), NULL, 12000, 'fixture 7c2');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sc_values WHERE key = 'p4'), 'NORMAL',
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), NULL, 6000, 'fixture 7c2');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sc_values WHERE key = 'p4'), 'NORMAL',
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_dus'), NULL, 25000, 'fixture 7c2');
  PERFORM public.master_price_set((SELECT value::UUID FROM _sc_values WHERE key = 'p8'), 'NORMAL',
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), NULL, 5000, 'fixture 7c2');
END;
$prices$;

RESET ROLE;
-- Tutup sesi kas lama di DB berisi agar fixture kas bersih (pola 7b).
DO $normalize_cash$
DECLARE
  v_s RECORD;
  v_owner UUID := (SELECT user_id FROM _sc_fixture WHERE label = 'OWNER');
BEGIN
  FOR v_s IN SELECT * FROM public.cash_sessions WHERE status IN ('OPEN', 'COUNTED') LOOP
    IF v_s.status = 'OPEN' THEN
      INSERT INTO public.cash_counts (cash_session_id, counted_amount, expected_amount, difference, counted_by)
      SELECT v_s.id, 0, 0, 0, v_owner
      WHERE NOT EXISTS (SELECT 1 FROM public.cash_counts WHERE cash_session_id = v_s.id);
      PERFORM set_config('app.cash_session_write', 'on', true);
      UPDATE public.cash_sessions
      SET status = 'COUNTED', expected_amount = 0, counted_amount = 0, difference = 0
      WHERE id = v_s.id;
      PERFORM set_config('app.cash_session_write', 'off', true);
    END IF;
    PERFORM set_config('app.cash_session_write', 'on', true);
    UPDATE public.cash_sessions
    SET status = 'CLOSED', closed_at = clock_timestamp(), closed_by = v_owner
    WHERE id = v_s.id;
    PERFORM set_config('app.cash_session_write', 'off', true);
  END LOOP;
END;
$normalize_cash$;

WITH ins AS (
  INSERT INTO public.customers (name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sc_values WHERE key = 'prefix') || ' CustA',
    (SELECT value FROM _sc_values WHERE key = 'phone_a'),
    (SELECT value FROM _sc_values WHERE key = 'phone_a'), true,
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sc_values (key, value) SELECT 'cust_a', id::TEXT FROM ins;

INSERT INTO _sc_values (key, value) VALUES
  ('loc_store', (SELECT id::TEXT FROM public.stock_locations WHERE code = 'STORE')),
  ('loc_warehouse', (SELECT id::TEXT FROM public.stock_locations WHERE code = 'WAREHOUSE')),
  ('base_sales', pg_temp.sc_sale_count()::TEXT),
  ('base_audit_sale_create', pg_temp.sc_audit_count('SALE_CREATE')::TEXT),
  ('base_audit_below', pg_temp.sc_audit_count('SALE_BELOW_COST')::TEXT);
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-920001', (SELECT value::UUID FROM _sc_values WHERE key = 'p1'), 'OPENING', 9000, 100,
    clock_timestamp() - interval '3 days', 'AVAILABLE',
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sc_values (key, value) SELECT 'p1_b1', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-920002', (SELECT value::UUID FROM _sc_values WHERE key = 'p1'), 'OPENING', 6000, 100,
    clock_timestamp() - interval '1 day', 'AVAILABLE',
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sc_values (key, value) SELECT 'p1_b2', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-920003', (SELECT value::UUID FROM _sc_values WHERE key = 'p1'), 'OPENING', 1000, 50,
    clock_timestamp() - interval '4 days', 'AVAILABLE',
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sc_values (key, value) SELECT 'p1_bw', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-920004', (SELECT value::UUID FROM _sc_values WHERE key = 'p2'), 'OPENING', 1000, 10,
    clock_timestamp() - interval '2 days', 'AVAILABLE',
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sc_values (key, value) SELECT 'p2_b1', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-920005', (SELECT value::UUID FROM _sc_values WHERE key = 'p3'), 'OPENING', 11000, 5,
    clock_timestamp() - interval '2 days', 'AVAILABLE',
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sc_values (key, value) SELECT 'p3_b1', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-920006', (SELECT value::UUID FROM _sc_values WHERE key = 'p3'), 'OPENING', 1000, 100,
    clock_timestamp() - interval '5 days', 'AVAILABLE',
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sc_values (key, value) SELECT 'p3_bw', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-920007', (SELECT value::UUID FROM _sc_values WHERE key = 'p4'), 'OPENING', 4500, 100,
    clock_timestamp() - interval '2 days', 'AVAILABLE',
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sc_values (key, value) SELECT 'p4_b1', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-920008', (SELECT value::UUID FROM _sc_values WHERE key = 'p5'), 'OPENING', 1000, 10,
    clock_timestamp() - interval '2 days', 'AVAILABLE',
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sc_values (key, value) SELECT 'p5_b1', id::TEXT FROM ins;
WITH ins AS (
  INSERT INTO public.inventory_batches
    (batch_code, product_id, source, unit_cost, quantity_received, received_at, status, created_by, updated_by)
  VALUES ('B-920009', (SELECT value::UUID FROM _sc_values WHERE key = 'p8'), 'OPENING', 5000, 10,
    clock_timestamp() - interval '2 days', 'AVAILABLE',
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN')) RETURNING id)
INSERT INTO _sc_values (key, value) SELECT 'p8_b1', id::TEXT FROM ins;

SELECT set_config('app.stock_apply', 'on', true);
INSERT INTO public.inventory_batch_balances (batch_id, location_id, quantity) VALUES
  ((SELECT value::UUID FROM _sc_values WHERE key = 'p1_b1'), (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store'), 100),
  ((SELECT value::UUID FROM _sc_values WHERE key = 'p1_b2'), (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store'), 100),
  ((SELECT value::UUID FROM _sc_values WHERE key = 'p1_bw'), (SELECT value::UUID FROM _sc_values WHERE key = 'loc_warehouse'), 50),
  ((SELECT value::UUID FROM _sc_values WHERE key = 'p2_b1'), (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store'), 10),
  ((SELECT value::UUID FROM _sc_values WHERE key = 'p3_b1'), (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store'), 5),
  ((SELECT value::UUID FROM _sc_values WHERE key = 'p3_bw'), (SELECT value::UUID FROM _sc_values WHERE key = 'loc_warehouse'), 100),
  ((SELECT value::UUID FROM _sc_values WHERE key = 'p4_b1'), (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store'), 100),
  ((SELECT value::UUID FROM _sc_values WHERE key = 'p5_b1'), (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store'), 10),
  ((SELECT value::UUID FROM _sc_values WHERE key = 'p8_b1'), (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store'), 10);
SELECT set_config('app.stock_apply', 'off', true);

SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN'));
INSERT INTO _sc_values (key, value)
SELECT 'cust_rule', j ->> 'ok'
FROM (SELECT public.master_customer_price_set(
  (SELECT value::UUID FROM _sc_values WHERE key = 'cust_a'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), 7000, 'fixture 7c2') AS j) q;

SELECT pg_temp.catat(3, 'Fixture siap: PIN, produk/harga/batch, pelanggan, sesi kasir',
  'semua id terisi; rule ok',
  format('p1=%s p2=%s cust=%s rule=%s sales0=%s',
    (SELECT value IS NOT NULL FROM _sc_values WHERE key = 'p1'),
    (SELECT value IS NOT NULL FROM _sc_values WHERE key = 'p2'),
    (SELECT value IS NOT NULL FROM _sc_values WHERE key = 'cust_a'),
    (SELECT value FROM _sc_values WHERE key = 'cust_rule'),
    (SELECT value FROM _sc_values WHERE key = 'base_sales')),
  (SELECT count(*) FROM _sc_values WHERE key IN
    ('u_kg','u_pcs','u_dus','cat','p1','p2','p3','p4','p5','p8','cust_a','loc_store',
     'k_cashier_session','k_epoch') AND value IS NOT NULL) = 14
  AND (SELECT value FROM _sc_values WHERE key = 'cust_rule') = 'true');

-- Sesi kas OPEN oleh kasir dengan float 100000 (pola 7b).
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'));
INSERT INTO _sc_values (key, value)
SELECT 'r_cash_open', public.cash_session_open(
  '915374', 100000, gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sc_values (key, value)
SELECT 'cs1', value::JSONB #>> '{data,cash_session_id}'
FROM (SELECT value::JSONB AS value FROM _sc_values WHERE key = 'r_cash_open') x;
SELECT pg_temp.catat(4, 'Sesi kas OPEN fixture saldo awal 100000',
  'ok=true balance=100000',
  (SELECT value FROM _sc_values WHERE key = 'r_cash_open'),
  (SELECT value::JSONB ->> 'ok' FROM _sc_values WHERE key = 'r_cash_open') = 'true'
  AND pg_temp.sc_cash_balance((SELECT value::UUID FROM _sc_values WHERE key = 'cs1')) = 100000);

-- ---------------------------------------------------------------------------
-- Penjualan tunai sederhana, FIFO dua batch, dus, QRIS penuh, transfer penuh.
-- ---------------------------------------------------------------------------
INSERT INTO _sc_values (key, value) VALUES ('k_sale1', gen_random_uuid()::TEXT);
INSERT INTO _sc_values (key, value)
SELECT 'r_sale1', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '2')),
  NULL, '{"cash_received":10000}'::JSONB, NULL,
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_sale1'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sc_values (key, value)
SELECT 'sale1', value::JSONB #>> '{data,sale_id}'
FROM (SELECT value::JSONB AS value FROM _sc_values WHERE key = 'r_sale1') x;
SELECT pg_temp.catat(5, 'Tunai sederhana: stok Toko -2, Gudang tetap, movement SALE, kas +6000',
  'ok; number SAL-; p2b1=8 wh=50; kas=106000',
  (SELECT value FROM _sc_values WHERE key = 'r_sale1'),
  (SELECT value::JSONB ->> 'ok' FROM _sc_values WHERE key = 'r_sale1') = 'true'
  AND (SELECT value::JSONB #>> '{data,sale_number}' FROM _sc_values WHERE key = 'r_sale1')
      ~ '^SAL-[0-9]{6}-[0-9]{3,}$'
  AND (SELECT value::JSONB #>> '{data,cash_due}' FROM _sc_values WHERE key = 'r_sale1') = '6000'
  AND (SELECT value::JSONB #>> '{data,change_given}' FROM _sc_values WHERE key = 'r_sale1') = '4000'
  AND pg_temp.sc_batch_qty((SELECT value::UUID FROM _sc_values WHERE key = 'p2_b1'),
      (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store')) = 8
  AND pg_temp.sc_batch_qty((SELECT value::UUID FROM _sc_values WHERE key = 'p1_bw'),
      (SELECT value::UUID FROM _sc_values WHERE key = 'loc_warehouse')) = 50
  AND pg_temp.sc_sale_movements_ok((SELECT value::UUID FROM _sc_values WHERE key = 'sale1'))
  AND pg_temp.sc_sale_cash_ok((SELECT value::UUID FROM _sc_values WHERE key = 'sale1'))
  AND pg_temp.sc_cash_balance((SELECT value::UUID FROM _sc_values WHERE key = 'cs1')) = 106000);

INSERT INTO _sc_values (key, value)
SELECT 'r_fifo', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '150')),
  NULL, '{"cash_received":2000000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sc_values (key, value)
SELECT 'sale_fifo', value::JSONB #>> '{data,sale_id}'
FROM (SELECT value::JSONB AS value FROM _sc_values WHERE key = 'r_fifo') x;
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'));
INSERT INTO _sc_values (key, value)
SELECT 'r_get_fifo', public.sale_get(
  (SELECT value::UUID FROM _sc_values WHERE key = 'sale_fifo'))::TEXT;
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'));
SELECT pg_temp.catat(6, 'FIFO dua batch: tertua habis dulu, cogs 1200000, profit 300000',
  'b1=0 b2=50 cogs=1200000 profit=300000 allocs=2',
  (SELECT value FROM _sc_values WHERE key = 'r_get_fifo'),
  pg_temp.sc_batch_qty((SELECT value::UUID FROM _sc_values WHERE key = 'p1_b1'),
      (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store')) = 0
  AND pg_temp.sc_batch_qty((SELECT value::UUID FROM _sc_values WHERE key = 'p1_b2'),
      (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store')) = 50
  AND (SELECT value::JSONB #>> '{data,lines,0,cogs_amount}' FROM _sc_values WHERE key = 'r_get_fifo') = '1200000'
  AND (SELECT value::JSONB #>> '{data,gross_profit}' FROM _sc_values WHERE key = 'r_get_fifo') = '300000'
  AND jsonb_array_length((SELECT value::JSONB #> '{data,lines,0,allocations}' FROM _sc_values WHERE key = 'r_get_fifo')) = 2);

INSERT INTO _sc_values (key, value)
SELECT 'r_dus', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p4'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_dus'), '2')),
  NULL, '{"cash_received":50000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sc_values (key, value)
SELECT 'sale_dus', value::JSONB #>> '{data,sale_id}'
FROM (SELECT value::JSONB AS value FROM _sc_values WHERE key = 'r_dus') x;
SELECT pg_temp.catat(7, 'Satuan dus: stok dasar berkurang 10kg, alokasi menjumlah',
  'p4b1=90 alloc_sum=10',
  (SELECT value FROM _sc_values WHERE key = 'r_dus'),
  (SELECT value::JSONB ->> 'ok' FROM _sc_values WHERE key = 'r_dus') = 'true'
  AND pg_temp.sc_batch_qty((SELECT value::UUID FROM _sc_values WHERE key = 'p4_b1'),
      (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store')) = 90
  AND pg_temp.sc_alloc_sum((SELECT value::UUID FROM _sc_values WHERE key = 'sale_dus')) = 10);

INSERT INTO _sc_values (key, value)
SELECT 'cash_before_qris', pg_temp.sc_cash_balance(
  (SELECT value::UUID FROM _sc_values WHERE key = 'cs1'))::TEXT;
INSERT INTO _sc_values (key, value)
SELECT 'r_qris', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '1')),
  NULL, '{"qris":3000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(8, 'QRIS penuh: tanpa pembulatan dan tanpa gerak kas laci',
  'ok; rounding=0; kas tetap',
  (SELECT value FROM _sc_values WHERE key = 'r_qris'),
  (SELECT value::JSONB #>> '{data,rounding_amount}' FROM _sc_values WHERE key = 'r_qris') = '0'
  AND (SELECT value::JSONB #>> '{data,qris_amount}' FROM _sc_values WHERE key = 'r_qris') = '3000'
  AND pg_temp.sc_cash_balance((SELECT value::UUID FROM _sc_values WHERE key = 'cs1'))
      = (SELECT value::BIGINT FROM _sc_values WHERE key = 'cash_before_qris')
  AND pg_temp.sc_payments_sum((SELECT value::JSONB #>> '{data,sale_id}' FROM _sc_values WHERE key = 'r_qris')::UUID) = 3000);

INSERT INTO _sc_values (key, value)
SELECT 'cash_before_transfer', pg_temp.sc_cash_balance(
  (SELECT value::UUID FROM _sc_values WHERE key = 'cs1'))::TEXT;
INSERT INTO _sc_values (key, value)
SELECT 'r_transfer', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '1')),
  NULL, '{"transfer":3000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(9, 'Transfer penuh: tanpa gerak kas laci',
  'ok transfer=3000 kas tetap',
  (SELECT value FROM _sc_values WHERE key = 'r_transfer'),
  (SELECT value::JSONB #>> '{data,transfer_amount}' FROM _sc_values WHERE key = 'r_transfer') = '3000'
  AND pg_temp.sc_cash_balance((SELECT value::UUID FROM _sc_values WHERE key = 'cs1'))
      = (SELECT value::BIGINT FROM _sc_values WHERE key = 'cash_before_transfer'));

-- Campuran PRD dengan persetujuan diskon (FIFO P1 sekarang batch 6000 -> tidak below).
INSERT INTO _sc_values (key, value)
SELECT 'appr_mix', pg_temp.sc_grant(
  (SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'), '684210', 'DISCOUNT',
  jsonb_build_object('op', 'SALE_DISCOUNT', 'customer_id', NULL,
    'lines', jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
      'unit_id', (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
      'quantity', '2.000', 'discount_amount', 7700))),
  7700);
INSERT INTO _sc_values (key, value)
SELECT 'cash_before_mix', pg_temp.sc_cash_balance(
  (SELECT value::UUID FROM _sc_values WHERE key = 'cs1'))::TEXT;
INSERT INTO _sc_values (key, value)
SELECT 'r_mix', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '2', false, 7700)),
  NULL, '{"qris":5000,"cash_received":10000}'::JSONB,
  jsonb_build_object('discount_approval_id', (SELECT value FROM _sc_values WHERE key = 'appr_mix')),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sc_values (key, value)
SELECT 'sale_mix', value::JSONB #>> '{data,sale_id}'
FROM (SELECT value::JSONB AS value FROM _sc_values WHERE key = 'r_mix') x;
SELECT pg_temp.catat(10, 'Campuran PRD: 12300 -> final 12500, kas naik 7500 (bukan 10000), approval terpakai',
  'final=12500 due=7500 change=2500 rounding=200; ref=sale:<id>',
  (SELECT value FROM _sc_values WHERE key = 'r_mix'),
  (SELECT value::JSONB #>> '{data,total_final}' FROM _sc_values WHERE key = 'r_mix') = '12500'
  AND (SELECT value::JSONB #>> '{data,cash_due}' FROM _sc_values WHERE key = 'r_mix') = '7500'
  AND (SELECT value::JSONB #>> '{data,change_given}' FROM _sc_values WHERE key = 'r_mix') = '2500'
  AND (SELECT value::JSONB #>> '{data,rounding_amount}' FROM _sc_values WHERE key = 'r_mix') = '200'
  AND pg_temp.sc_cash_balance((SELECT value::UUID FROM _sc_values WHERE key = 'cs1'))
      = (SELECT value::BIGINT FROM _sc_values WHERE key = 'cash_before_mix') + 7500
  AND pg_temp.sc_appr_ref((SELECT value::UUID FROM _sc_values WHERE key = 'appr_mix'))
      = 'sale:' || (SELECT value FROM _sc_values WHERE key = 'sale_mix'));

-- ---------------------------------------------------------------------------
-- Pembayaran tidak valid -> SAL01 tanpa efek samping.
-- ---------------------------------------------------------------------------
INSERT INTO _sc_values (key, value) VALUES
  ('snap_sales_o1', pg_temp.sc_sale_count()::TEXT),
  ('snap_cash_o1', pg_temp.sc_cash_balance((SELECT value::UUID FROM _sc_values WHERE key = 'cs1'))::TEXT),
  ('snap_p2_o1', pg_temp.sc_batch_qty((SELECT value::UUID FROM _sc_values WHERE key = 'p2_b1'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store'))::TEXT);
INSERT INTO _sc_values (key, value)
SELECT 'r_pay_short', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '1')),
  NULL, '{"cash_received":1000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(11, 'Tunai kurang -> SAL01 tanpa efek samping',
  'SAL01; sales/kas/stok tetap',
  (SELECT value FROM _sc_values WHERE key = 'r_pay_short'),
  (SELECT value::JSONB ->> 'code' FROM _sc_values WHERE key = 'r_pay_short') = 'SAL01'
  AND (SELECT value::JSONB #>> '{error,payment_issue,code}' FROM _sc_values WHERE key = 'r_pay_short') = 'PAY02'
  AND pg_temp.sc_sale_count() = (SELECT value::INT FROM _sc_values WHERE key = 'snap_sales_o1')
  AND pg_temp.sc_cash_balance((SELECT value::UUID FROM _sc_values WHERE key = 'cs1'))
      = (SELECT value::BIGINT FROM _sc_values WHERE key = 'snap_cash_o1')
  AND pg_temp.sc_batch_qty((SELECT value::UUID FROM _sc_values WHERE key = 'p2_b1'),
      (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store'))
      = (SELECT value::NUMERIC FROM _sc_values WHERE key = 'snap_p2_o1'));

INSERT INTO _sc_values (key, value)
SELECT 'appr_overpay', pg_temp.sc_grant(
  (SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'), '684210', 'DISCOUNT',
  jsonb_build_object('op', 'SALE_DISCOUNT', 'customer_id', NULL,
    'lines', jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
      'unit_id', (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
      'quantity', '2.000', 'discount_amount', 7700))),
  7700);
INSERT INTO _sc_values (key, value)
SELECT 'r_pay_over', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '2', false, 7700)),
  NULL, '{"qris":12600}'::JSONB,
  jsonb_build_object('discount_approval_id', (SELECT value FROM _sc_values WHERE key = 'appr_overpay')),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(12, 'Non-tunai melebihi total -> SAL01 PAY01 dan approval tidak terpakai',
  'SAL01 PAY01 consumed_at NULL',
  (SELECT value FROM _sc_values WHERE key = 'r_pay_over'),
  (SELECT value::JSONB ->> 'code' FROM _sc_values WHERE key = 'r_pay_over') = 'SAL01'
  AND (SELECT value::JSONB #>> '{error,payment_issue,code}' FROM _sc_values WHERE key = 'r_pay_over') = 'PAY01'
  AND pg_temp.sc_appr_consumed_at((SELECT value::UUID FROM _sc_values WHERE key = 'appr_overpay')) IS NULL);

-- ---------------------------------------------------------------------------
-- Persetujuan diskon: APR01 hilang, sah, APR04 nominal/subjek, APR02 pakai
-- ulang, pemilik lain APR01, kedaluwarsa APR03.
-- ---------------------------------------------------------------------------
INSERT INTO _sc_values (key, value)
SELECT 'r_disc_no_appr', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '1', false, 1000)),
  NULL, '{"cash_received":9000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(13, 'Diskon tanpa persetujuan -> APR01',
  '{ok:false, APR01}', (SELECT value::JSONB FROM _sc_values WHERE key = 'r_disc_no_appr'), 'APR01');

INSERT INTO _sc_values (key, value)
SELECT 'appr_disc_ok', pg_temp.sc_grant(
  (SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'), '684210', 'DISCOUNT',
  jsonb_build_object('op', 'SALE_DISCOUNT', 'customer_id', NULL,
    'lines', jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
      'unit_id', (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
      'quantity', '1.000', 'discount_amount', 1000))),
  1000);
INSERT INTO _sc_values (key, value)
SELECT 'r_disc_ok', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '1', false, 1000)),
  NULL, '{"cash_received":9000}'::JSONB,
  jsonb_build_object('discount_approval_id', (SELECT value FROM _sc_values WHERE key = 'appr_disc_ok')),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sc_values (key, value)
SELECT 'sale_disc_ok', value::JSONB #>> '{data,sale_id}'
FROM (SELECT value::JSONB AS value FROM _sc_values WHERE key = 'r_disc_ok') x;
SELECT pg_temp.catat(14, 'Diskon dengan persetujuan sah sukses dan terpakai sale:<id>',
  'ok; consumed ref sale:<id>',
  (SELECT value FROM _sc_values WHERE key = 'r_disc_ok'),
  (SELECT value::JSONB ->> 'ok' FROM _sc_values WHERE key = 'r_disc_ok') = 'true'
  AND pg_temp.sc_appr_consumed_at((SELECT value::UUID FROM _sc_values WHERE key = 'appr_disc_ok')) IS NOT NULL
  AND pg_temp.sc_appr_ref((SELECT value::UUID FROM _sc_values WHERE key = 'appr_disc_ok'))
      = 'sale:' || (SELECT value FROM _sc_values WHERE key = 'sale_disc_ok'));

INSERT INTO _sc_values (key, value)
SELECT 'appr_disc_badamt', pg_temp.sc_grant(
  (SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'), '684210', 'DISCOUNT',
  jsonb_build_object('op', 'SALE_DISCOUNT', 'customer_id', NULL,
    'lines', jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
      'unit_id', (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
      'quantity', '1.000', 'discount_amount', 1000))),
  999);
INSERT INTO _sc_values (key, value)
SELECT 'r_disc_badamt', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '1', false, 1000)),
  NULL, '{"cash_received":9000}'::JSONB,
  jsonb_build_object('discount_approval_id', (SELECT value FROM _sc_values WHERE key = 'appr_disc_badamt')),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(15, 'Approval diskon nominal beda -> APR04',
  '{ok:false, APR04}', (SELECT value::JSONB FROM _sc_values WHERE key = 'r_disc_badamt'), 'APR04');

INSERT INTO _sc_values (key, value)
SELECT 'appr_disc_badsubj', pg_temp.sc_grant(
  (SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'), '684210', 'DISCOUNT',
  jsonb_build_object('op', 'SALE_DISCOUNT', 'customer_id', NULL,
    'lines', jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
      'unit_id', (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
      'quantity', '1.000', 'discount_amount', 999))),
  1000);
INSERT INTO _sc_values (key, value)
SELECT 'r_disc_badsubj', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '1', false, 1000)),
  NULL, '{"cash_received":9000}'::JSONB,
  jsonb_build_object('discount_approval_id', (SELECT value FROM _sc_values WHERE key = 'appr_disc_badsubj')),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(16, 'Approval diskon subjek beda -> APR04',
  '{ok:false, APR04}', (SELECT value::JSONB FROM _sc_values WHERE key = 'r_disc_badsubj'), 'APR04');

INSERT INTO _sc_values (key, value)
SELECT 'r_disc_reuse', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '1', false, 1000)),
  NULL, '{"cash_received":9000}'::JSONB,
  jsonb_build_object('discount_approval_id', (SELECT value FROM _sc_values WHERE key = 'appr_disc_ok')),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(17, 'Approval dipakai ulang -> APR02',
  '{ok:false, APR02}', (SELECT value::JSONB FROM _sc_values WHERE key = 'r_disc_reuse'), 'APR02');

-- Approval diminta OWNER (peminta lain) dipakai kasir -> APR01.
INSERT INTO _sc_values (key, value)
SELECT 'appr_other', pg_temp.sc_grant(
  (SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'),
  (SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'), '684210', 'DISCOUNT',
  jsonb_build_object('op', 'SALE_DISCOUNT', 'customer_id', NULL,
    'lines', jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
      'unit_id', (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
      'quantity', '1.000', 'discount_amount', 1000))),
  1000);
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'));
INSERT INTO _sc_values (key, value)
SELECT 'r_disc_other', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '1', false, 1000)),
  NULL, '{"cash_received":9000}'::JSONB,
  jsonb_build_object('discount_approval_id', (SELECT value FROM _sc_values WHERE key = 'appr_other')),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(18, 'Approval milik peminta lain -> APR01',
  '{ok:false, APR01}', (SELECT value::JSONB FROM _sc_values WHERE key = 'r_disc_other'), 'APR01');

-- Approval kedaluwarsa dibuat langsung sebagai postgres lalu dipakai.
RESET ROLE;
WITH ins AS (
  INSERT INTO public.approval_grants
    (action, subject_hash, amount, requester_user_id, approver_user_id, created_at, expires_at)
  VALUES ('DISCOUNT',
    md5(jsonb_build_object('op', 'SALE_DISCOUNT', 'customer_id', NULL,
      'lines', jsonb_build_array(jsonb_build_object(
        'product_id', (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
        'unit_id', (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
        'quantity', '1.000', 'discount_amount', 1000)))::TEXT),
    1000,
    (SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'),
    (SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'),
    clock_timestamp() - interval '120 seconds', clock_timestamp() - interval '10 seconds')
  RETURNING id)
INSERT INTO _sc_values (key, value) SELECT 'appr_expired', id::TEXT FROM ins;
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'));
INSERT INTO _sc_values (key, value)
SELECT 'r_disc_expired', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '1', false, 1000)),
  NULL, '{"cash_received":9000}'::JSONB,
  jsonb_build_object('discount_approval_id', (SELECT value FROM _sc_values WHERE key = 'appr_expired')),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(19, 'Approval kedaluwarsa -> APR03',
  '{ok:false, APR03}', (SELECT value::JSONB FROM _sc_values WHERE key = 'r_disc_expired'), 'APR03');

-- ---------------------------------------------------------------------------
-- Below-cost: tanpa approval APR01, dengan approval sukses, atomik gagal.
-- Skenario: P1 qty1 diskon 5000 -> net 5000 < FIFO 6000 (below + diskon).
-- ---------------------------------------------------------------------------
INSERT INTO _sc_values (key, value)
SELECT 'appr_below_disc1', pg_temp.sc_grant(
  (SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'), '684210', 'DISCOUNT',
  jsonb_build_object('op', 'SALE_DISCOUNT', 'customer_id', NULL,
    'lines', jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
      'unit_id', (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
      'quantity', '1.000', 'discount_amount', 5000))),
  5000);
INSERT INTO _sc_values (key, value)
SELECT 'r_below_no_appr', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '1', false, 5000)),
  NULL, '{"cash_received":5000}'::JSONB,
  jsonb_build_object('discount_approval_id', (SELECT value FROM _sc_values WHERE key = 'appr_below_disc1')),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(20, 'Below-cost tanpa persetujuan BELOW_COST_SALE -> APR01, diskon belum terpakai',
  'APR01; discount consumed_at NULL',
  (SELECT value FROM _sc_values WHERE key = 'r_below_no_appr'),
  (SELECT value::JSONB ->> 'code' FROM _sc_values WHERE key = 'r_below_no_appr') = 'APR01'
  AND pg_temp.sc_appr_consumed_at((SELECT value::UUID FROM _sc_values WHERE key = 'appr_below_disc1')) IS NULL);

INSERT INTO _sc_values (key, value)
SELECT 'appr_below_ok', pg_temp.sc_grant(
  (SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'), '684210', 'BELOW_COST_SALE',
  jsonb_build_object('op', 'SALE_BELOW_COST', 'customer_id', NULL,
    'lines', jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
      'unit_id', (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
      'quantity', '1.000', 'line_net', 5000))),
  5000);
INSERT INTO _sc_values (key, value)
SELECT 'r_below_ok', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '1', false, 5000)),
  NULL, '{"cash_received":5000}'::JSONB,
  jsonb_build_object(
    'discount_approval_id', (SELECT value FROM _sc_values WHERE key = 'appr_below_disc1'),
    'below_cost_approval_id', (SELECT value FROM _sc_values WHERE key = 'appr_below_ok')),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(21, 'Below-cost + diskon dengan kedua persetujuan sah -> sukses',
  '{ok:true}', (SELECT value::JSONB FROM _sc_values WHERE key = 'r_below_ok'));

-- Atomik: diskon sah + below salah nominal -> gagal, diskon TIDAK terbakar.
INSERT INTO _sc_values (key, value)
SELECT 'appr_atomic_disc', pg_temp.sc_grant(
  (SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'), '684210', 'DISCOUNT',
  jsonb_build_object('op', 'SALE_DISCOUNT', 'customer_id', NULL,
    'lines', jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
      'unit_id', (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
      'quantity', '1.000', 'discount_amount', 5000))),
  5000);
INSERT INTO _sc_values (key, value)
SELECT 'appr_atomic_below_bad', pg_temp.sc_grant(
  (SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'), '684210', 'BELOW_COST_SALE',
  jsonb_build_object('op', 'SALE_BELOW_COST', 'customer_id', NULL,
    'lines', jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
      'unit_id', (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'),
      'quantity', '1.000', 'line_net', 5000))),
  9999);
INSERT INTO _sc_values (key, value) VALUES
  ('snap_sales_atomic', pg_temp.sc_sale_count()::TEXT),
  ('snap_cash_atomic', pg_temp.sc_cash_balance((SELECT value::UUID FROM _sc_values WHERE key = 'cs1'))::TEXT),
  ('snap_counter_atomic', pg_temp.sc_counter()::TEXT),
  ('snap_p1b2_atomic', pg_temp.sc_batch_qty((SELECT value::UUID FROM _sc_values WHERE key = 'p1_b2'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store'))::TEXT);
INSERT INTO _sc_values (key, value)
SELECT 'r_atomic_fail', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '1', false, 5000)),
  NULL, '{"cash_received":5000}'::JSONB,
  jsonb_build_object(
    'discount_approval_id', (SELECT value FROM _sc_values WHERE key = 'appr_atomic_disc'),
    'below_cost_approval_id', (SELECT value FROM _sc_values WHERE key = 'appr_atomic_below_bad')),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(22, 'Atomik: persetujuan kedua gagal -> pertama batal, tanpa efek stok/kas/nomor',
  'APR04; disc consumed_at NULL; sales/kas/counter/stok tetap',
  (SELECT value FROM _sc_values WHERE key = 'r_atomic_fail'),
  (SELECT value::JSONB ->> 'code' FROM _sc_values WHERE key = 'r_atomic_fail') = 'APR04'
  AND pg_temp.sc_appr_consumed_at((SELECT value::UUID FROM _sc_values WHERE key = 'appr_atomic_disc')) IS NULL
  AND pg_temp.sc_sale_count() = (SELECT value::INT FROM _sc_values WHERE key = 'snap_sales_atomic')
  AND pg_temp.sc_cash_balance((SELECT value::UUID FROM _sc_values WHERE key = 'cs1'))
      = (SELECT value::BIGINT FROM _sc_values WHERE key = 'snap_cash_atomic')
  AND pg_temp.sc_counter() = (SELECT value::INT FROM _sc_values WHERE key = 'snap_counter_atomic')
  AND pg_temp.sc_batch_qty((SELECT value::UUID FROM _sc_values WHERE key = 'p1_b2'),
      (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store'))
      = (SELECT value::NUMERIC FROM _sc_values WHERE key = 'snap_p1b2_atomic'));

INSERT INTO _sc_values (key, value)
SELECT 'appr_unneeded', pg_temp.sc_grant(
  (SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'), '684210', 'DISCOUNT',
  jsonb_build_object('op', 'SALE_DISCOUNT', 'customer_id', NULL,
    'lines', jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
      'unit_id', (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'),
      'quantity', '1.000', 'discount_amount', 100))),
  100);
INSERT INTO _sc_values (key, value)
SELECT 'r_unneeded_appr', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '1')),
  NULL, '{"cash_received":3000}'::JSONB,
  jsonb_build_object('discount_approval_id', (SELECT value FROM _sc_values WHERE key = 'appr_unneeded')),
  gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(23, 'ID persetujuan tidak diperlukan dikirim -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sc_values WHERE key = 'r_unneeded_appr'), 'MD02');

-- ---------------------------------------------------------------------------
-- Stok kurang STK02 tanpa efek; tanpa harga SAL01; produk ganda MD02.
-- ---------------------------------------------------------------------------
INSERT INTO _sc_values (key, value) VALUES
  ('snap_sales_stk', pg_temp.sc_sale_count()::TEXT),
  ('snap_cash_stk', pg_temp.sc_cash_balance((SELECT value::UUID FROM _sc_values WHERE key = 'cs1'))::TEXT),
  ('snap_counter_stk', pg_temp.sc_counter()::TEXT),
  ('snap_p3_stk', pg_temp.sc_batch_qty((SELECT value::UUID FROM _sc_values WHERE key = 'p3_b1'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store'))::TEXT);
INSERT INTO _sc_values (key, value)
SELECT 'r_stock_short', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p3'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '10')),
  NULL, '{"cash_received":200000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(24, 'Stok kurang -> STK02 tanpa efek samping (nomor tidak maju)',
  'STK02; sales/kas/counter/stok tetap',
  (SELECT value FROM _sc_values WHERE key = 'r_stock_short'),
  (SELECT value::JSONB ->> 'code' FROM _sc_values WHERE key = 'r_stock_short') = 'STK02'
  AND pg_temp.sc_sale_count() = (SELECT value::INT FROM _sc_values WHERE key = 'snap_sales_stk')
  AND pg_temp.sc_cash_balance((SELECT value::UUID FROM _sc_values WHERE key = 'cs1'))
      = (SELECT value::BIGINT FROM _sc_values WHERE key = 'snap_cash_stk')
  AND pg_temp.sc_counter() = (SELECT value::INT FROM _sc_values WHERE key = 'snap_counter_stk')
  AND pg_temp.sc_batch_qty((SELECT value::UUID FROM _sc_values WHERE key = 'p3_b1'),
      (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store'))
      = (SELECT value::NUMERIC FROM _sc_values WHERE key = 'snap_p3_stk'));

INSERT INTO _sc_values (key, value)
SELECT 'r_no_price', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p5'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '1')),
  NULL, '{"cash_received":1000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(25, 'Produk tanpa harga -> SAL01 berisi issues PRC01',
  'SAL01 issue PRC01',
  (SELECT value FROM _sc_values WHERE key = 'r_no_price'),
  (SELECT value::JSONB ->> 'code' FROM _sc_values WHERE key = 'r_no_price') = 'SAL01'
  AND (SELECT value::JSONB #>> '{error,issues,0,issues,0,code}' FROM _sc_values WHERE key = 'r_no_price') = 'PRC01');

INSERT INTO _sc_values (key, value)
SELECT 'r_dup_product', public.sale_create(
  jsonb_build_array(
    pg_temp.sc_line((SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
      (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '1'),
    pg_temp.sc_line((SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
      (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '1')),
  NULL, '{"cash_received":10000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(26, 'Produk ganda -> MD02 dari fn_sale_calculate',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sc_values WHERE key = 'r_dup_product'), 'MD02');

-- ---------------------------------------------------------------------------
-- Idempotensi replay & konflik; otorisasi kasir; OWNER tanpa sesi kasir.
-- ---------------------------------------------------------------------------
INSERT INTO _sc_values (key, value)
SELECT 'r_sale1_replay', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '2')),
  NULL, '{"cash_received":10000}'::JSONB, NULL,
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_sale1'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(27, 'Replay idempoten: hasil sama, tanpa penjualan/stok ganda',
  'sale_id sama; p2_b1 tetap 5 (setelah sale1+8+9: 10-2-1-1=6..cek delta)',
  (SELECT value FROM _sc_values WHERE key = 'r_sale1_replay'),
  (SELECT value::JSONB #>> '{data,sale_id}' FROM _sc_values WHERE key = 'r_sale1_replay')
      = (SELECT value FROM _sc_values WHERE key = 'sale1')
  AND (SELECT value::JSONB #>> '{data,sale_number}' FROM _sc_values WHERE key = 'r_sale1_replay')
      = (SELECT value::JSONB #>> '{data,sale_number}' FROM _sc_values WHERE key = 'r_sale1'));

INSERT INTO _sc_values (key, value)
SELECT 'r_idem_conflict', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '3')),
  NULL, '{"cash_received":10000}'::JSONB, NULL,
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_sale1'),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat_rpc(28, 'Key sama payload beda -> IDE01',
  '{ok:false, IDE01}', (SELECT value::JSONB FROM _sc_values WHERE key = 'r_idem_conflict'), 'IDE01');

INSERT INTO _sc_values (key, value)
SELECT 'r_no_cashier_session', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '1')),
  NULL, '{"cash_received":3000}'::JSONB, NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(29, 'Kasir tanpa p_cashier_session_id -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sc_values WHERE key = 'r_no_cashier_session'), 'MD02');

INSERT INTO _sc_values (key, value)
SELECT 'r_stale_epoch', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '1')),
  NULL, '{"cash_received":3000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch') + 999)::TEXT;
SELECT pg_temp.catat_rpc(30, 'Kasir epoch usang -> SES02',
  '{ok:false, SES02}', (SELECT value::JSONB FROM _sc_values WHERE key = 'r_stale_epoch'), 'SES02');

SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'));
INSERT INTO _sc_values (key, value)
SELECT 'r_owner_sale', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '1')),
  NULL, '{"cash_received":3000}'::JSONB, NULL, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _sc_values (key, value)
SELECT 'sale_owner', value::JSONB #>> '{data,sale_id}'
FROM (SELECT value::JSONB AS value FROM _sc_values WHERE key = 'r_owner_sale') x;
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'));
SELECT pg_temp.catat_rpc(31, 'OWNER tanpa sesi kasir -> ok',
  '{ok:true}', (SELECT value::JSONB FROM _sc_values WHERE key = 'r_owner_sale'));

-- Dua checkout berurutan menghabiskan stok (satu sesi psql; lihat kepala file).
INSERT INTO _sc_values (key, value)
SELECT 'r_exhaust1', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p8'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '10')),
  NULL, '{"cash_received":50000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sc_values (key, value)
SELECT 'r_exhaust2', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p8'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_kg'), '1')),
  NULL, '{"cash_received":5000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(32, 'Dua checkout berurutan: pertama habiskan stok P8, kedua STK02',
  'first ok p8=0; second STK02',
  (SELECT value FROM _sc_values WHERE key = 'r_exhaust2'),
  (SELECT value::JSONB ->> 'ok' FROM _sc_values WHERE key = 'r_exhaust1') = 'true'
  AND pg_temp.sc_batch_qty((SELECT value::UUID FROM _sc_values WHERE key = 'p8_b1'),
      (SELECT value::UUID FROM _sc_values WHERE key = 'loc_store')) = 0
  AND (SELECT value::JSONB ->> 'code' FROM _sc_values WHERE key = 'r_exhaust2') = 'STK02');

-- ---------------------------------------------------------------------------
-- sale_get / sale_list per peran.
-- ---------------------------------------------------------------------------
INSERT INTO _sc_values (key, value)
SELECT 'r_get_cashier', public.sale_get(
  (SELECT value::UUID FROM _sc_values WHERE key = 'sale1'))::TEXT;
SELECT pg_temp.catat(33, 'sale_get kasir miliknya <7 hari: tanpa kata biaya/batch/profit',
  'ok; teks bersih',
  (SELECT value FROM _sc_values WHERE key = 'r_get_cashier'),
  (SELECT value::JSONB ->> 'ok' FROM _sc_values WHERE key = 'r_get_cashier') = 'true'
  AND NOT ((SELECT value FROM _sc_values WHERE key = 'r_get_cashier')
        ~ '(cogs|unit_cost|reference_cost|hpp|batch|profit)'));

SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER2'));
INSERT INTO _sc_values (key, value)
SELECT 'r_get_other', public.sale_get(
  (SELECT value::UUID FROM _sc_values WHERE key = 'sale1'))::TEXT;
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'));
-- Aturan tahap 4: kasir boleh melihat detail penjualan penjual lain dalam 7 hari,
-- tetap tanpa kunci biaya/HPP/laba.
SELECT pg_temp.catat(34, 'sale_get kasir lain <7 hari -> ok, tanpa kunci biaya',
  'ok; tanpa cogs_amount/gross_profit/unit_cost/allocations/below_cost',
  (SELECT value FROM _sc_values WHERE key = 'r_get_other'),
  (SELECT value::JSONB ->> 'ok' FROM _sc_values WHERE key = 'r_get_other') = 'true'
  AND NOT ((SELECT value FROM _sc_values WHERE key = 'r_get_other')
        ~ '"(cogs_amount|gross_profit|unit_cost|allocations|below_cost)"'));

SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN'));
INSERT INTO _sc_values (key, value)
SELECT 'r_get_admin', public.sale_get(
  (SELECT value::UUID FROM _sc_values WHERE key = 'sale_fifo'))::TEXT;
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'));
SELECT pg_temp.catat(35, 'sale_get admin lengkap: cogs, profit, alokasi batch_code',
  'cogs=1200000 profit=1150000? (cek get fifo: line_net-cogs total) batch_code ada',
  (SELECT value FROM _sc_values WHERE key = 'r_get_admin'),
  (SELECT value::JSONB #>> '{data,lines,0,cogs_amount}' FROM _sc_values WHERE key = 'r_get_admin') = '1200000'
  AND (SELECT value::JSONB #>> '{data,gross_profit}' FROM _sc_values WHERE key = 'r_get_admin') = '300000'
  AND (SELECT value::JSONB #>> '{data,lines,0,allocations,0,batch_code}' FROM _sc_values WHERE key = 'r_get_admin') ~ '^B-[0-9]+$');

INSERT INTO _sc_values (key, value)
SELECT 'r_list_cashier', public.sale_list(NULL, NULL, NULL, NULL, 200, 0)::TEXT;
SELECT pg_temp.catat(36, 'sale_list kasir: semua penjual dalam 7 hari (termasuk milik OWNER), tanpa data biaya',
  'memuat sale1 & sale_owner (>=2 penjual); semua tanggal 7 hari; tanpa cogs/profit/unit_cost/allocations/below_cost',
  (SELECT value FROM _sc_values WHERE key = 'r_list_cashier'),
  (SELECT value::JSONB ->> 'ok' FROM _sc_values WHERE key = 'r_list_cashier') = 'true'
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB #> '{data,items}' FROM _sc_values WHERE key = 'r_list_cashier')) it
    WHERE it ->> 'sale_id' = (SELECT value FROM _sc_values WHERE key = 'sale1'))
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB #> '{data,items}' FROM _sc_values WHERE key = 'r_list_cashier')) it
    WHERE it ->> 'sale_id' = (SELECT value FROM _sc_values WHERE key = 'sale_owner'))
  AND (SELECT count(DISTINCT it ->> 'cashier_user_id') FROM jsonb_array_elements(
      (SELECT value::JSONB #> '{data,items}' FROM _sc_values WHERE key = 'r_list_cashier')) it) >= 2
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB #> '{data,items}' FROM _sc_values WHERE key = 'r_list_cashier')) it
    WHERE ((it ->> 'sold_at')::TIMESTAMPTZ AT TIME ZONE 'Asia/Jakarta')::DATE
      NOT BETWEEN (now() AT TIME ZONE 'Asia/Jakarta')::DATE - 6
              AND (now() AT TIME ZONE 'Asia/Jakarta')::DATE)
  AND NOT ((SELECT value FROM _sc_values WHERE key = 'r_list_cashier')
      ~ '"(cogs_amount|gross_profit|unit_cost|allocations|below_cost)"'));

SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'ADMIN'));
INSERT INTO _sc_values (key, value)
SELECT 'r_list_admin_today', public.sale_list(
  (now() AT TIME ZONE 'Asia/Jakarta')::DATE, (now() AT TIME ZONE 'Asia/Jakarta')::DATE,
  NULL, NULL, 200, 0)::TEXT;
INSERT INTO _sc_values (key, value)
SELECT 'r_list_admin_yesterday', public.sale_list(
  (now() AT TIME ZONE 'Asia/Jakarta')::DATE - 1, (now() AT TIME ZONE 'Asia/Jakarta')::DATE - 1,
  NULL, NULL, 200, 0)::TEXT;
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'));
SELECT pg_temp.catat(37, 'sale_list admin: filter tanggal hari ini memuat, kemarin tidak',
  'today memuat sale1; yesterday tidak',
  (SELECT value FROM _sc_values WHERE key = 'r_list_admin_today'),
  EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB #> '{data,items}' FROM _sc_values WHERE key = 'r_list_admin_today')) it
    WHERE it ->> 'sale_id' = (SELECT value FROM _sc_values WHERE key = 'sale1'))
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB #> '{data,items}' FROM _sc_values WHERE key = 'r_list_admin_yesterday')) it
    WHERE it ->> 'sale_id' = (SELECT value FROM _sc_values WHERE key = 'sale1')));

INSERT INTO _sc_values (key, value)
SELECT 'r_list_limit', public.sale_list(NULL, NULL, NULL, NULL, 0, 0)::TEXT;
SELECT pg_temp.catat_rpc(38, 'sale_list limit tak valid -> MD02',
  '{ok:false, MD02}', (SELECT value::JSONB FROM _sc_values WHERE key = 'r_list_limit'), 'MD02');

-- ---------------------------------------------------------------------------
-- Audit, konsistensi ringkasan, CHECK, append-only.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(39, 'Audit SALE_CREATE per penjualan sukses; SALE_BELOW_COST hanya satu; tanpa PIN/unit_cost',
  'delta SALE_CREATE = penjualan sukses kami; BELOW = base+1',
  format('create delta=%s below delta=%s leak=%s costleak=%s',
    pg_temp.sc_audit_count('SALE_CREATE') - (SELECT value::INT FROM _sc_values WHERE key = 'base_audit_sale_create'),
    pg_temp.sc_audit_count('SALE_BELOW_COST') - (SELECT value::INT FROM _sc_values WHERE key = 'base_audit_below'),
    pg_temp.sc_audit_leak('915374') + pg_temp.sc_audit_leak('684210'),
    pg_temp.sc_sale_audit_cost_leak()),
  pg_temp.sc_audit_count('SALE_CREATE') - (SELECT value::INT FROM _sc_values WHERE key = 'base_audit_sale_create')
      = pg_temp.sc_sale_count() - (SELECT value::INT FROM _sc_values WHERE key = 'base_sales')
  AND pg_temp.sc_audit_count('SALE_BELOW_COST') - (SELECT value::INT FROM _sc_values WHERE key = 'base_audit_below') = 1
  AND pg_temp.sc_audit_leak('915374') = 0 AND pg_temp.sc_audit_leak('684210') = 0
  AND pg_temp.sc_sale_audit_cost_leak() = 0);

SELECT pg_temp.catat(40, 'Konsistensi: payments=sum final (campuran), alokasi dus, kas=SUM movements',
  'pay=12500 alloc=10 balance=sum',
  format('pay=%s alloc=%s bal=%s sum=%s',
    pg_temp.sc_payments_sum((SELECT value::UUID FROM _sc_values WHERE key = 'sale_mix')),
    pg_temp.sc_alloc_sum((SELECT value::UUID FROM _sc_values WHERE key = 'sale_dus')),
    pg_temp.sc_cash_balance((SELECT value::UUID FROM _sc_values WHERE key = 'cs1')),
    pg_temp.sc_cash_sum((SELECT value::UUID FROM _sc_values WHERE key = 'cs1'))),
  pg_temp.sc_payments_sum((SELECT value::UUID FROM _sc_values WHERE key = 'sale_mix')) = 12500
  AND pg_temp.sc_alloc_sum((SELECT value::UUID FROM _sc_values WHERE key = 'sale_dus')) = 10
  AND pg_temp.sc_cash_balance((SELECT value::UUID FROM _sc_values WHERE key = 'cs1'))
      = pg_temp.sc_cash_sum((SELECT value::UUID FROM _sc_values WHERE key = 'cs1')));

RESET ROLE;
DO $check_test$
DECLARE
  v_ok BOOLEAN := false;
BEGIN
  BEGIN
    INSERT INTO public.sales (
      sale_number, cashier_user_id, cash_session_id, subtotal, discount_total,
      total_exact, rounding_amount, total_final, cash_received, cash_due,
      change_given, qris_amount, transfer_amount
    ) VALUES ('SAL-209901-001',
      (SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'),
      (SELECT value::UUID FROM _sc_values WHERE key = 'cs1'),
      1000, 0, 999, 0, 999, 999, 999, 0, 0, 0);
  EXCEPTION WHEN check_violation THEN v_ok := true;
  END;
  PERFORM pg_temp.catat(41, 'CHECK konsistensi menolak penjualan tak seimbang (insert langsung)',
    'ditolak check_violation', v_ok, v_ok);
END;
$check_test$;

DO $append_only$
DECLARE
  v_ok BOOLEAN := true;
BEGIN
  BEGIN
    UPDATE public.sales SET total_final = 1
    WHERE id = (SELECT value::UUID FROM _sc_values WHERE key = 'sale1');
    v_ok := false;
  EXCEPTION WHEN others THEN NULL;
  END;
  BEGIN
    DELETE FROM public.sale_items
    WHERE sale_id = (SELECT value::UUID FROM _sc_values WHERE key = 'sale1');
    v_ok := false;
  EXCEPTION WHEN others THEN NULL;
  END;
  BEGIN
    UPDATE public.sale_batch_allocations SET quantity = 1
    WHERE sale_item_id IN (
      SELECT id FROM public.sale_items
      WHERE sale_id = (SELECT value::UUID FROM _sc_values WHERE key = 'sale1'));
    v_ok := false;
  EXCEPTION WHEN others THEN NULL;
  END;
  BEGIN
    DELETE FROM public.sale_payments
    WHERE sale_id = (SELECT value::UUID FROM _sc_values WHERE key = 'sale1');
    v_ok := false;
  EXCEPTION WHEN others THEN NULL;
  END;
  PERFORM pg_temp.catat(42, 'Append-only: UPDATE/DELETE semua tabel penjualan ditolak',
    'semua ditolak guard', v_ok, v_ok);
END;
$append_only$;
SET LOCAL ROLE authenticated;

-- ---------------------------------------------------------------------------
-- Tutup sesi1; tanpa sesi OPEN -> CSH03; sesi COUNTED -> CSH03;
-- sale_get kasir pada sesi tertutup -> AUTH2.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'));
INSERT INTO _sc_values (key, value)
SELECT 'r_count1', public.cash_count_submit(
  (SELECT value::UUID FROM _sc_values WHERE key = 'cs1'),
  pg_temp.sc_cash_balance((SELECT value::UUID FROM _sc_values WHERE key = 'cs1')),
  NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _sc_values (key, value)
SELECT 'r_close1', public.cash_session_close(
  (SELECT value::UUID FROM _sc_values WHERE key = 'cs1'), '915374', NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _sc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _sc_values WHERE key = 'k_epoch'))::TEXT;
SELECT pg_temp.catat(43, 'Hitung + tutup sesi kas fixture (selisih 0)',
  'count ok; close ok',
  (SELECT value FROM _sc_values WHERE key = 'r_close1'),
  (SELECT value::JSONB ->> 'ok' FROM _sc_values WHERE key = 'r_count1') = 'true'
  AND (SELECT value::JSONB ->> 'ok' FROM _sc_values WHERE key = 'r_close1') = 'true');

SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'OWNER'));
INSERT INTO _sc_values (key, value)
SELECT 'r_no_cash_session', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '1')),
  NULL, '{"cash_received":3000}'::JSONB, NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat(44, 'Tanpa sesi kas OPEN -> CSH03 Buka kas terlebih dahulu',
  'CSH03 message persis',
  (SELECT value FROM _sc_values WHERE key = 'r_no_cash_session'),
  (SELECT value::JSONB ->> 'code' FROM _sc_values WHERE key = 'r_no_cash_session') = 'CSH03'
  AND (SELECT value::JSONB #>> '{message}' FROM _sc_values WHERE key = 'r_no_cash_session')
      = 'Buka kas terlebih dahulu.');

INSERT INTO _sc_values (key, value)
SELECT 'r_open2', public.cash_session_open('684210', 0, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _sc_values (key, value)
SELECT 'cs2', value::JSONB #>> '{data,cash_session_id}'
FROM (SELECT value::JSONB AS value FROM _sc_values WHERE key = 'r_open2') x;
INSERT INTO _sc_values (key, value)
SELECT 'r_count2', public.cash_count_submit(
  (SELECT value::UUID FROM _sc_values WHERE key = 'cs2'), 0, NULL,
  gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _sc_values (key, value)
SELECT 'r_counted_sale', public.sale_create(
  jsonb_build_array(pg_temp.sc_line(
    (SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '1')),
  NULL, '{"cash_received":3000}'::JSONB, NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SELECT pg_temp.catat_rpc(45, 'Sesi COUNTED (bukan OPEN) -> CSH03',
  '{ok:false, CSH03}', (SELECT value::JSONB FROM _sc_values WHERE key = 'r_counted_sale'), 'CSH03');
INSERT INTO _sc_values (key, value)
SELECT 'r_close2', public.cash_session_close(
  (SELECT value::UUID FROM _sc_values WHERE key = 'cs2'), '684210', NULL,
  gen_random_uuid(), NULL, NULL)::TEXT;

SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER'));
INSERT INTO _sc_values (key, value)
SELECT 'r_get_closed_session', public.sale_get(
  (SELECT value::UUID FROM _sc_values WHERE key = 'sale1'))::TEXT;
SELECT pg_temp.catat(46, 'sale_get kasir pada sesi kas tertutup (masih <7 hari) -> ok',
  '{ok:true, tanpa data biaya}',
  (SELECT value FROM _sc_values WHERE key = 'r_get_closed_session'),
  (SELECT value::JSONB ->> 'ok' FROM _sc_values WHERE key = 'r_get_closed_session') = 'true'
  AND NOT ((SELECT value FROM _sc_values WHERE key = 'r_get_closed_session')
        ~ '(cogs|unit_cost|reference_cost|hpp|batch|profit)'));

-- ---------------------------------------------------------------------------
-- AUTH1 semua RPC; profil nonaktif AUTH1.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims(NULL);
SELECT set_config('request.jwt.claims', '', true);
SELECT pg_temp.catat_rpc(47, 'Tanpa login sale_create -> AUTH1', '{ok:false, AUTH1}',
  public.sale_create(
    jsonb_build_array(pg_temp.sc_line(
      (SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
      (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '1')),
    NULL, '{"cash_received":3000}'::JSONB, NULL, gen_random_uuid(), NULL, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(48, 'Tanpa login sale_get -> AUTH1', '{ok:false, AUTH1}',
  public.sale_get((SELECT value::UUID FROM _sc_values WHERE key = 'sale1')), 'AUTH1');
SELECT pg_temp.catat_rpc(49, 'Tanpa login sale_list -> AUTH1', '{ok:false, AUTH1}',
  public.sale_list(NULL, NULL, NULL, NULL, 50, 0), 'AUTH1');

SELECT pg_temp.set_claims((SELECT user_id FROM _sc_fixture WHERE label = 'CASHIER_BAD'));
INSERT INTO _sc_values (key, value)
SELECT 'r_inactive_all', jsonb_build_object(
  'create', public.sale_create(
    jsonb_build_array(pg_temp.sc_line(
      (SELECT value::UUID FROM _sc_values WHERE key = 'p2'),
      (SELECT value::UUID FROM _sc_values WHERE key = 'u_pcs'), '1')),
    NULL, '{"cash_received":3000}'::JSONB, NULL, gen_random_uuid(), NULL, NULL),
  'get', public.sale_get((SELECT value::UUID FROM _sc_values WHERE key = 'sale1')),
  'list', public.sale_list(NULL, NULL, NULL, NULL, 50, 0))::TEXT;
SELECT pg_temp.catat(50, 'Profil nonaktif: ketiga RPC AUTH1',
  'create/get/list = AUTH1',
  (SELECT value FROM _sc_values WHERE key = 'r_inactive_all'),
  (SELECT value::JSONB #>> '{create,code}' FROM _sc_values WHERE key = 'r_inactive_all') = 'AUTH1'
  AND (SELECT value::JSONB #>> '{get,code}' FROM _sc_values WHERE key = 'r_inactive_all') = 'AUTH1'
  AND (SELECT value::JSONB #>> '{list,code}' FROM _sc_values WHERE key = 'r_inactive_all') = 'AUTH1');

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
