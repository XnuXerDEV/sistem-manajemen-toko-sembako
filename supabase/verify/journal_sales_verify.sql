-- ============================================================================
-- supabase/verify/journal_sales_verify.sql
-- Tahap 9b-1: verifikasi jurnal otomatis penjualan (SALE, SALE_RETURN,
-- SALE_VOID -> REVERSAL, RECEIVABLE_PAYMENT) + backfill.
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- Reuse profil OWNER/ADMIN/CASHIER yang sudah ada; data lama disnapshot
-- sebelum fixture dan wajib utuh. Nilai diharapkan dihitung dari TABEL SUMBER
-- (sales, sale_items, sale_returns, sale_return_items,
-- sale_return_allocations, sale_voids, receivable_payments, receivables),
-- bukan dari jurnal.
--
-- Constraint trigger jurnal bersifat DEFERRABLE INITIALLY DEFERRED. Fixture
-- ditulis dengan mode deferred, lalu dipaksa berjalan dengan
-- SET CONSTRAINTS ALL IMMEDIATE setelah seluruh baris sumber lengkap.
-- Hasil akhir: satu tabel pemeriksaan | diharapkan | aktual | lulus.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut INTEGER NOT NULL,
  pemeriksaan TEXT NOT NULL,
  hasil_diharapkan TEXT NOT NULL,
  hasil_aktual TEXT,
  lulus BOOLEAN
) ON COMMIT DROP;
CREATE TEMP TABLE _js_fixture (
  label TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _js_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

-- Snapshot data lama (sebelum fixture) untuk skenario data berisi.
CREATE TEMP TABLE _js_base_sales (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _js_base_returns (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _js_base_voids (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _js_base_payments (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _js_base_receivables (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _js_base_entries (entry_id UUID PRIMARY KEY) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _js_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE, DELETE ON _js_values TO authenticated, anon;

CREATE OR REPLACE FUNCTION pg_temp.catat(
  p_urut INTEGER, p_nama TEXT, p_harap TEXT, p_aktual TEXT, p_lulus BOOLEAN
) RETURNS VOID LANGUAGE plpgsql AS $$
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
CREATE OR REPLACE FUNCTION pg_temp.set_claims(
  p_user UUID, p_amr_age_seconds INTEGER DEFAULT NULL
)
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

-- SECURITY INVOKER: SQL dinamis dijalankan dengan hak pemanggil saat ini.
CREATE OR REPLACE FUNCTION pg_temp.js_try(p_sql TEXT)
RETURNS TEXT LANGUAGE plpgsql SET search_path = public, pg_temp AS $$
BEGIN
  EXECUTE p_sql;
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE || '|' || SQLERRM;
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp.js_item(
  p_item UUID, p_qty TEXT, p_cond TEXT DEFAULT 'SELLABLE', p_base TEXT DEFAULT NULL
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'sale_item_id', p_item,
    'quantity', p_qty,
    'base_quantity', COALESCE(p_base, p_qty),
    'condition', p_cond)
$$;
CREATE OR REPLACE FUNCTION pg_temp.js_line(
  p_product UUID, p_unit UUID, p_quantity TEXT,
  p_use_wholesale BOOLEAN DEFAULT false, p_discount BIGINT DEFAULT 0
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product, 'unit_id', p_unit, 'quantity', p_quantity,
    'use_wholesale', p_use_wholesale, 'discount_amount', p_discount)
$$;
CREATE OR REPLACE FUNCTION pg_temp.js_sale_item(p_sale UUID)
RETURNS UUID LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT id FROM public.sale_items WHERE sale_id = p_sale ORDER BY line_no LIMIT 1
$$;
CREATE OR REPLACE FUNCTION pg_temp.js_grant(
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
CREATE OR REPLACE FUNCTION pg_temp.js_close_cash_all(p_owner UUID)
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

-- Helper pembanding baris jurnal terhadap nilai harapan dari tabel sumber.
CREATE OR REPLACE FUNCTION pg_temp.js_line_exp(
  p_code TEXT, p_debit BIGINT, p_credit BIGINT
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE
    WHEN COALESCE(p_debit, 0) = 0 AND COALESCE(p_credit, 0) = 0 THEN 'null'::JSONB
    ELSE jsonb_build_object(
      'code', p_code,
      'debit', COALESCE(p_debit, 0),
      'credit', COALESCE(p_credit, 0)
    )
  END
$$;
CREATE OR REPLACE FUNCTION pg_temp.js_lines_match(p_entry UUID, p_expected JSONB)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT
    (SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'code', a.code, 'debit', l.debit, 'credit', l.credit
      ) ORDER BY a.code), '[]'::JSONB)
     FROM public.journal_lines l
     JOIN public.accounts a ON a.account_id = l.account_id
     WHERE l.entry_id = p_entry)
    IS NOT DISTINCT FROM
    (SELECT COALESCE(jsonb_agg(x ORDER BY x ->> 'code'), '[]'::JSONB)
     FROM jsonb_array_elements(p_expected) x
     WHERE x <> 'null'::JSONB)
$$;
CREATE OR REPLACE FUNCTION pg_temp.js_entry(
  p_source_type TEXT, p_source_id UUID, p_event TEXT DEFAULT 'POSTED'
)
RETURNS UUID LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT entry_id FROM public.journal_entries
  WHERE source_type = p_source_type AND source_id = p_source_id
    AND source_event = p_event
  LIMIT 1
$$;
CREATE OR REPLACE FUNCTION pg_temp.js_sale_expected(p_sale UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_s public.sales%ROWTYPE;
  v_cogs BIGINT := 0;
BEGIN
  SELECT * INTO v_s FROM public.sales WHERE id = p_sale;
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT COALESCE(SUM(si.cogs_amount), 0)::BIGINT INTO v_cogs
  FROM public.sale_items si WHERE si.sale_id = p_sale;
  RETURN jsonb_build_array(
    pg_temp.js_line_exp('1100', v_s.cash_due, 0),
    pg_temp.js_line_exp('1120', v_s.qris_amount + v_s.transfer_amount, 0),
    pg_temp.js_line_exp('1300', v_s.credit_amount, 0),
    pg_temp.js_line_exp('4100', 0, v_s.total_exact),
    pg_temp.js_line_exp('4300', 0, v_s.rounding_amount),
    pg_temp.js_line_exp('5100', v_cogs, 0),
    pg_temp.js_line_exp('1200', 0, v_cogs)
  );
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.js_return_expected(p_return UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_r public.sale_returns%ROWTYPE;
  v_refund BIGINT := 0;
  v_uns BIGINT := 0;
  v_sell BIGINT := 0;
BEGIN
  SELECT * INTO v_r FROM public.sale_returns WHERE id = p_return;
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT COALESCE(SUM(sri.refund_amount), 0)::BIGINT,
         COALESCE(SUM(CASE WHEN sri.condition = 'UNSELLABLE' THEN sri.loss_amount ELSE 0 END), 0)::BIGINT
  INTO v_refund, v_uns
  FROM public.sale_return_items sri WHERE sri.return_id = p_return;
  SELECT COALESCE(SUM(x.item_value), 0)::BIGINT INTO v_sell
  FROM (
    SELECT round(SUM(sra.quantity * sra.unit_cost))::BIGINT AS item_value
    FROM public.sale_return_items sri
    JOIN public.sale_return_allocations sra ON sra.return_item_id = sri.id
    WHERE sri.return_id = p_return AND sri.condition = 'SELLABLE'
    GROUP BY sri.id
  ) x;
  RETURN jsonb_build_array(
    pg_temp.js_line_exp('4200', v_refund, 0),
    pg_temp.js_line_exp('4300', v_r.rounding_refunded, 0),
    pg_temp.js_line_exp('1300', 0, v_r.credit_reduction),
    pg_temp.js_line_exp('1100', 0,
      CASE WHEN v_r.refund_method = 'CASH' THEN v_r.payout_amount ELSE 0 END),
    pg_temp.js_line_exp('1120', 0,
      CASE WHEN v_r.refund_method = 'TRANSFER' THEN v_r.payout_amount ELSE 0 END),
    pg_temp.js_line_exp('1200', v_sell, 0),
    pg_temp.js_line_exp('5200', v_uns, 0),
    pg_temp.js_line_exp('5100', 0, v_sell + v_uns)
  );
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.js_payment_expected(p_payment UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_p public.receivable_payments%ROWTYPE;
BEGIN
  SELECT * INTO v_p FROM public.receivable_payments WHERE id = p_payment;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN jsonb_build_array(
    pg_temp.js_line_exp(CASE WHEN v_p.method = 'CASH' THEN '1100' ELSE '1120' END,
      v_p.amount, 0),
    pg_temp.js_line_exp('1300', 0, v_p.amount)
  );
END;
$$;

GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.set_claims(UUID, INTEGER) TO authenticated, anon;
GRANT EXECUTE ON FUNCTION pg_temp.js_try(TEXT) TO authenticated, anon;
GRANT EXECUTE ON FUNCTION pg_temp.js_grant(UUID, UUID, TEXT, TEXT, JSONB, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.js_sale_item(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.js_close_cash_all(UUID) TO authenticated;

-- Snapshot data lama (setelah backfill migration, sebelum fixture verifier).
INSERT INTO _js_base_sales SELECT id FROM public.sales;
INSERT INTO _js_base_returns SELECT id FROM public.sale_returns;
INSERT INTO _js_base_voids SELECT id FROM public.sale_voids;
INSERT INTO _js_base_payments SELECT id FROM public.receivable_payments;
INSERT INTO _js_base_receivables SELECT id FROM public.receivables;
INSERT INTO _js_base_entries SELECT entry_id FROM public.journal_entries;

CREATE OR REPLACE FUNCTION pg_temp.js_meta_ok(
  p_entry UUID, p_source_type TEXT, p_source_id UUID, p_event TEXT,
  p_date DATE, p_posted_by UUID, p_desc_prefix TEXT DEFAULT NULL
)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.journal_entries e
    WHERE e.entry_id = p_entry
      AND e.source_type = p_source_type
      AND e.source_id = p_source_id
      AND e.source_event = p_event
      AND e.entry_date = p_date
      AND e.posted_by = p_posted_by
      AND (p_desc_prefix IS NULL OR e.description LIKE p_desc_prefix || '%')
  )
$$;
CREATE OR REPLACE FUNCTION pg_temp.js_sale_reverse_expected(p_sale UUID)
RETURNS JSONB LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'code', x ->> 'code',
      'debit', (x ->> 'credit')::BIGINT,
      'credit', (x ->> 'debit')::BIGINT
    )
  ), '[]'::JSONB)
  FROM jsonb_array_elements(pg_temp.js_sale_expected(p_sale)) x
  WHERE x <> 'null'::JSONB
$$;
CREATE OR REPLACE FUNCTION pg_temp.js_entry_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.journal_entries
$$;
CREATE OR REPLACE FUNCTION pg_temp.js_line_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.journal_lines
$$;
CREATE OR REPLACE FUNCTION pg_temp.js_sale_field(p_sale UUID, p_field TEXT)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT to_jsonb(s) ->> p_field FROM public.sales s WHERE s.id = p_sale
$$;
CREATE OR REPLACE FUNCTION pg_temp.js_ret_field(p_ret UUID, p_field TEXT)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT to_jsonb(r) ->> p_field FROM public.sale_returns r WHERE r.id = p_ret
$$;
CREATE OR REPLACE FUNCTION pg_temp.js_void_field(p_void UUID, p_field TEXT)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT to_jsonb(v) ->> p_field FROM public.sale_voids v WHERE v.id = p_void
$$;
CREATE OR REPLACE FUNCTION pg_temp.js_pay_field(p_pay UUID, p_field TEXT)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT to_jsonb(p) ->> p_field FROM public.receivable_payments p WHERE p.id = p_pay
$$;

-- ---------------------------------------------------------------------------
-- Fixture pengguna: pakai ulang profil OWNER/ADMIN/CASHIER yang ada; buat
-- bila belum ada. PIN uji hanya di dalam transaksi yang di-ROLLBACK.
-- ---------------------------------------------------------------------------
DO $fixtures$
DECLARE
  v_label TEXT;
  v_uid UUID;
  v_role_id UUID;
BEGIN
  FOREACH v_label IN ARRAY ARRAY['OWNER', 'ADMIN', 'CASHIER'] LOOP
    SELECT user_id INTO v_uid FROM public.profiles
    WHERE role_code = v_label ORDER BY user_id LIMIT 1;
    IF v_uid IS NULL THEN
      v_uid := gen_random_uuid();
      INSERT INTO auth.users (id, email, created_at, updated_at)
      VALUES (v_uid, 'js9b1-' || lower(v_label) || '-'
        || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid',
        now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_label;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_label, 'Tahap 9b-1 ' || v_label, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _js_fixture VALUES (v_label, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

UPDATE public.user_credentials
SET pin_hash = NULL, pin_failed_attempts = 0, pin_locked_until = NULL,
    pin_updated_at = NULL
WHERE user_id IN (SELECT user_id FROM _js_fixture);

UPDATE public.cashier_session_guard SET active_session_id = NULL WHERE id = true;
UPDATE public.cashier_sessions
SET status = 'REVOKED', ended_at = clock_timestamp(), revocation_reason = 'verifier 9b-1'
WHERE status = 'ACTIVE';

INSERT INTO _js_values (key, value) VALUES
  ('prefix', 'js9b1-' || replace(gen_random_uuid()::TEXT, '-', '')),
  ('phone_k', '0813' || lpad((floor(random() * 1000000000))::BIGINT::TEXT, 9, '0')),
  ('loc_store', (SELECT id::TEXT FROM public.stock_locations WHERE code = 'STORE'));

SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'OWNER'), 0);
SELECT public.pin_set('402917', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'ADMIN'), 0);
SELECT public.pin_set('685230', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'CASHIER'), 0);
SELECT public.pin_set('731854', NULL);

-- Master unit, kategori, produk (harga/HPP tetap).
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'ADMIN'));
INSERT INTO _js_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _js_values WHERE key = 'prefix') || '-kg',
  'Kilogram 9b1', true, true, NULL) AS j) q;
INSERT INTO _js_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _js_values WHERE key = 'prefix') || '-Cat',
  NULL, true, NULL) AS j) q;

DO $prods$
DECLARE
  r RECORD;
  v_res JSONB;
  v_pid UUID;
  v_cat UUID := (SELECT value::UUID FROM _js_values WHERE key = 'cat');
  v_unit UUID := (SELECT value::UUID FROM _js_values WHERE key = 'u_kg');
  v_prefix TEXT := (SELECT value FROM _js_values WHERE key = 'prefix');
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('p1', 'Beras 9b1', 10000::BIGINT, 4000::BIGINT),
    ('p2', 'Gula 9b1', 12300::BIGINT, 4000::BIGINT),
    ('p3', 'Minyak 9b1', 20000::BIGINT, 5000::BIGINT),
    ('p4', 'Tepung 9b1', 15000::BIGINT, 5000::BIGINT),
    ('p5', 'Kopi 9b1', 10000::BIGINT, 4000::BIGINT)
  ) AS t(key, nama, harga, hpp) LOOP
    v_res := public.master_product_create(
      v_prefix || ' ' || r.nama, v_cat, v_unit, v_unit, v_unit, 0, NULL);
    v_pid := (v_res #>> '{data,id}')::UUID;
    INSERT INTO _js_values (key, value) VALUES (r.key, v_pid::TEXT);
    PERFORM public.master_cost_set(v_pid, r.hpp, 'fixture 9b1');
    PERFORM public.master_price_set(v_pid, 'NORMAL', v_unit, NULL, r.harga, 'fixture 9b1');
  END LOOP;
END;
$prods$;

RESET ROLE;

-- Pelanggan kredit.
WITH ins AS (
  INSERT INTO public.customers (
    name, phone, phone_normalized, is_active, created_by, updated_by)
  VALUES (
    (SELECT value FROM _js_values WHERE key = 'prefix') || ' CustK',
    (SELECT value FROM _js_values WHERE key = 'phone_k'),
    (SELECT value FROM _js_values WHERE key = 'phone_k'), true,
    (SELECT user_id FROM _js_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _js_fixture WHERE label = 'ADMIN'))
  RETURNING id)
INSERT INTO _js_values (key, value) SELECT 'cust_k', id::TEXT FROM ins;

-- Batch stok awal + saldo Toko.
DO $batches$
DECLARE
  r RECORD;
  v_id UUID;
  v_store UUID := (SELECT value::UUID FROM _js_values WHERE key = 'loc_store');
  v_admin UUID := (SELECT user_id FROM _js_fixture WHERE label = 'ADMIN');
BEGIN
  PERFORM set_config('app.stock_apply', 'on', true);
  FOR r IN SELECT * FROM (VALUES
    ('b1', 'p1', 4000::BIGINT, 20.000::NUMERIC),
    ('b2', 'p2', 4000::BIGINT, 10.000::NUMERIC),
    ('b3', 'p3', 5000::BIGINT, 10.000::NUMERIC),
    ('b4', 'p4', 5000::BIGINT, 10.000::NUMERIC),
    ('b5', 'p5', 4000::BIGINT, 10.000::NUMERIC)
  ) AS t(key, pkey, cost, qty) LOOP
    INSERT INTO public.inventory_batches (
      batch_code, product_id, source, unit_cost, quantity_received,
      received_at, expires_at, status, created_by, updated_by)
    VALUES (
      'B9B1-' || upper(r.key),
      (SELECT value::UUID FROM _js_values WHERE key = r.pkey),
      'OPENING', r.cost, r.qty,
      clock_timestamp() - INTERVAL '3 days', DATE '2032-12-31',
      'AVAILABLE', v_admin, v_admin)
    RETURNING id INTO v_id;
    INSERT INTO public.inventory_batch_balances (batch_id, location_id, quantity)
    VALUES (v_id, v_store, r.qty);
  END LOOP;
  PERFORM set_config('app.stock_apply', 'off', true);
END;
$batches$;

-- Tutup semua sesi kas lama, buka sesi kas OWNER + sesi kasir CASHIER.
SELECT pg_temp.js_close_cash_all((SELECT user_id FROM _js_fixture WHERE label = 'OWNER'));

SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'OWNER'));
INSERT INTO _js_values (key, value)
SELECT 'r_cash_open', public.cash_session_open(
  '402917', 5000000, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'k_cash_session', value::JSONB #>> '{data,cash_session_id}'
FROM _js_values WHERE key = 'r_cash_open';

SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'CASHIER'));
INSERT INTO _js_values (key, value)
SELECT 'r_cs_a1', public.cashier_session_open(
  'js9b1-dev-a1-' || substr(gen_random_uuid()::TEXT, 1, 8),
  'Verify 9b1 A1', 'ua', 'sql')::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'k_cashier_session', value::JSONB #>> '{data,session_id}'
FROM _js_values WHERE key = 'r_cs_a1';
INSERT INTO _js_values (key, value)
SELECT 'k_epoch', value::JSONB #>> '{data,epoch}'
FROM _js_values WHERE key = 'r_cs_a1';

-- ---------------------------------------------------------------------------
-- Skenario 1: penjualan tunai + kembalian (S1).
--   p1 3 kg x 10000 = 30000; cash 50000 -> cash_due 30000, change 20000;
--   HPP 3 x 4000 = 12000.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'OWNER'));
INSERT INTO _js_values (key, value)
SELECT 'r_s1', public.sale_create(
  jsonb_build_array(pg_temp.js_line(
    (SELECT value::UUID FROM _js_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _js_values WHERE key = 'u_kg'), '3')),
  NULL, '{"cash_received":50000}'::JSONB, NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
INSERT INTO _js_values (key, value)
SELECT 's1', value::JSONB #>> '{data,sale_id}'
FROM _js_values WHERE key = 'r_s1';
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(1,
  'SALE S1 tunai+kembalian: Dr 1100=cash_due, Cr 4100=total_exact, HPP Dr 5100/Cr 1200, tanggal WIB & posted_by kasir',
  'ok=true; lines=true; meta=true; cash_due=30000; change=20000; total_exact=30000; cogs=12000',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s entry=%s lines=%s meta=%s cash_due=%s change=%s total_exact=%s rounding=%s cogs=%s',
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_s1'),
    s.id IS NOT NULL AND pg_temp.js_entry('SALE', s.id, 'POSTED') IS NOT NULL,
    pg_temp.js_lines_match(
      pg_temp.js_entry('SALE', s.id, 'POSTED'),
      pg_temp.js_sale_expected(s.id)),
    pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE', s.id, 'POSTED'), 'SALE', s.id, 'POSTED',
      (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      s.cashier_user_id, 'Penjualan '),
    s.cash_due, s.change_given, s.total_exact, s.rounding_amount,
    (SELECT COALESCE(SUM(si.cogs_amount), 0)::BIGINT
     FROM public.sale_items si WHERE si.sale_id = s.id)) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_s1') = 'true'
    AND s.status = 'POSTED'
    AND pg_temp.js_entry('SALE', s.id, 'POSTED') IS NOT NULL
    AND pg_temp.js_lines_match(
      pg_temp.js_entry('SALE', s.id, 'POSTED'),
      pg_temp.js_sale_expected(s.id))
    AND pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE', s.id, 'POSTED'), 'SALE', s.id, 'POSTED',
      (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      s.cashier_user_id, 'Penjualan ')
    AND s.cash_due = 30000
    AND s.change_given = 20000
    AND s.total_exact = 30000
    AND s.rounding_amount = 0
    AND (SELECT COALESCE(SUM(si.cogs_amount), 0)::BIGINT
         FROM public.sale_items si WHERE si.sale_id = s.id) = 12000 AS ok
  FROM public.sales s
  WHERE s.id = (SELECT value::UUID FROM _js_values WHERE key = 's1')
) q;

-- ---------------------------------------------------------------------------
-- Skenario 2: diskon + pembulatan (S2, kasir + approval diskon).
--   p2 1 kg x 12300 = 12300; diskon 500 -> total_exact 11800;
--   dibulatkan ke atas 500-an -> total_final 12000 (rounding 200);
--   cash 20000 -> cash_due 12000, change 8000; HPP 4000.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
INSERT INTO _js_values (key, value)
SELECT 'appr_disc', pg_temp.js_grant(
  (SELECT user_id FROM _js_fixture WHERE label = 'CASHIER'),
  (SELECT user_id FROM _js_fixture WHERE label = 'OWNER'), '402917',
  'DISCOUNT',
  jsonb_build_object(
    'op', 'SALE_DISCOUNT',
    'customer_id', NULL,
    'lines', jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _js_values WHERE key = 'p2'),
      'unit_id', (SELECT value::UUID FROM _js_values WHERE key = 'u_kg'),
      'quantity', '1.000',
      'discount_amount', 500))),
  500);
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'CASHIER'));
INSERT INTO _js_values (key, value)
SELECT 'r_s2', public.sale_create(
  jsonb_build_array(pg_temp.js_line(
    (SELECT value::UUID FROM _js_values WHERE key = 'p2'),
    (SELECT value::UUID FROM _js_values WHERE key = 'u_kg'), '1', false, 500)),
  NULL, '{"cash_received":20000}'::JSONB,
  jsonb_build_object('discount_approval_id',
    (SELECT value::UUID FROM _js_values WHERE key = 'appr_disc')),
  gen_random_uuid(),
  (SELECT value::UUID FROM _js_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _js_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _js_values (key, value)
SELECT 's2', value::JSONB #>> '{data,sale_id}'
FROM _js_values WHERE key = 'r_s2';
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(2,
  'SALE S2 diskon+pembulatan: Cr 4100=total_exact 11800, Cr 4300=200, Dr 1100=cash_due 12000; posted_by kasir',
  'ok=true; lines=true; meta=true; discount=500; total_exact=11800; rounding=200; total_final=12000; cash_due=12000; cogs=4000',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s entry=%s lines=%s meta=%s discount=%s total_exact=%s rounding=%s total_final=%s cash_due=%s cogs=%s',
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_s2'),
    s.id IS NOT NULL AND pg_temp.js_entry('SALE', s.id, 'POSTED') IS NOT NULL,
    pg_temp.js_lines_match(
      pg_temp.js_entry('SALE', s.id, 'POSTED'),
      pg_temp.js_sale_expected(s.id)),
    pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE', s.id, 'POSTED'), 'SALE', s.id, 'POSTED',
      (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      s.cashier_user_id, 'Penjualan '),
    s.discount_total, s.total_exact, s.rounding_amount, s.total_final,
    s.cash_due,
    (SELECT COALESCE(SUM(si.cogs_amount), 0)::BIGINT
     FROM public.sale_items si WHERE si.sale_id = s.id)) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_s2') = 'true'
    AND pg_temp.js_entry('SALE', s.id, 'POSTED') IS NOT NULL
    AND pg_temp.js_lines_match(
      pg_temp.js_entry('SALE', s.id, 'POSTED'),
      pg_temp.js_sale_expected(s.id))
    AND pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE', s.id, 'POSTED'), 'SALE', s.id, 'POSTED',
      (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      s.cashier_user_id, 'Penjualan ')
    AND s.discount_total = 500
    AND s.total_exact = 11800
    AND s.rounding_amount = 200
    AND s.total_final = 12000
    AND s.cash_due = 12000
    AND s.change_given = 8000
    AND (SELECT COALESCE(SUM(si.cogs_amount), 0)::BIGINT
         FROM public.sale_items si WHERE si.sale_id = s.id) = 4000 AS ok
  FROM public.sales s
  WHERE s.id = (SELECT value::UUID FROM _js_values WHERE key = 's2')
) q;

-- ---------------------------------------------------------------------------
-- Skenario 3: QRIS + transfer campur tunai (S3).
--   p3 2 kg x 20000 = 40000; qris 10000 + transfer 12000 = 22000;
--   cash_due 18000, cash 20000 -> change 2000; rounding 0; HPP 10000.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'OWNER'));
INSERT INTO _js_values (key, value)
SELECT 'r_s3', public.sale_create(
  jsonb_build_array(pg_temp.js_line(
    (SELECT value::UUID FROM _js_values WHERE key = 'p3'),
    (SELECT value::UUID FROM _js_values WHERE key = 'u_kg'), '2')),
  NULL, '{"qris":10000,"transfer":12000,"cash_received":20000}'::JSONB,
  NULL, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _js_values (key, value)
SELECT 's3', value::JSONB #>> '{data,sale_id}'
FROM _js_values WHERE key = 'r_s3';
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(3,
  'SALE S3 QRIS+transfer+campur tunai: Dr 1100=cash_due 18000, Dr 1120=qris+transfer 22000, Cr 4100=40000',
  'ok=true; lines=true; meta=true; cash_due=18000; qris=10000; transfer=12000; change=2000; cogs=10000',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s entry=%s lines=%s meta=%s cash_due=%s qris=%s transfer=%s change=%s cogs=%s',
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_s3'),
    s.id IS NOT NULL AND pg_temp.js_entry('SALE', s.id, 'POSTED') IS NOT NULL,
    pg_temp.js_lines_match(
      pg_temp.js_entry('SALE', s.id, 'POSTED'),
      pg_temp.js_sale_expected(s.id)),
    pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE', s.id, 'POSTED'), 'SALE', s.id, 'POSTED',
      (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      s.cashier_user_id, 'Penjualan '),
    s.cash_due, s.qris_amount, s.transfer_amount, s.change_given,
    (SELECT COALESCE(SUM(si.cogs_amount), 0)::BIGINT
     FROM public.sale_items si WHERE si.sale_id = s.id)) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_s3') = 'true'
    AND pg_temp.js_entry('SALE', s.id, 'POSTED') IS NOT NULL
    AND pg_temp.js_lines_match(
      pg_temp.js_entry('SALE', s.id, 'POSTED'),
      pg_temp.js_sale_expected(s.id))
    AND pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE', s.id, 'POSTED'), 'SALE', s.id, 'POSTED',
      (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      s.cashier_user_id, 'Penjualan ')
    AND s.cash_due = 18000
    AND s.qris_amount = 10000
    AND s.transfer_amount = 12000
    AND s.change_given = 2000
    AND s.credit_amount = 0
    AND (SELECT COALESCE(SUM(si.cogs_amount), 0)::BIGINT
         FROM public.sale_items si WHERE si.sale_id = s.id) = 10000 AS ok
  FROM public.sales s
  WHERE s.id = (SELECT value::UUID FROM _js_values WHERE key = 's3')
) q;

-- ---------------------------------------------------------------------------
-- Skenario 4: kredit -> Dr 1300 (S4, pelanggan CustK).
--   p4 2 kg x 15000 = 30000; credit 30000; HPP 10000.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'OWNER'));
INSERT INTO _js_values (key, value)
SELECT 'r_s4', public.sale_create(
  jsonb_build_array(pg_temp.js_line(
    (SELECT value::UUID FROM _js_values WHERE key = 'p4'),
    (SELECT value::UUID FROM _js_values WHERE key = 'u_kg'), '2')),
  (SELECT value::UUID FROM _js_values WHERE key = 'cust_k'),
  '{"credit":30000}'::JSONB, NULL, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _js_values (key, value)
SELECT 's4', value::JSONB #>> '{data,sale_id}'
FROM _js_values WHERE key = 'r_s4';
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(4,
  'SALE S4 kredit: Dr 1300=credit_amount 30000, Cr 4100=30000, HPP Dr 5100/Cr 1200 10000; kas 0',
  'ok=true; lines=true; meta=true; credit=30000; cash_due=0; qris=0; transfer=0; cogs=10000',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s entry=%s lines=%s meta=%s credit=%s cash_due=%s cogs=%s rcv=%s',
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_s4'),
    s.id IS NOT NULL AND pg_temp.js_entry('SALE', s.id, 'POSTED') IS NOT NULL,
    pg_temp.js_lines_match(
      pg_temp.js_entry('SALE', s.id, 'POSTED'),
      pg_temp.js_sale_expected(s.id)),
    pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE', s.id, 'POSTED'), 'SALE', s.id, 'POSTED',
      (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      s.cashier_user_id, 'Penjualan '),
    s.credit_amount, s.cash_due,
    (SELECT COALESCE(SUM(si.cogs_amount), 0)::BIGINT
     FROM public.sale_items si WHERE si.sale_id = s.id),
    (SELECT original_amount FROM public.receivables WHERE sale_id = s.id)) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_s4') = 'true'
    AND pg_temp.js_entry('SALE', s.id, 'POSTED') IS NOT NULL
    AND pg_temp.js_lines_match(
      pg_temp.js_entry('SALE', s.id, 'POSTED'),
      pg_temp.js_sale_expected(s.id))
    AND pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE', s.id, 'POSTED'), 'SALE', s.id, 'POSTED',
      (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      s.cashier_user_id, 'Penjualan ')
    AND s.credit_amount = 30000
    AND s.cash_due = 0
    AND s.qris_amount = 0
    AND s.transfer_amount = 0
    AND s.rounding_amount = 0
    AND (SELECT COALESCE(SUM(si.cogs_amount), 0)::BIGINT
         FROM public.sale_items si WHERE si.sale_id = s.id) = 10000
    AND (SELECT original_amount FROM public.receivables WHERE sale_id = s.id) = 30000 AS ok
  FROM public.sales s
  WHERE s.id = (SELECT value::UUID FROM _js_values WHERE key = 's4')
) q;

-- ---------------------------------------------------------------------------
-- Skenario 5: retur penjualan (4 kasus).
--   R1 parsial SELLABLE refund CASH dari S1: 1 kg -> refund 10000, payout 10000;
--      nilai SELLABLE round(1 x 4000) = 4000.
--   R2 UNSELLABLE refund TRANSFER dari S3: 1 kg -> refund 20000, payout 20000;
--      loss 1 x 5000 = 5000 (Dr 5200 / Cr 5100).
--   R3 pengurangan piutang dari S4: 1 kg -> refund 15000, credit_reduction
--      15000, payout 0; SELLABLE 5000.
--   R4 retur penuh S2: refund 11800 + rounding_refunded 200 = refund_total
--      12000, payout 12000; SELLABLE 4000.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'OWNER'));
INSERT INTO _js_values (key, value)
SELECT 'r_ret1', public.sale_return_create(
  (SELECT value::UUID FROM _js_values WHERE key = 's1'),
  jsonb_build_array(pg_temp.js_item(
    pg_temp.js_sale_item((SELECT value::UUID FROM _js_values WHERE key = 's1')),
    '1', 'SELLABLE', '1')),
  'CASH', 'uji retur jurnal parsial', NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'ret1', value::JSONB #>> '{data,return_id}'
FROM _js_values WHERE key = 'r_ret1';
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(5,
  'SALE_RETURN R1 parsial SELLABLE CASH: Dr 4200=refund 10000, Cr 1100=payout 10000, Dr 1200/Cr 5100=4000',
  'ok=true; lines=true; meta=true; refund=10000; payout=10000; credit=0; rounding=0; method=CASH',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s entry=%s lines=%s meta=%s refund=%s payout=%s credit=%s rounding=%s method=%s',
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_ret1'),
    r.id IS NOT NULL AND pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED') IS NOT NULL,
    pg_temp.js_lines_match(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'),
      pg_temp.js_return_expected(r.id)),
    pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'), 'SALE_RETURN', r.id,
      'POSTED', (r.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      r.returned_by, 'Retur penjualan '),
    r.refund_total, r.payout_amount, r.credit_reduction, r.rounding_refunded,
    r.refund_method) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_ret1') = 'true'
    AND pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED') IS NOT NULL
    AND pg_temp.js_lines_match(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'),
      pg_temp.js_return_expected(r.id))
    AND pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'), 'SALE_RETURN', r.id,
      'POSTED', (r.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      r.returned_by, 'Retur penjualan ')
    AND r.refund_total = 10000
    AND r.payout_amount = 10000
    AND r.credit_reduction = 0
    AND r.rounding_refunded = 0
    AND r.refund_method = 'CASH'
    AND r.loss_amount = 0 AS ok
  FROM public.sale_returns r
  WHERE r.id = (SELECT value::UUID FROM _js_values WHERE key = 'ret1')
) q;

SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'OWNER'));
INSERT INTO _js_values (key, value)
SELECT 'r_ret2', public.sale_return_create(
  (SELECT value::UUID FROM _js_values WHERE key = 's3'),
  jsonb_build_array(pg_temp.js_item(
    pg_temp.js_sale_item((SELECT value::UUID FROM _js_values WHERE key = 's3')),
    '1', 'UNSELLABLE', '1')),
  'TRANSFER', 'uji retur jurnal unsellable', NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'ret2', value::JSONB #>> '{data,return_id}'
FROM _js_values WHERE key = 'r_ret2';
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(5,
  'SALE_RETURN R2 UNSELLABLE TRANSFER: Dr 4200=20000, Cr 1120=20000, Dr 5200/Cr 5100=loss 5000',
  'ok=true; lines=true; meta=true; refund=20000; payout=20000; loss=5000; method=TRANSFER',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s entry=%s lines=%s meta=%s refund=%s payout=%s credit=%s loss=%s method=%s',
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_ret2'),
    r.id IS NOT NULL AND pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED') IS NOT NULL,
    pg_temp.js_lines_match(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'),
      pg_temp.js_return_expected(r.id)),
    pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'), 'SALE_RETURN', r.id,
      'POSTED', (r.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      r.returned_by, 'Retur penjualan '),
    r.refund_total, r.payout_amount, r.credit_reduction, r.loss_amount,
    r.refund_method) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_ret2') = 'true'
    AND pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED') IS NOT NULL
    AND pg_temp.js_lines_match(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'),
      pg_temp.js_return_expected(r.id))
    AND pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'), 'SALE_RETURN', r.id,
      'POSTED', (r.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      r.returned_by, 'Retur penjualan ')
    AND r.refund_total = 20000
    AND r.payout_amount = 20000
    AND r.credit_reduction = 0
    AND r.rounding_refunded = 0
    AND r.loss_amount = 5000
    AND r.refund_method = 'TRANSFER' AS ok
  FROM public.sale_returns r
  WHERE r.id = (SELECT value::UUID FROM _js_values WHERE key = 'ret2')
) q;

SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'OWNER'));
INSERT INTO _js_values (key, value)
SELECT 'r_ret3', public.sale_return_create(
  (SELECT value::UUID FROM _js_values WHERE key = 's4'),
  jsonb_build_array(pg_temp.js_item(
    pg_temp.js_sale_item((SELECT value::UUID FROM _js_values WHERE key = 's4')),
    '1', 'SELLABLE', '1')),
  'CASH', 'uji retur jurnal kurangi piutang', NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'ret3', value::JSONB #>> '{data,return_id}'
FROM _js_values WHERE key = 'r_ret3';
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(5,
  'SALE_RETURN R3 pengurangan piutang: Dr 4200=15000, Cr 1300=15000, payout 0, Dr 1200/Cr 5100=5000',
  'ok=true; lines=true; meta=true; refund=15000; credit_reduction=15000; payout=0; method=CASH',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s entry=%s lines=%s meta=%s refund=%s credit=%s payout=%s rounding=%s',
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_ret3'),
    r.id IS NOT NULL AND pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED') IS NOT NULL,
    pg_temp.js_lines_match(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'),
      pg_temp.js_return_expected(r.id)),
    pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'), 'SALE_RETURN', r.id,
      'POSTED', (r.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      r.returned_by, 'Retur penjualan '),
    r.refund_total, r.credit_reduction, r.payout_amount, r.rounding_refunded) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_ret3') = 'true'
    AND pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED') IS NOT NULL
    AND pg_temp.js_lines_match(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'),
      pg_temp.js_return_expected(r.id))
    AND pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'), 'SALE_RETURN', r.id,
      'POSTED', (r.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      r.returned_by, 'Retur penjualan ')
    AND r.refund_total = 15000
    AND r.credit_reduction = 15000
    AND r.payout_amount = 0
    AND r.rounding_refunded = 0
    AND r.loss_amount = 0 AS ok
  FROM public.sale_returns r
  WHERE r.id = (SELECT value::UUID FROM _js_values WHERE key = 'ret3')
) q;

SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'OWNER'));
INSERT INTO _js_values (key, value)
SELECT 'r_ret4', public.sale_return_create(
  (SELECT value::UUID FROM _js_values WHERE key = 's2'),
  jsonb_build_array(pg_temp.js_item(
    pg_temp.js_sale_item((SELECT value::UUID FROM _js_values WHERE key = 's2')),
    '1', 'SELLABLE', '1')),
  'CASH', 'uji retur penuh pembulatan', NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'ret4', value::JSONB #>> '{data,return_id}'
FROM _js_values WHERE key = 'r_ret4';
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(5,
  'SALE_RETURN R4 retur penuh S2: Dr 4200=11800 + Dr 4300=200, Cr 1100=payout 12000, Dr 1200/Cr 5100=4000',
  'ok=true; lines=true; meta=true; refund_total=12000; rounding_refunded=200; payout=12000; full=true',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s entry=%s lines=%s meta=%s refund_total=%s rounding=%s payout=%s credit=%s full=%s',
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_ret4'),
    r.id IS NOT NULL AND pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED') IS NOT NULL,
    pg_temp.js_lines_match(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'),
      pg_temp.js_return_expected(r.id)),
    pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'), 'SALE_RETURN', r.id,
      'POSTED', (r.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      r.returned_by, 'Retur penjualan '),
    r.refund_total, r.rounding_refunded, r.payout_amount, r.credit_reduction,
    (SELECT value::JSONB #>> '{data,is_full_return}'
     FROM _js_values WHERE key = 'r_ret4')) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_ret4') = 'true'
    AND pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED') IS NOT NULL
    AND pg_temp.js_lines_match(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'),
      pg_temp.js_return_expected(r.id))
    AND pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE_RETURN', r.id, 'POSTED'), 'SALE_RETURN', r.id,
      'POSTED', (r.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      r.returned_by, 'Retur penjualan ')
    AND r.refund_total = 12000
    AND r.rounding_refunded = 200
    AND r.payout_amount = 12000
    AND r.credit_reduction = 0
    AND (SELECT SUM(sri.refund_amount) FROM public.sale_return_items sri
         WHERE sri.return_id = r.id) = 11800
    AND (SELECT value::JSONB #>> '{data,is_full_return}'
         FROM _js_values WHERE key = 'r_ret4') = 'true' AS ok
  FROM public.sale_returns r
  WHERE r.id = (SELECT value::UUID FROM _js_values WHERE key = 'ret4')
) q;

-- ---------------------------------------------------------------------------
-- Skenario 6: void penjualan -> jurnal pembalik (REVERSAL), saldo kembali.
--   S5: p1 1 kg x 10000 = 10000 tunai; lalu di-void OWNER.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'OWNER'));
INSERT INTO _js_values (key, value)
SELECT 'r_s5', public.sale_create(
  jsonb_build_array(pg_temp.js_line(
    (SELECT value::UUID FROM _js_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _js_values WHERE key = 'u_kg'), '1')),
  NULL, '{"cash_received":10000}'::JSONB, NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
INSERT INTO _js_values (key, value)
SELECT 's5', value::JSONB #>> '{data,sale_id}'
FROM _js_values WHERE key = 'r_s5';
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments DEFERRED;
INSERT INTO _js_values (key, value)
SELECT 'r_void5', public.sale_void(
  (SELECT value::UUID FROM _js_values WHERE key = 's5'),
  'uji void jurnal pembalik', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'void5', value::JSONB #>> '{data,void_id}'
FROM _js_values WHERE key = 'r_void5';
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(6,
  'SALE_VOID S5: jurnal REVERSAL terhadap jurnal SALE, baris tertukar, tanggal WIB & posted_by voided_by, net saldo 0',
  'ok=true; status=VOIDED; sale_entry=ada; rev=ada; lines=true; meta=true; net=0; rev_count=1',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s status=%s sale_entry=%s rev=%s lines=%s meta=%s net=%s rev_count=%s',
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_void5'),
    s.status,
    se.entry_id IS NOT NULL,
    re.entry_id IS NOT NULL,
    pg_temp.js_lines_match(
      re.entry_id, pg_temp.js_sale_reverse_expected(s.id)),
    EXISTS (
      SELECT 1 FROM public.journal_entries e
      JOIN public.sale_voids v ON v.id = (SELECT value::UUID FROM _js_values WHERE key = 'void5')
      WHERE e.entry_id = re.entry_id
        AND e.source_type = 'REVERSAL'
        AND e.source_id = se.entry_id
        AND e.source_event = 'REVERSAL'
        AND e.reverses_entry_id = se.entry_id
        AND e.entry_date = (v.voided_at AT TIME ZONE 'Asia/Jakarta')::DATE
        AND e.posted_by = v.voided_by
        AND e.description LIKE 'Pembalikan %'
        AND position(v.reason IN e.description) > 0),
    (SELECT COALESCE(SUM(ABS(x.net)), 0)
     FROM (
       SELECT l.account_id, SUM(l.debit - l.credit) AS net
       FROM public.journal_lines l
       WHERE l.entry_id IN (se.entry_id, re.entry_id)
       GROUP BY l.account_id
     ) x),
    (SELECT count(*)::INT FROM public.journal_entries e
     WHERE e.reverses_entry_id = se.entry_id)) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_void5') = 'true'
    AND s.id IS NOT NULL
    AND s.status = 'VOIDED'
    AND se.entry_id IS NOT NULL
    AND re.entry_id IS NOT NULL
    AND pg_temp.js_lines_match(
      re.entry_id, pg_temp.js_sale_reverse_expected(s.id))
    AND EXISTS (
      SELECT 1 FROM public.journal_entries e
      JOIN public.sale_voids v ON v.id = (SELECT value::UUID FROM _js_values WHERE key = 'void5')
      WHERE e.entry_id = re.entry_id
        AND e.source_type = 'REVERSAL'
        AND e.source_id = se.entry_id
        AND e.source_event = 'REVERSAL'
        AND e.reverses_entry_id = se.entry_id
        AND e.entry_date = (v.voided_at AT TIME ZONE 'Asia/Jakarta')::DATE
        AND e.posted_by = v.voided_by
        AND e.description LIKE 'Pembalikan %'
        AND position(v.reason IN e.description) > 0)
    AND (SELECT COALESCE(SUM(ABS(x.net)), 0)
         FROM (
           SELECT l.account_id, SUM(l.debit - l.credit) AS net
           FROM public.journal_lines l
           WHERE l.entry_id IN (se.entry_id, re.entry_id)
           GROUP BY l.account_id
         ) x) = 0
    AND (SELECT count(*)::INT FROM public.journal_entries e
         WHERE e.reverses_entry_id = se.entry_id) = 1 AS ok
  FROM public.sales s
  LEFT JOIN public.journal_entries se
    ON se.source_type = 'SALE' AND se.source_id = s.id
   AND se.source_event = 'POSTED'
  LEFT JOIN public.journal_entries re
    ON re.reverses_entry_id = se.entry_id
  WHERE s.id = (SELECT value::UUID FROM _js_values WHERE key = 's5')
) q;

-- ---------------------------------------------------------------------------
-- Skenario 7: pembayaran piutang CASH & TRANSFER, termasuk satu
--   payment_group dengan beberapa piutang (S4 sisa 15000 + S6 20000).
--   S6: p5 2 kg x 10000 = 20000 kredit untuk CustK.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'OWNER'));
INSERT INTO _js_values (key, value)
SELECT 'r_s6', public.sale_create(
  jsonb_build_array(pg_temp.js_line(
    (SELECT value::UUID FROM _js_values WHERE key = 'p5'),
    (SELECT value::UUID FROM _js_values WHERE key = 'u_kg'), '2')),
  (SELECT value::UUID FROM _js_values WHERE key = 'cust_k'),
  '{"credit":20000}'::JSONB, NULL, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _js_values (key, value)
SELECT 's6', value::JSONB #>> '{data,sale_id}'
FROM _js_values WHERE key = 'r_s6';
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments DEFERRED;

INSERT INTO _js_values (key, value)
SELECT 'r_pay1', public.receivable_payment_record(
  (SELECT value::UUID FROM _js_values WHERE key = 'cust_k'),
  10000, 'CASH', NULL, 'cicilan tunai jurnal', gen_random_uuid(),
  (SELECT value::UUID FROM _js_values WHERE key = 'k_cash_session'),
  (SELECT value::BIGINT FROM _js_values WHERE key = 'k_epoch'))::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'pay1', value::JSONB #>> '{data,allocations,0,payment_id}'
FROM _js_values WHERE key = 'r_pay1';
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments DEFERRED;

INSERT INTO _js_values (key, value)
SELECT 'r_pay2', public.receivable_payment_record(
  (SELECT value::UUID FROM _js_values WHERE key = 'cust_k'),
  25000, 'TRANSFER', NULL, 'pelunasan dua piutang', gen_random_uuid(),
  NULL, NULL)::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'pay2a', value::JSONB #>> '{data,allocations,0,payment_id}'
FROM _js_values WHERE key = 'r_pay2';
INSERT INTO _js_values (key, value)
SELECT 'pay2b', value::JSONB #>> '{data,allocations,1,payment_id}'
FROM _js_values WHERE key = 'r_pay2';
INSERT INTO _js_values (key, value)
SELECT 'grp2', value::JSONB #>> '{data,payment_group_id}'
FROM _js_values WHERE key = 'r_pay2';
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(7,
  'RECEIVABLE_PAYMENT CASH (pay1): Dr 1100=10000, Cr 1300=10000, satu jurnal per baris, tanggal WIB & posted_by received_by',
  'ok=true; entry=ada; lines=true; meta=true; method=CASH; amount=10000',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s entry=%s lines=%s meta=%s method=%s amount=%s',
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_pay1'),
    p.id IS NOT NULL AND pg_temp.js_entry('RECEIVABLE_PAYMENT', p.id, 'POSTED') IS NOT NULL,
    pg_temp.js_lines_match(
      pg_temp.js_entry('RECEIVABLE_PAYMENT', p.id, 'POSTED'),
      pg_temp.js_payment_expected(p.id)),
    pg_temp.js_meta_ok(
      pg_temp.js_entry('RECEIVABLE_PAYMENT', p.id, 'POSTED'),
      'RECEIVABLE_PAYMENT', p.id, 'POSTED',
      (p.paid_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      p.received_by, 'Pembayaran piutang '),
    p.method, p.amount) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_pay1') = 'true'
    AND p.id IS NOT NULL
    AND pg_temp.js_entry('RECEIVABLE_PAYMENT', p.id, 'POSTED') IS NOT NULL
    AND pg_temp.js_lines_match(
      pg_temp.js_entry('RECEIVABLE_PAYMENT', p.id, 'POSTED'),
      pg_temp.js_payment_expected(p.id))
    AND pg_temp.js_meta_ok(
      pg_temp.js_entry('RECEIVABLE_PAYMENT', p.id, 'POSTED'),
      'RECEIVABLE_PAYMENT', p.id, 'POSTED',
      (p.paid_at AT TIME ZONE 'Asia/Jakarta')::DATE,
      p.received_by, 'Pembayaran piutang ')
    AND p.method = 'CASH'
    AND p.amount = 10000 AS ok
  FROM public.receivable_payments p
  WHERE p.id = (SELECT value::UUID FROM _js_values WHERE key = 'pay1')
) q;

SELECT pg_temp.catat(7,
  'RECEIVABLE_PAYMENT TRANSFER satu payment_group 2 piutang (pay2a 5000 + pay2b 20000): tiap baris punya jurnal Dr 1120/Cr 1300',
  'ok=true; rows=2; satu_group=true; jurnal=2; lines_a=true; lines_b=true; meta=true; total=25000',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s rows=%s satu_group=%s jurnal=%s lines_a=%s lines_b=%s meta=%s total=%s',
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_pay2'),
    (SELECT count(*)::INT FROM public.receivable_payments p
     WHERE p.payment_group_id = (SELECT value::UUID FROM _js_values WHERE key = 'grp2')),
    (SELECT count(DISTINCT p.payment_number)::INT FROM public.receivable_payments p
     WHERE p.payment_group_id = (SELECT value::UUID FROM _js_values WHERE key = 'grp2')) = 1,
    (SELECT count(*)::INT FROM public.journal_entries e
     WHERE e.source_type = 'RECEIVABLE_PAYMENT'
       AND e.source_id IN (
         (SELECT value::UUID FROM _js_values WHERE key = 'pay2a'),
         (SELECT value::UUID FROM _js_values WHERE key = 'pay2b'))),
    pg_temp.js_lines_match(
      pg_temp.js_entry('RECEIVABLE_PAYMENT',
        (SELECT value::UUID FROM _js_values WHERE key = 'pay2a'), 'POSTED'),
      pg_temp.js_payment_expected(
        (SELECT value::UUID FROM _js_values WHERE key = 'pay2a'))),
    pg_temp.js_lines_match(
      pg_temp.js_entry('RECEIVABLE_PAYMENT',
        (SELECT value::UUID FROM _js_values WHERE key = 'pay2b'), 'POSTED'),
      pg_temp.js_payment_expected(
        (SELECT value::UUID FROM _js_values WHERE key = 'pay2b'))),
    NOT EXISTS (
      SELECT 1 FROM public.receivable_payments p
      WHERE p.payment_group_id = (SELECT value::UUID FROM _js_values WHERE key = 'grp2')
        AND NOT pg_temp.js_meta_ok(
          pg_temp.js_entry('RECEIVABLE_PAYMENT', p.id, 'POSTED'),
          'RECEIVABLE_PAYMENT', p.id, 'POSTED',
          (p.paid_at AT TIME ZONE 'Asia/Jakarta')::DATE,
          p.received_by, 'Pembayaran piutang ')
    ),
    (SELECT string_agg(p.amount || ':' || p.method, ',' ORDER BY p.amount)
     FROM public.receivable_payments p
     WHERE p.payment_group_id = (SELECT value::UUID FROM _js_values WHERE key = 'grp2'))) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'r_pay2') = 'true'
    AND (SELECT count(*)::INT FROM public.receivable_payments p
         WHERE p.payment_group_id = (SELECT value::UUID FROM _js_values WHERE key = 'grp2')) = 2
    AND (SELECT count(DISTINCT p.payment_number)::INT FROM public.receivable_payments p
         WHERE p.payment_group_id = (SELECT value::UUID FROM _js_values WHERE key = 'grp2')) = 1
    AND (SELECT count(*)::INT FROM public.journal_entries e
         WHERE e.source_type = 'RECEIVABLE_PAYMENT'
           AND e.source_id IN (
             (SELECT value::UUID FROM _js_values WHERE key = 'pay2a'),
             (SELECT value::UUID FROM _js_values WHERE key = 'pay2b'))) = 2
    AND pg_temp.js_lines_match(
      pg_temp.js_entry('RECEIVABLE_PAYMENT',
        (SELECT value::UUID FROM _js_values WHERE key = 'pay2a'), 'POSTED'),
      pg_temp.js_payment_expected(
        (SELECT value::UUID FROM _js_values WHERE key = 'pay2a')))
    AND pg_temp.js_lines_match(
      pg_temp.js_entry('RECEIVABLE_PAYMENT',
        (SELECT value::UUID FROM _js_values WHERE key = 'pay2b'), 'POSTED'),
      pg_temp.js_payment_expected(
        (SELECT value::UUID FROM _js_values WHERE key = 'pay2b')))
    AND NOT EXISTS (
      SELECT 1 FROM public.receivable_payments p
      WHERE p.payment_group_id = (SELECT value::UUID FROM _js_values WHERE key = 'grp2')
        AND NOT pg_temp.js_meta_ok(
          pg_temp.js_entry('RECEIVABLE_PAYMENT', p.id, 'POSTED'),
          'RECEIVABLE_PAYMENT', p.id, 'POSTED',
          (p.paid_at AT TIME ZONE 'Asia/Jakarta')::DATE,
          p.received_by, 'Pembayaran piutang ')
    )
    AND (SELECT SUM(p.amount) FROM public.receivable_payments p
         WHERE p.payment_group_id = (SELECT value::UUID FROM _js_values WHERE key = 'grp2')) = 25000
    AND (SELECT p.method FROM public.receivable_payments p
         WHERE p.id = (SELECT value::UUID FROM _js_values WHERE key = 'pay2a')) = 'TRANSFER'
    AND (SELECT p.method FROM public.receivable_payments p
         WHERE p.id = (SELECT value::UUID FROM _js_values WHERE key = 'pay2b')) = 'TRANSFER' AS ok
) q;

-- ---------------------------------------------------------------------------
-- Skenario 8: idempotensi pembangun 2x dan backfill 2x.
-- ---------------------------------------------------------------------------
INSERT INTO _js_values (key, value) VALUES
  ('idem_entries_before', pg_temp.js_entry_count()::TEXT),
  ('idem_lines_before', pg_temp.js_line_count()::TEXT);
INSERT INTO _js_values (key, value)
SELECT 'idem_sale_a', public.fn_jrn_post_sale(
  (SELECT value::UUID FROM _js_values WHERE key = 's1'))::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'idem_sale_b', public.fn_jrn_post_sale(
  (SELECT value::UUID FROM _js_values WHERE key = 's1'))::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'idem_ret_a', public.fn_jrn_post_sale_return(
  (SELECT value::UUID FROM _js_values WHERE key = 'ret1'))::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'idem_ret_b', public.fn_jrn_post_sale_return(
  (SELECT value::UUID FROM _js_values WHERE key = 'ret1'))::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'idem_void_a', public.fn_jrn_post_sale_void(
  (SELECT value::UUID FROM _js_values WHERE key = 'void5'))::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'idem_void_b', public.fn_jrn_post_sale_void(
  (SELECT value::UUID FROM _js_values WHERE key = 'void5'))::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'idem_pay_a', public.fn_jrn_post_receivable_payment(
  (SELECT value::UUID FROM _js_values WHERE key = 'pay1'))::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'idem_pay_b', public.fn_jrn_post_receivable_payment(
  (SELECT value::UUID FROM _js_values WHERE key = 'pay1'))::TEXT;
INSERT INTO _js_values (key, value) VALUES
  ('idem_entries_after', pg_temp.js_entry_count()::TEXT),
  ('idem_lines_after', pg_temp.js_line_count()::TEXT);

SELECT pg_temp.catat(8,
  'Idempotensi 4 pembangun dipanggil 2x: semua ok+already_posted=true; jumlah entri/baris jurnal tidak bertambah',
  'semua=true; entries_delta=0; lines_delta=0; reversal_tetap=1',
  q.aktual, q.ok)
FROM (
  SELECT format('semua=%s; entries=%s->%s; lines=%s->%s; reversal=%s',
    (SELECT bool_and(
        (value::JSONB ->> 'ok') = 'true'
        AND (value::JSONB #>> '{data,already_posted}') = 'true')
     FROM _js_values
     WHERE key IN ('idem_sale_a','idem_sale_b','idem_ret_a','idem_ret_b',
                   'idem_void_a','idem_void_b','idem_pay_a','idem_pay_b')),
    (SELECT value FROM _js_values WHERE key = 'idem_entries_before'),
    (SELECT value FROM _js_values WHERE key = 'idem_entries_after'),
    (SELECT value FROM _js_values WHERE key = 'idem_lines_before'),
    (SELECT value FROM _js_values WHERE key = 'idem_lines_after'),
    (SELECT count(*)::INT FROM public.journal_entries e
     WHERE e.reverses_entry_id = pg_temp.js_entry(
       'SALE', (SELECT value::UUID FROM _js_values WHERE key = 's5'), 'POSTED'))) AS aktual,
    (SELECT bool_and(
        (value::JSONB ->> 'ok') = 'true'
        AND (value::JSONB #>> '{data,already_posted}') = 'true')
     FROM _js_values
     WHERE key IN ('idem_sale_a','idem_sale_b','idem_ret_a','idem_ret_b',
                   'idem_void_a','idem_void_b','idem_pay_a','idem_pay_b'))
    AND (SELECT value::INT FROM _js_values WHERE key = 'idem_entries_after')
        = (SELECT value::INT FROM _js_values WHERE key = 'idem_entries_before')
    AND (SELECT value::INT FROM _js_values WHERE key = 'idem_lines_after')
        = (SELECT value::INT FROM _js_values WHERE key = 'idem_lines_before')
    AND (SELECT count(*)::INT FROM public.journal_entries e
         WHERE e.reverses_entry_id = pg_temp.js_entry(
           'SALE', (SELECT value::UUID FROM _js_values WHERE key = 's5'), 'POSTED')) = 1 AS ok
) q;

-- Backfill: buat satu penjualan "lama" tanpa jurnal (trigger jurnal dimatikan
-- sementara; trigger append-only dan alur sale_create tetap normal).
ALTER TABLE public.sales DISABLE TRIGGER trg_jrn_after_sales;
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'OWNER'));
INSERT INTO _js_values (key, value)
SELECT 'r_s_legacy', public.sale_create(
  jsonb_build_array(pg_temp.js_line(
    (SELECT value::UUID FROM _js_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _js_values WHERE key = 'u_kg'), '1')),
  NULL, '{"cash_received":10000}'::JSONB, NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
INSERT INTO _js_values (key, value)
SELECT 's_legacy', value::JSONB #>> '{data,sale_id}'
FROM _js_values WHERE key = 'r_s_legacy';
RESET ROLE;
ALTER TABLE public.sales ENABLE TRIGGER trg_jrn_after_sales;

INSERT INTO _js_values (key, value)
SELECT 'legacy_missing_before',
  (pg_temp.js_entry('SALE',
    (SELECT value::UUID FROM _js_values WHERE key = 's_legacy'), 'POSTED')
   IS NULL)::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'backfill_entries_before', pg_temp.js_entry_count()::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'idem_backfill1', public.fn_journal_backfill_sales()::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'backfill_entries_mid', pg_temp.js_entry_count()::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'idem_backfill2', public.fn_journal_backfill_sales()::TEXT;
INSERT INTO _js_values (key, value)
SELECT 'backfill_entries_after', pg_temp.js_entry_count()::TEXT;

SELECT pg_temp.catat(8,
  'Backfill 2x: panggilan pertama memposting 1 SALE lama, panggilan kedua 0; idempoten, isi jurnal sesuai tabel sumber',
  'missing_before=true; bf1=ok posted=1 sales=1; lines=true; meta=true; entri+1; bf2=ok posted=0; entri tetap; legacy_entry=1',
  q.aktual, q.ok)
FROM (
  SELECT format('missing_before=%s bf1=%s:%s/%s lines=%s meta=%s entri=%s->%s->%s bf2=%s:%s legacy_entry=%s',
    (SELECT value FROM _js_values WHERE key = 'legacy_missing_before'),
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'idem_backfill1'),
    (SELECT value::JSONB #>> '{data,total_posted}' FROM _js_values WHERE key = 'idem_backfill1'),
    (SELECT value::JSONB #>> '{data,sales}' FROM _js_values WHERE key = 'idem_backfill1'),
    pg_temp.js_lines_match(
      pg_temp.js_entry('SALE',
        (SELECT value::UUID FROM _js_values WHERE key = 's_legacy'), 'POSTED'),
      pg_temp.js_sale_expected(
        (SELECT value::UUID FROM _js_values WHERE key = 's_legacy'))),
    pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE',
        (SELECT value::UUID FROM _js_values WHERE key = 's_legacy'), 'POSTED'),
      'SALE',
      (SELECT value::UUID FROM _js_values WHERE key = 's_legacy'), 'POSTED',
      (SELECT (sold_at AT TIME ZONE 'Asia/Jakarta')::DATE
       FROM public.sales
       WHERE id = (SELECT value::UUID FROM _js_values WHERE key = 's_legacy')),
      (SELECT cashier_user_id FROM public.sales
       WHERE id = (SELECT value::UUID FROM _js_values WHERE key = 's_legacy')),
      'Penjualan '),
    (SELECT value FROM _js_values WHERE key = 'backfill_entries_before'),
    (SELECT value FROM _js_values WHERE key = 'backfill_entries_mid'),
    (SELECT value FROM _js_values WHERE key = 'backfill_entries_after'),
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'idem_backfill2'),
    (SELECT value::JSONB #>> '{data,total_posted}' FROM _js_values WHERE key = 'idem_backfill2'),
    (SELECT count(*)::INT FROM public.journal_entries
     WHERE source_type = 'SALE'
       AND source_id = (SELECT value::UUID FROM _js_values WHERE key = 's_legacy'))) AS aktual,
    (SELECT value FROM _js_values WHERE key = 'legacy_missing_before') = 'true'
    AND (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'idem_backfill1') = 'true'
    AND (SELECT value::JSONB #>> '{data,total_posted}' FROM _js_values WHERE key = 'idem_backfill1')::INT = 1
    AND (SELECT value::JSONB #>> '{data,sales}' FROM _js_values WHERE key = 'idem_backfill1')::INT = 1
    AND (SELECT value::JSONB #>> '{data,sale_returns}' FROM _js_values WHERE key = 'idem_backfill1')::INT = 0
    AND (SELECT value::JSONB #>> '{data,sale_voids}' FROM _js_values WHERE key = 'idem_backfill1')::INT = 0
    AND (SELECT value::JSONB #>> '{data,receivable_payments}' FROM _js_values WHERE key = 'idem_backfill1')::INT = 0
    AND pg_temp.js_lines_match(
      pg_temp.js_entry('SALE',
        (SELECT value::UUID FROM _js_values WHERE key = 's_legacy'), 'POSTED'),
      pg_temp.js_sale_expected(
        (SELECT value::UUID FROM _js_values WHERE key = 's_legacy')))
    AND pg_temp.js_meta_ok(
      pg_temp.js_entry('SALE',
        (SELECT value::UUID FROM _js_values WHERE key = 's_legacy'), 'POSTED'),
      'SALE',
      (SELECT value::UUID FROM _js_values WHERE key = 's_legacy'), 'POSTED',
      (SELECT (sold_at AT TIME ZONE 'Asia/Jakarta')::DATE
       FROM public.sales
       WHERE id = (SELECT value::UUID FROM _js_values WHERE key = 's_legacy')),
      (SELECT cashier_user_id FROM public.sales
       WHERE id = (SELECT value::UUID FROM _js_values WHERE key = 's_legacy')),
      'Penjualan ')
    AND (SELECT value::INT FROM _js_values WHERE key = 'backfill_entries_mid')
        = (SELECT value::INT FROM _js_values WHERE key = 'backfill_entries_before') + 1
    AND (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'idem_backfill2') = 'true'
    AND (SELECT value::JSONB #>> '{data,total_posted}' FROM _js_values WHERE key = 'idem_backfill2')::INT = 0
    AND (SELECT value::INT FROM _js_values WHERE key = 'backfill_entries_after')
        = (SELECT value::INT FROM _js_values WHERE key = 'backfill_entries_mid')
    AND (SELECT count(*)::INT FROM public.journal_entries
         WHERE source_type = 'SALE'
           AND source_id = (SELECT value::UUID FROM _js_values WHERE key = 's_legacy')) = 1 AS ok
) q;

-- ---------------------------------------------------------------------------
-- Skenario 9: atomik. INSERT sales valid dengan sold_at masa depan (WIB)
--   membuat pembangun gagal JRN03; trigger deferred yang dipaksa IMMEDIATE
--   menggagalkan seluruh sub-transaksi (tidak ada sales/jurnal tersisa).
-- ---------------------------------------------------------------------------
INSERT INTO _js_values (key, value) VALUES
  ('atomic_entries_before', pg_temp.js_entry_count()::TEXT),
  ('atomic_lines_before', pg_temp.js_line_count()::TEXT);

DO $atomic$
DECLARE
  v_id UUID := gen_random_uuid();
  v_err TEXT := 'NO_ERROR';
BEGIN
  BEGIN
    SET CONSTRAINTS public.trg_jrn_after_sales DEFERRED;
    INSERT INTO public.sales (
      id, sale_number, sold_at, status, cashier_user_id, cash_session_id,
      subtotal, discount_total, total_exact, rounding_amount, total_final,
      cash_received, cash_due, change_given, qris_amount, transfer_amount,
      credit_amount)
    VALUES (
      v_id, 'SAL-299912-999', now() + INTERVAL '2 days', 'POSTED',
      (SELECT user_id FROM _js_fixture WHERE label = 'OWNER'),
      (SELECT value::UUID FROM _js_values WHERE key = 'k_cash_session'),
      1000, 0, 1000, 0, 1000, 1000, 1000, 0, 0, 0, 0);
    SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
  EXCEPTION WHEN OTHERS THEN
    v_err := SQLSTATE || '|' || SQLERRM;
  END;
  INSERT INTO _js_values (key, value) VALUES
    ('atomic_id', v_id::TEXT),
    ('atomic_err', v_err);
END;
$atomic$;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments DEFERRED;

SELECT pg_temp.catat(9,
  'Atomik: pembangun gagal (JRN03 tanggal masa depan) -> transaksi sumber ikut gagal; tidak ada sales/jurnal tersisa',
  'err memuat JRN03; sales_tersisa=0; jurnal_tersisa=0; entri/baris tetap',
  q.aktual, q.ok)
FROM (
  SELECT format('err=%s sales=%s jurnal=%s entries=%s->%s lines=%s->%s',
    (SELECT value FROM _js_values WHERE key = 'atomic_err'),
    (SELECT count(*)::INT FROM public.sales
     WHERE id = (SELECT value::UUID FROM _js_values WHERE key = 'atomic_id')),
    (SELECT count(*)::INT FROM public.journal_entries
     WHERE source_id = (SELECT value::UUID FROM _js_values WHERE key = 'atomic_id')
        OR source_id = (SELECT value::UUID FROM _js_values WHERE key = 'atomic_id')),
    (SELECT value FROM _js_values WHERE key = 'atomic_entries_before'),
    pg_temp.js_entry_count(),
    (SELECT value FROM _js_values WHERE key = 'atomic_lines_before'),
    pg_temp.js_line_count()) AS aktual,
    (SELECT value FROM _js_values WHERE key = 'atomic_err') LIKE '%JRN03%'
    AND (SELECT value FROM _js_values WHERE key = 'atomic_err') LIKE '%Posting jurnal otomatis gagal untuk sales%'
    AND (SELECT count(*)::INT FROM public.sales
         WHERE id = (SELECT value::UUID FROM _js_values WHERE key = 'atomic_id')) = 0
    AND (SELECT count(*)::INT FROM public.journal_entries
         WHERE source_id = (SELECT value::UUID FROM _js_values WHERE key = 'atomic_id')) = 0
    AND pg_temp.js_entry_count()
        = (SELECT value::INT FROM _js_values WHERE key = 'atomic_entries_before')
    AND pg_temp.js_line_count()
        = (SELECT value::INT FROM _js_values WHERE key = 'atomic_lines_before') AS ok
) q;

-- ---------------------------------------------------------------------------
-- Skenario 10: invarian global (seluruh data, termasuk data lama).
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(10,
  'Invarian global: total debit = total kredit seluruh jurnal; tidak ada baris jurnal bernilai 0',
  'debit=kredit; zero_lines=0',
  q.aktual, q.ok)
FROM (
  SELECT format('debit=%s; kredit=%s; zero_lines=%s',
    (SELECT COALESCE(SUM(debit), 0) FROM public.journal_lines),
    (SELECT COALESCE(SUM(credit), 0) FROM public.journal_lines),
    (SELECT count(*) FROM public.journal_lines
     WHERE debit = 0 AND credit = 0)) AS aktual,
    (SELECT COALESCE(SUM(debit), 0) = COALESCE(SUM(credit), 0) AND count(*) > 0
     FROM public.journal_lines)
    AND (SELECT count(*) FROM public.journal_lines
         WHERE debit = 0 AND credit = 0) = 0 AS ok
) q;

SELECT pg_temp.catat(10,
  'Invarian global: saldo akun 1300 = SUM(original_amount - paid_total - returned_total) seluruh piutang',
  'saldo1300 = outstanding; selisih=0',
  q.aktual, q.ok)
FROM (
  SELECT format('saldo1300=%s; outstanding=%s; selisih=%s',
    z.saldo, z.out, z.saldo - z.out) AS aktual,
    z.saldo = z.out AS ok
  FROM (
    SELECT
      (SELECT COALESCE(SUM(l.debit - l.credit), 0)::BIGINT
       FROM public.journal_lines l
       JOIN public.accounts a ON a.account_id = l.account_id
       WHERE a.code = '1300') AS saldo,
      (SELECT COALESCE(SUM(r.original_amount - r.paid_total - r.returned_total), 0)::BIGINT
       FROM public.receivables r) AS out
  ) z
) q;

SELECT pg_temp.catat(10,
  'Invarian global: 4100 - 4200 = penjualan neto tabel sumber (total_exact POSTED - refund_amount retur)',
  '4100_net - 4200_net = penjualan_neto; selisih=0',
  q.aktual, q.ok)
FROM (
  SELECT format('4100_net=%s; 4200_net=%s; net=%s; sumber=%s; selisih=%s',
    n.r4100, n.r4200, n.net, n.src, n.net - n.src) AS aktual,
    n.net = n.src AS ok
  FROM (
    SELECT z.r4100, z.r4200, z.src, z.r4100 - z.r4200 AS net
    FROM (
      SELECT
        (SELECT COALESCE(SUM(CASE WHEN a.code = '4100'
            THEN l.credit - l.debit ELSE 0 END), 0)::BIGINT
         FROM public.journal_lines l
         JOIN public.accounts a ON a.account_id = l.account_id) AS r4100,
        (SELECT COALESCE(SUM(CASE WHEN a.code = '4200'
            THEN l.debit - l.credit ELSE 0 END), 0)::BIGINT
         FROM public.journal_lines l
         JOIN public.accounts a ON a.account_id = l.account_id) AS r4200,
        (SELECT COALESCE(SUM(s.total_exact), 0)::BIGINT
         FROM public.sales s WHERE s.status = 'POSTED')
        - (SELECT COALESCE(SUM(sri.refund_amount), 0)::BIGINT
           FROM public.sale_return_items sri
           JOIN public.sale_returns sr ON sr.id = sri.return_id
           JOIN public.sales s ON s.id = sr.sale_id
           WHERE s.status = 'POSTED') AS src
    ) z
  ) n
) q;

SELECT pg_temp.catat(10,
  'Invarian global: tidak ada transaksi sumber tanpa jurnal; jumlah entri SALE/SALE_RETURN/REVERSAL/RECEIVABLE_PAYMENT = jumlah sumber',
  'hilang=0; entri_sale=sales; entri_return=returns; entri_void=voids; entri_pay=payments',
  q.aktual, q.ok)
FROM (
  SELECT format('hilang=%s; entri_sale=%s/%s; entri_return=%s/%s; entri_void=%s/%s; entri_pay=%s/%s',
    z.missing, z.sale_e, z.sale_n, z.ret_e, z.ret_n,
    z.void_e, z.void_n, z.pay_e, z.pay_n) AS aktual,
    z.missing = 0
    AND z.sale_e = z.sale_n
    AND z.ret_e = z.ret_n
    AND z.void_e = z.void_n
    AND z.pay_e = z.pay_n AS ok
  FROM (
    SELECT
      ((SELECT count(*)::INT FROM public.sales s
        WHERE NOT EXISTS (
          SELECT 1 FROM public.journal_entries e
          WHERE e.source_type = 'SALE' AND e.source_id = s.id
            AND e.source_event = 'POSTED'))
       + (SELECT count(*)::INT FROM public.sale_returns sr
          WHERE NOT EXISTS (
            SELECT 1 FROM public.journal_entries e
            WHERE e.source_type = 'SALE_RETURN' AND e.source_id = sr.id
              AND e.source_event = 'POSTED'))
       + (SELECT count(*)::INT FROM public.sale_voids sv
          WHERE NOT EXISTS (
            SELECT 1 FROM public.journal_entries se
            JOIN public.journal_entries rev
              ON rev.reverses_entry_id = se.entry_id
            WHERE se.source_type = 'SALE' AND se.source_id = sv.sale_id
              AND se.source_event = 'POSTED'
              AND rev.source_type = 'REVERSAL'))
       + (SELECT count(*)::INT FROM public.receivable_payments rp
          WHERE NOT EXISTS (
            SELECT 1 FROM public.journal_entries e
            WHERE e.source_type = 'RECEIVABLE_PAYMENT' AND e.source_id = rp.id
              AND e.source_event = 'POSTED'))) AS missing,
      (SELECT count(*)::INT FROM public.journal_entries
       WHERE source_type = 'SALE' AND source_event = 'POSTED') AS sale_e,
      (SELECT count(*)::INT FROM public.sales) AS sale_n,
      (SELECT count(*)::INT FROM public.journal_entries
       WHERE source_type = 'SALE_RETURN' AND source_event = 'POSTED') AS ret_e,
      (SELECT count(*)::INT FROM public.sale_returns) AS ret_n,
      (SELECT count(*)::INT FROM public.journal_entries
       WHERE source_type = 'REVERSAL' AND source_event = 'REVERSAL') AS void_e,
      (SELECT count(*)::INT FROM public.sale_voids) AS void_n,
      (SELECT count(*)::INT FROM public.journal_entries
       WHERE source_type = 'RECEIVABLE_PAYMENT' AND source_event = 'POSTED') AS pay_e,
      (SELECT count(*)::INT FROM public.receivable_payments) AS pay_n
  ) z
) q;

SELECT pg_temp.catat(10,
  'Invarian global: tanggal WIB & posted_by seluruh entri SALE/SALE_RETURN/RECEIVABLE_PAYMENT sesuai pelaku transaksi sumber',
  'mismatch=0',
  q.aktual, q.ok)
FROM (
  SELECT format('mismatch=%s', count(*)) AS aktual, count(*) = 0 AS ok
  FROM public.journal_entries e
  LEFT JOIN public.sales s
    ON e.source_type = 'SALE' AND e.source_id = s.id
   AND e.source_event = 'POSTED'
  LEFT JOIN public.sale_returns sr
    ON e.source_type = 'SALE_RETURN' AND e.source_id = sr.id
   AND e.source_event = 'POSTED'
  LEFT JOIN public.receivable_payments rp
    ON e.source_type = 'RECEIVABLE_PAYMENT' AND e.source_id = rp.id
   AND e.source_event = 'POSTED'
  WHERE e.source_type IN ('SALE', 'SALE_RETURN', 'RECEIVABLE_PAYMENT')
    AND (
      (e.source_type = 'SALE' AND (
        s.id IS NULL
        OR e.posted_by IS DISTINCT FROM s.cashier_user_id
        OR e.entry_date <> (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE))
      OR (e.source_type = 'SALE_RETURN' AND (
        sr.id IS NULL
        OR e.posted_by IS DISTINCT FROM sr.returned_by
        OR e.entry_date <> (sr.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE))
      OR (e.source_type = 'RECEIVABLE_PAYMENT' AND (
        rp.id IS NULL
        OR e.posted_by IS DISTINCT FROM rp.received_by
        OR e.entry_date <> (rp.paid_at AT TIME ZONE 'Asia/Jakarta')::DATE))
    )
) q;

-- ---------------------------------------------------------------------------
-- Skenario 11: data lama DB berisi (snapshot baseline sebelum fixture).
--   Pada DB kosong semua angka baseline = 0 dan invarian trivial tetap benar.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(11,
  'Data lama DB berisi setelah backfill: semua transaksi baseline punya jurnal; tidak ada yang hilang',
  'missing_baseline=0; semua baris baseline berjurnal',
  q.aktual, q.ok)
FROM (
  SELECT format('base_sales=%s base_returns=%s base_voids=%s base_payments=%s base_entries=%s missing=%s',
    (SELECT count(*) FROM _js_base_sales),
    (SELECT count(*) FROM _js_base_returns),
    (SELECT count(*) FROM _js_base_voids),
    (SELECT count(*) FROM _js_base_payments),
    (SELECT count(*) FROM _js_base_entries),
    z.missing) AS aktual,
    z.missing = 0 AS ok
  FROM (
    SELECT (
      (SELECT count(*)::INT FROM public.sales s
       JOIN _js_base_sales b ON b.id = s.id
       WHERE NOT EXISTS (
         SELECT 1 FROM public.journal_entries e
         WHERE e.source_type = 'SALE' AND e.source_id = s.id
           AND e.source_event = 'POSTED'))
      + (SELECT count(*)::INT FROM public.sale_returns sr
         JOIN _js_base_returns b ON b.id = sr.id
         WHERE NOT EXISTS (
           SELECT 1 FROM public.journal_entries e
           WHERE e.source_type = 'SALE_RETURN' AND e.source_id = sr.id
             AND e.source_event = 'POSTED'))
      + (SELECT count(*)::INT FROM public.sale_voids sv
         JOIN _js_base_voids b ON b.id = sv.id
         WHERE NOT EXISTS (
           SELECT 1 FROM public.journal_entries se
           JOIN public.journal_entries rev
             ON rev.reverses_entry_id = se.entry_id
           WHERE se.source_type = 'SALE' AND se.source_id = sv.sale_id
             AND se.source_event = 'POSTED'
             AND rev.source_type = 'REVERSAL'))
      + (SELECT count(*)::INT FROM public.receivable_payments rp
         JOIN _js_base_payments b ON b.id = rp.id
         WHERE NOT EXISTS (
           SELECT 1 FROM public.journal_entries e
           WHERE e.source_type = 'RECEIVABLE_PAYMENT' AND e.source_id = rp.id
             AND e.source_event = 'POSTED'))
    ) AS missing
  ) z
) q;

SELECT pg_temp.catat(11,
  'Data lama DB berisi: invarian baseline benar (debit=kredit, saldo 1300=piutang, 4100-4200=penjualan neto)',
  'debit=kredit; saldo1300=outstanding; net_rev=sumber',
  q.aktual, q.ok)
FROM (
  SELECT format('debit=%s kredit=%s saldo1300=%s outstanding=%s rev_net=%s rev_src=%s',
    z.bd, z.bc, z.saldo, z.out, z.rev_net, z.rev_src) AS aktual,
    z.bd = z.bc AND z.saldo = z.out AND z.rev_net = z.rev_src AS ok
  FROM (
    SELECT
      (SELECT COALESCE(SUM(l.debit), 0)::BIGINT
       FROM public.journal_lines l
       JOIN _js_base_entries b ON b.entry_id = l.entry_id) AS bd,
      (SELECT COALESCE(SUM(l.credit), 0)::BIGINT
       FROM public.journal_lines l
       JOIN _js_base_entries b ON b.entry_id = l.entry_id) AS bc,
      (SELECT COALESCE(SUM(l.debit - l.credit), 0)::BIGINT
       FROM public.journal_lines l
       JOIN _js_base_entries b ON b.entry_id = l.entry_id
       JOIN public.accounts a ON a.account_id = l.account_id
       WHERE a.code = '1300') AS saldo,
      (SELECT COALESCE(SUM(r.original_amount - r.paid_total - r.returned_total), 0)::BIGINT
       FROM public.receivables r
       JOIN _js_base_receivables b ON b.id = r.id) AS out,
      ((
        SELECT COALESCE(SUM(CASE WHEN a.code = '4100'
          THEN l.credit - l.debit ELSE 0 END), 0)::BIGINT
        FROM public.journal_lines l
        JOIN _js_base_entries b ON b.entry_id = l.entry_id
        JOIN public.accounts a ON a.account_id = l.account_id
      ) - (
        SELECT COALESCE(SUM(CASE WHEN a.code = '4200'
          THEN l.debit - l.credit ELSE 0 END), 0)::BIGINT
        FROM public.journal_lines l
        JOIN _js_base_entries b ON b.entry_id = l.entry_id
        JOIN public.accounts a ON a.account_id = l.account_id
      )) AS rev_net,
      ((
        SELECT COALESCE(SUM(s.total_exact), 0)::BIGINT
        FROM public.sales s
        JOIN _js_base_sales b ON b.id = s.id
        WHERE s.status = 'POSTED'
      ) - (
        SELECT COALESCE(SUM(sri.refund_amount), 0)::BIGINT
        FROM public.sale_return_items sri
        JOIN public.sale_returns sr ON sr.id = sri.return_id
        JOIN public.sales s ON s.id = sr.sale_id
        JOIN _js_base_sales b ON b.id = s.id
        JOIN _js_base_returns br ON br.id = sr.id
        WHERE s.status = 'POSTED'
      )) AS rev_src
  ) z
) q;

-- ---------------------------------------------------------------------------
-- Skenario 12: ACL builder internal + RPC baca keuangan tetap AUTH2 bagi kasir.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(12,
  'ACL: fn_jrn_post_sale/sale_return/sale_void/receivable_payment, fn_journal_backfill_sales, fn_jrn_sales_trigger, fn_jrn_flush_sale_trigger tidak dapat dieksekusi PUBLIC/anon/authenticated/service_role',
  'privilege=false untuk 7 fungsi x 4 role; tanpa grant',
  q.aktual, q.ok)
FROM (
  SELECT format('public_post=%s public_ret=%s public_void=%s public_pay=%s public_bf=%s public_trg=%s public_fl=%s; leaks=%s',
    has_function_privilege('public', 'public.fn_jrn_post_sale(uuid)', 'EXECUTE'),
    has_function_privilege('public', 'public.fn_jrn_post_sale_return(uuid)', 'EXECUTE'),
    has_function_privilege('public', 'public.fn_jrn_post_sale_void(uuid)', 'EXECUTE'),
    has_function_privilege('public', 'public.fn_jrn_post_receivable_payment(uuid)', 'EXECUTE'),
    has_function_privilege('public', 'public.fn_journal_backfill_sales()', 'EXECUTE'),
    has_function_privilege('public', 'public.fn_jrn_sales_trigger()', 'EXECUTE'),
    has_function_privilege('public', 'public.fn_jrn_flush_sale_trigger()', 'EXECUTE'),
    (SELECT count(*)::INT FROM (
      SELECT r.rolname, f.sig
      FROM (VALUES ('anon'), ('authenticated'), ('service_role')) AS r(rolname)
      CROSS JOIN (VALUES
        ('public.fn_jrn_post_sale(uuid)'),
        ('public.fn_jrn_post_sale_return(uuid)'),
        ('public.fn_jrn_post_sale_void(uuid)'),
        ('public.fn_jrn_post_receivable_payment(uuid)'),
        ('public.fn_journal_backfill_sales()'),
        ('public.fn_jrn_sales_trigger()'),
        ('public.fn_jrn_flush_sale_trigger()')) AS f(sig)
      WHERE EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r.rolname)
        AND has_function_privilege(r.rolname, f.sig, 'EXECUTE')
    ) leak)) AS aktual,
    NOT has_function_privilege('public', 'public.fn_jrn_post_sale(uuid)', 'EXECUTE')
    AND NOT has_function_privilege('public', 'public.fn_jrn_post_sale_return(uuid)', 'EXECUTE')
    AND NOT has_function_privilege('public', 'public.fn_jrn_post_sale_void(uuid)', 'EXECUTE')
    AND NOT has_function_privilege('public', 'public.fn_jrn_post_receivable_payment(uuid)', 'EXECUTE')
    AND NOT has_function_privilege('public', 'public.fn_journal_backfill_sales()', 'EXECUTE')
    AND NOT has_function_privilege('public', 'public.fn_jrn_sales_trigger()', 'EXECUTE')
    AND NOT has_function_privilege('public', 'public.fn_jrn_flush_sale_trigger()', 'EXECUTE')
    AND (SELECT count(*)::INT FROM (
      SELECT r.rolname, f.sig
      FROM (VALUES ('anon'), ('authenticated'), ('service_role')) AS r(rolname)
      CROSS JOIN (VALUES
        ('public.fn_jrn_post_sale(uuid)'),
        ('public.fn_jrn_post_sale_return(uuid)'),
        ('public.fn_jrn_post_sale_void(uuid)'),
        ('public.fn_jrn_post_receivable_payment(uuid)'),
        ('public.fn_journal_backfill_sales()'),
        ('public.fn_jrn_sales_trigger()'),
        ('public.fn_jrn_flush_sale_trigger()')) AS f(sig)
      WHERE EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r.rolname)
        AND has_function_privilege(r.rolname, f.sig, 'EXECUTE')
    ) leak) = 0 AS ok
) q;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'OWNER'));
INSERT INTO _js_values (key, value)
SELECT 'acl_auth_post', pg_temp.js_try(format(
  'SELECT public.fn_jrn_post_sale(%L)', (SELECT value FROM _js_values WHERE key = 's1')));
INSERT INTO _js_values (key, value)
SELECT 'acl_auth_bf', pg_temp.js_try('SELECT public.fn_journal_backfill_sales()');
INSERT INTO _js_values (key, value)
SELECT 'acl_auth_sale', public.sale_create(
  jsonb_build_array(pg_temp.js_line(
    (SELECT value::UUID FROM _js_values WHERE key = 'p1'),
    (SELECT value::UUID FROM _js_values WHERE key = 'u_kg'), '1')),
  NULL, '{"cash_received":10000}'::JSONB, NULL, gen_random_uuid(),
  NULL, NULL)::TEXT;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_sales, public.trg_jrn_after_sale_returns, public.trg_jrn_after_sale_voids, public.trg_jrn_after_receivable_payments DEFERRED;

SELECT pg_temp.catat(12,
  'authenticated tetap bisa RPC lama sale_create setelah trigger jurnal terpasang; panggilan langsung builder internal ditolak 42501',
  'post=42501; backfill=42501; sale_create_ok=true; jurnal SALE baru=1',
  q.aktual, q.ok)
FROM (
  SELECT format('post=%s; backfill=%s; sale_create_ok=%s; jurnal_sale=%s',
    (SELECT value FROM _js_values WHERE key = 'acl_auth_post'),
    (SELECT value FROM _js_values WHERE key = 'acl_auth_bf'),
    (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'acl_auth_sale'),
    (SELECT count(*)::INT FROM public.journal_entries e
     WHERE e.source_type = 'SALE' AND e.source_event = 'POSTED'
       AND e.source_id = ((SELECT value::JSONB #>> '{data,sale_id}'
                           FROM _js_values WHERE key = 'acl_auth_sale')::UUID))) AS aktual,
    split_part((SELECT value FROM _js_values WHERE key = 'acl_auth_post'), '|', 1) = '42501'
    AND split_part((SELECT value FROM _js_values WHERE key = 'acl_auth_bf'), '|', 1) = '42501'
    AND (SELECT value::JSONB ->> 'ok' FROM _js_values WHERE key = 'acl_auth_sale') = 'true'
    AND (SELECT count(*)::INT FROM public.journal_entries e
         WHERE e.source_type = 'SALE' AND e.source_event = 'POSTED'
           AND e.source_id = ((SELECT value::JSONB #>> '{data,sale_id}'
                               FROM _js_values WHERE key = 'acl_auth_sale')::UUID)) = 1 AS ok
) q;

RESET ROLE;
SET LOCAL ROLE anon;
SELECT pg_temp.set_claims('00000000-0000-0000-0000-000000000000'::UUID);
INSERT INTO _js_values (key, value)
SELECT 'acl_anon_post', pg_temp.js_try(format(
  'SELECT public.fn_jrn_post_sale(%L)', (SELECT value FROM _js_values WHERE key = 's1')));
INSERT INTO _js_values (key, value)
SELECT 'acl_anon_bf', pg_temp.js_try('SELECT public.fn_journal_backfill_sales()');
RESET ROLE;

SELECT pg_temp.catat(12,
  'anon ditolak 42501 saat memanggil fn_jrn_post_sale dan fn_journal_backfill_sales',
  'post=42501; backfill=42501',
  q.aktual, q.ok)
FROM (
  SELECT format('post=%s; backfill=%s',
    (SELECT value FROM _js_values WHERE key = 'acl_anon_post'),
    (SELECT value FROM _js_values WHERE key = 'acl_anon_bf')) AS aktual,
    split_part((SELECT value FROM _js_values WHERE key = 'acl_anon_post'), '|', 1) = '42501'
    AND split_part((SELECT value FROM _js_values WHERE key = 'acl_anon_bf'), '|', 1) = '42501' AS ok
) q;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _js_fixture WHERE label = 'CASHIER'));
INSERT INTO _js_values (key, value) VALUES
  ('cashier_jl', public.journal_list()::TEXT),
  ('cashier_jg', public.journal_get(
    pg_temp.js_entry('SALE',
      (SELECT value::UUID FROM _js_values WHERE key = 's1'), 'POSTED')
  )::TEXT),
  ('cashier_al', public.account_list()::TEXT),
  ('cashier_tb', public.trial_balance(NULL)::TEXT),
  ('cashier_ld', public.account_ledger('1100', DATE '2026-01-01', DATE '2026-12-31')::TEXT);
RESET ROLE;

SELECT pg_temp.catat(12,
  'Kasir (authenticated) tetap ditolak AUTH2 pada RPC baca keuangan: journal_list, journal_get, account_list, trial_balance, account_ledger',
  'kelima RPC ok=false code=AUTH2',
  q.aktual, q.ok)
FROM (
  SELECT format('jl=%s jg=%s al=%s tb=%s ld=%s',
    (SELECT value::JSONB ->> 'code' FROM _js_values WHERE key = 'cashier_jl'),
    (SELECT value::JSONB ->> 'code' FROM _js_values WHERE key = 'cashier_jg'),
    (SELECT value::JSONB ->> 'code' FROM _js_values WHERE key = 'cashier_al'),
    (SELECT value::JSONB ->> 'code' FROM _js_values WHERE key = 'cashier_tb'),
    (SELECT value::JSONB ->> 'code' FROM _js_values WHERE key = 'cashier_ld')) AS aktual,
    (SELECT bool_and(value::JSONB ->> 'code' = 'AUTH2')
     FROM _js_values
     WHERE key IN ('cashier_jl','cashier_jg','cashier_al','cashier_tb','cashier_ld')) AS ok
) q;

-- ---------------------------------------------------------------------------
-- RINGKASAN
-- ---------------------------------------------------------------------------
SELECT 199, 'RINGKASAN', '0 gagal',
  format('%s lulus, %s gagal, %s total',
    count(*) FILTER (WHERE lulus),
    count(*) FILTER (WHERE lulus IS DISTINCT FROM TRUE),
    count(*)),
  count(*) FILTER (WHERE lulus IS DISTINCT FROM TRUE) = 0 AND count(*) > 0
FROM pg_temp._verifikasi
WHERE urut < 199;

SELECT urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus
FROM pg_temp._verifikasi ORDER BY urut;

RESET ROLE;
ROLLBACK;
