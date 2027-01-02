-- ============================================================================
-- supabase/verify/journal_purchasing_cash_verify.sql
-- Tahap 9b-2: verifikasi jurnal otomatis PEMBELIAN, BAYAR SUPPLIER,
-- RETUR SUPPLIER, dan KAS LACI + backfill.
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- Reuse profil OWNER/ADMIN/CASHIER yang sudah ada; data lama disnapshot
-- sebelum fixture dan wajib utuh. Nilai diharapkan dihitung dari TABEL SUMBER
-- (purchases, supplier_payments, purchase_returns, cash_movements,
-- cash_sessions), bukan dari jurnal.
--
-- Constraint trigger jurnal bersifat DEFERRABLE INITIALLY DEFERRED. Fixture
-- ditulis dengan mode deferred, lalu dipaksa berjalan dengan
-- SET CONSTRAINTS ... IMMEDIATE setelah seluruh baris sumber lengkap.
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
CREATE TEMP TABLE _jc_fixture (
  label TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _jc_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

-- Snapshot data lama (sebelum fixture) untuk skenario data berisi.
CREATE TEMP TABLE _jc_base_purchases (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _jc_base_supplier_payments (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _jc_base_purchase_returns (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _jc_base_cash_movements (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _jc_base_cash_sessions (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _jc_base_entries (entry_id UUID PRIMARY KEY) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _jc_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE, DELETE ON _jc_values TO authenticated, anon;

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

CREATE OR REPLACE FUNCTION pg_temp.jc_line(
  p_product UUID, p_unit UUID, p_quantity TEXT, p_unit_price BIGINT DEFAULT 0
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product, 'unit_id', p_unit, 'quantity', p_quantity,
    'unit_price', p_unit_price)
$$;

CREATE OR REPLACE FUNCTION pg_temp.jc_return_item(
  p_purchase_item_id UUID, p_quantity TEXT, p_base TEXT DEFAULT NULL
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'purchase_item_id', p_purchase_item_id,
    'quantity', p_quantity,
    'base_quantity', COALESCE(p_base, p_quantity))
$$;

CREATE OR REPLACE FUNCTION pg_temp.jc_entry(
  p_source_type TEXT, p_source_id UUID, p_event TEXT DEFAULT 'POSTED'
)
RETURNS UUID LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT entry_id FROM public.journal_entries
  WHERE source_type = p_source_type AND source_id = p_source_id
    AND source_event = p_event
  LIMIT 1
$$;

CREATE OR REPLACE FUNCTION pg_temp.jc_meta_ok(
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

CREATE OR REPLACE FUNCTION pg_temp.jc_purchase_expected(p_purchase UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_p public.purchases%ROWTYPE;
BEGIN
  SELECT * INTO v_p FROM public.purchases WHERE id = p_purchase;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN jsonb_build_array(
    jsonb_build_object('code','1200','debit',v_p.total,'credit',0),
    jsonb_build_object('code','2100','debit',0,'credit',v_p.total)
  );
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp.jc_supplier_payment_expected(p_payment UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_sp public.supplier_payments%ROWTYPE;
BEGIN
  SELECT * INTO v_sp FROM public.supplier_payments WHERE id = p_payment;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN jsonb_build_array(
    jsonb_build_object('code','2100','debit',v_sp.amount,'credit',0),
    jsonb_build_object('code',
      CASE WHEN v_sp.method = 'CASH' THEN '1110' ELSE '1120' END,
      'debit',0,'credit',v_sp.amount)
  );
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp.jc_purchase_return_expected(p_return UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_pr public.purchase_returns%ROWTYPE;
  v_lines JSONB := '[]'::JSONB;
BEGIN
  SELECT * INTO v_pr FROM public.purchase_returns WHERE id = p_return;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF v_pr.payable_reduction > 0 THEN
    v_lines := v_lines || jsonb_build_object('code','2100','debit',v_pr.payable_reduction,'credit',0);
  END IF;
  IF v_pr.refund_received > 0 THEN
    v_lines := v_lines || jsonb_build_object('code','1110','debit',v_pr.refund_received,'credit',0);
  END IF;
  IF v_pr.total_value > 0 THEN
    v_lines := v_lines || jsonb_build_object('code','1200','debit',0,'credit',v_pr.total_value);
  END IF;
  RETURN v_lines;
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp.jc_cash_movement_expected(p_movement UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_cm public.cash_movements%ROWTYPE;
BEGIN
  SELECT * INTO v_cm FROM public.cash_movements WHERE id = p_movement;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF v_cm.kind IN ('OPENING_FLOAT','FLOAT_ADDITION') THEN
    RETURN jsonb_build_array(
      jsonb_build_object('code','1100','debit',v_cm.amount,'credit',0),
      jsonb_build_object('code','1110','debit',0,'credit',v_cm.amount)
    );
  ELSIF v_cm.kind = 'EXPENSE' THEN
    RETURN jsonb_build_array(
      jsonb_build_object('code','6100','debit',v_cm.amount,'credit',0),
      jsonb_build_object('code','1100','debit',0,'credit',v_cm.amount)
    );
  END IF;
  RETURN '[]'::JSONB;
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp.jc_cash_session_close_expected(p_session UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_cs public.cash_sessions%ROWTYPE;
  v_lines JSONB := '[]'::JSONB;
BEGIN
  SELECT * INTO v_cs FROM public.cash_sessions WHERE id = p_session;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF v_cs.difference < 0 THEN
    v_lines := v_lines || jsonb_build_object('code','5300','debit',abs(v_cs.difference),'credit',0);
    v_lines := v_lines || jsonb_build_object('code','1100','debit',0,'credit',abs(v_cs.difference));
  ELSIF v_cs.difference > 0 THEN
    v_lines := v_lines || jsonb_build_object('code','1100','debit',v_cs.difference,'credit',0);
    v_lines := v_lines || jsonb_build_object('code','5300','debit',0,'credit',v_cs.difference);
  END IF;
  IF v_cs.counted_amount > 0 THEN
    v_lines := v_lines || jsonb_build_object('code','1110','debit',v_cs.counted_amount,'credit',0);
    v_lines := v_lines || jsonb_build_object('code','1100','debit',0,'credit',v_cs.counted_amount);
  END IF;
  RETURN v_lines;
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp.jc_lines_match(p_entry UUID, p_expected JSONB)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT
    (SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'code', a.code, 'debit', l.debit, 'credit', l.credit
      ) ORDER BY a.code, l.debit, l.credit), '[]'::JSONB)
     FROM public.journal_lines l
     JOIN public.accounts a ON a.account_id = l.account_id
     WHERE l.entry_id = p_entry)
    IS NOT DISTINCT FROM
    (SELECT COALESCE(jsonb_agg(x ORDER BY x ->> 'code',
      (x ->> 'debit')::bigint, (x ->> 'credit')::bigint), '[]'::JSONB)
     FROM jsonb_array_elements(p_expected) x
     WHERE x IS NOT NULL AND jsonb_typeof(x) = 'object'
       AND (x ->> 'code') IS NOT NULL)
$$;

CREATE OR REPLACE FUNCTION pg_temp.jc_entry_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.journal_entries
$$;
CREATE OR REPLACE FUNCTION pg_temp.jc_line_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.journal_lines
$$;

-- Helper: ambil id sesi kas OPEN milik OWNER, atau NULL bila tidak ada.
CREATE OR REPLACE FUNCTION pg_temp.jc_owner_open_session()
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_owner UUID := (SELECT user_id FROM _jc_fixture WHERE label = 'OWNER');
BEGIN
  RETURN (
    SELECT id FROM public.cash_sessions
    WHERE opened_by = v_owner AND status = 'OPEN'
    ORDER BY opened_at ASC, id ASC
    LIMIT 1
  );
END;
$$;

GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.set_claims(UUID, INTEGER) TO authenticated, anon;
GRANT EXECUTE ON FUNCTION pg_temp.js_try(TEXT) TO authenticated, anon;
GRANT EXECUTE ON FUNCTION pg_temp.jc_entry(TEXT, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.jc_meta_ok(UUID, TEXT, UUID, TEXT, DATE, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.jc_purchase_expected(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.jc_supplier_payment_expected(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.jc_purchase_return_expected(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.jc_cash_movement_expected(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.jc_cash_session_close_expected(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.jc_lines_match(UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.jc_entry_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.jc_line_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.jc_owner_open_session() TO authenticated;

-- ---------------------------------------------------------------------------
-- Fixture pengguna: pakai ulang profil OWNER/ADMIN/CASHIER yang sudah ada;
-- buat bila belum ada. PIN uji hanya di dalam transaksi yang di-ROLLBACK.
-- ---------------------------------------------------------------------------
DO $fixtures$
DECLARE
  v_label TEXT;
  v_uid UUID;
  v_role_id UUID;
BEGIN
  FOREACH v_label IN ARRAY ARRAY['OWNER','ADMIN','CASHIER'] LOOP
    SELECT user_id INTO v_uid FROM public.profiles
    WHERE role_code = v_label ORDER BY user_id LIMIT 1;
    IF v_uid IS NULL THEN
      v_uid := gen_random_uuid();
      INSERT INTO auth.users (id, email, created_at, updated_at)
      VALUES (v_uid, 'jc9b2-' || lower(v_label) || '-'
        || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid',
        now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_label;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_label, 'Tahap 9b-2 ' || v_label, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _jc_fixture VALUES (v_label, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

UPDATE public.user_credentials
SET pin_hash = NULL, pin_failed_attempts = 0, pin_locked_until = NULL,
    pin_updated_at = NULL
WHERE user_id IN (SELECT user_id FROM _jc_fixture);

UPDATE public.cashier_session_guard SET active_session_id = NULL WHERE id = true;
UPDATE public.cashier_sessions
SET status = 'REVOKED', ended_at = clock_timestamp(), revocation_reason = 'verifier 9b-2'
WHERE status = 'ACTIVE';

INSERT INTO _jc_values (key, value) VALUES
  ('prefix', 'jc9b2-' || replace(gen_random_uuid()::TEXT, '-', ''));

-- PIN uji per profil.
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'OWNER'), 0);
SELECT public.pin_set('402917', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'ADMIN'), 0);
SELECT public.pin_set('685230', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'CASHIER'), 0);
SELECT public.pin_set('731854', NULL);
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Master data: satuan, kategori, produk, HPP, harga, supplier, batch stok,
-- dan sesi kas OPEN (milik OWNER). Semua lewat RPC sebagai ADMIN/OWNER.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'ADMIN'), 0);

INSERT INTO _jc_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _jc_values WHERE key = 'prefix') || '-kg',
  'Kilogram 9b2', true, true, NULL) AS j) q;

INSERT INTO _jc_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _jc_values WHERE key = 'prefix') || '-Cat',
  NULL, true, NULL) AS j) q;

DO $prods$
DECLARE
  r RECORD;
  v_res JSONB;
  v_pid UUID;
  v_cat UUID := (SELECT value::UUID FROM _jc_values WHERE key = 'cat');
  v_unit UUID := (SELECT value::UUID FROM _jc_values WHERE key = 'u_kg');
  v_prefix TEXT := (SELECT value FROM _jc_values WHERE key = 'prefix');
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('pa', 'Beras 9b2', 10000::BIGINT, 4000::BIGINT),
    ('pb', 'Gula 9b2', 12300::BIGINT, 4000::BIGINT),
    ('pc', 'Minyak 9b2', 20000::BIGINT, 5000::BIGINT)
  ) AS t(key, nama, harga, hpp) LOOP
    v_res := public.master_product_create(
      v_prefix || ' ' || r.nama, v_cat, v_unit, v_unit, v_unit, 0, NULL);
    v_pid := (v_res #>> '{data,id}')::UUID;
    INSERT INTO _jc_values (key, value) VALUES (r.key, v_pid::TEXT);
    PERFORM public.master_cost_set(v_pid, r.hpp, 'fixture 9b2');
    PERFORM public.master_price_set(v_pid, 'NORMAL', v_unit, NULL, r.harga, 'fixture 9b2');
  END LOOP;
END;
$prods$;

-- Supplier.
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'ADMIN'), 0);
INSERT INTO _jc_values (key, value)
SELECT 'sup_a', j #>> '{data,id}'
FROM (SELECT public.master_supplier_upsert(
  'CV Jaya 9b2', NULL, NULL, NULL, NULL, true, NULL) AS j) q;
INSERT INTO _jc_values (key, value)
SELECT 'sup_b', j #>> '{data,id}'
FROM (SELECT public.master_supplier_upsert(
  'Toko Sejahtera 9b2', NULL, NULL, NULL, NULL, true, NULL) AS j) q;

-- Lokasi STORE.
INSERT INTO _jc_values (key, value)
SELECT 'loc_store', id::TEXT FROM public.stock_locations WHERE code = 'STORE';

-- Batch stok awal di Toko (lewat stock_apply GUC agar saldo cukup untuk retur).
RESET ROLE;
DO $batches$
DECLARE
  r RECORD;
  v_id UUID;
  v_store UUID := (SELECT value::UUID FROM _jc_values WHERE key = 'loc_store');
  v_admin UUID := (SELECT user_id FROM _jc_fixture WHERE label = 'ADMIN');
BEGIN
  PERFORM set_config('app.stock_apply', 'on', true);
  FOR r IN SELECT * FROM (VALUES
    ('ba', 'pa', 4000::BIGINT, 30.000::NUMERIC),
    ('bb', 'pb', 4000::BIGINT, 20.000::NUMERIC),
    ('bc', 'pc', 5000::BIGINT, 15.000::NUMERIC)
  ) AS t(key, pkey, cost, qty) LOOP
    INSERT INTO public.inventory_batches (
      batch_code, product_id, source, unit_cost, quantity_received,
      received_at, expires_at, status, created_by, updated_by)
    VALUES (
      'B9B2-' || upper(r.key),
      (SELECT value::UUID FROM _jc_values WHERE key = r.pkey),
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

-- Sesi kas OPEN milik OWNER. Di DB berisi, seed mungkin sudah memiliki 1 sesi
-- OPEN; pakai sesi tersebut. Di DB kosong, buat baru lewat cash_session_open.
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'OWNER'), 0);
-- Sesi kas OPEN milik OWNER. Di DB berisi, seed mungkin sudah memiliki 1 sesi
-- OPEN; pakai sesi tersebut. Di DB kosong, buat baru lewat cash_session_open.
INSERT INTO _jc_values (key, value)
SELECT 'k_cash_session', id::TEXT
FROM public.cash_sessions
WHERE status = 'OPEN'
ORDER BY opened_at ASC, id ASC
LIMIT 1
ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;
-- Jika tidak ada sesi OPEN, buat baru lewat cash_session_open.
INSERT INTO _jc_values (key, value)
SELECT 'r_cash_open', public.cash_session_open(
  '402917', 100000, gen_random_uuid(), NULL, NULL)::TEXT
WHERE NOT EXISTS (SELECT 1 FROM public.cash_sessions WHERE status = 'OPEN');
INSERT INTO _jc_values (key, value)
SELECT 'k_cash_session', COALESCE(
    (SELECT id FROM public.cash_sessions WHERE status = 'OPEN'
     ORDER BY opened_at ASC, id ASC LIMIT 1),
    (SELECT (value::JSONB #>> '{data,cash_session_id}')::UUID
     FROM _jc_values WHERE key = 'r_cash_open')
)::TEXT
ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;
RESET ROLE;

-- Snapshot data lama (setelah backfill migration, sebelum fixture verifier).
INSERT INTO _jc_base_purchases SELECT id FROM public.purchases;
INSERT INTO _jc_base_supplier_payments SELECT id FROM public.supplier_payments;
INSERT INTO _jc_base_purchase_returns SELECT id FROM public.purchase_returns;
INSERT INTO _jc_base_cash_movements SELECT id FROM public.cash_movements;
INSERT INTO _jc_base_cash_sessions SELECT id FROM public.cash_sessions;
INSERT INTO _jc_base_entries SELECT entry_id FROM public.journal_entries;

-- ============================================================================
-- Skenario 1: beli tunai lunas → PURCHASE + SUPPLIER_PAYMENT (Cr 1110).
--   pa 3 kg x 10000 = 30000, bayar 30000 tunai. HPP 3 x 4000 = 12000.
-- ============================================================================
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'ADMIN'), 0);
INSERT INTO _jc_values (key, value)
SELECT 'r_pur1', public.purchase_create(
  (SELECT value::UUID FROM _jc_values WHERE key = 'sup_a'),
  NULL, NULL, 'STORE', NULL,
  jsonb_build_array(pg_temp.jc_line(
    (SELECT value::UUID FROM _jc_values WHERE key = 'pa'),
    (SELECT value::UUID FROM _jc_values WHERE key = 'u_kg'), '3', 10000)),
  0, 30000, 'CASH', 'beli tunai lunas', gen_random_uuid())::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'pur1', value::JSONB #>> '{data,purchase_id}'
FROM _jc_values WHERE key = 'r_pur1';
-- Ambil id supplier_payment awal yang dibuat purchase_create (paid_total=total).
INSERT INTO _jc_values (key, value)
SELECT 'pay1', id::TEXT
FROM public.supplier_payments
WHERE purchase_id = (SELECT value::UUID FROM _jc_values WHERE key = 'pur1')
ORDER BY paid_at ASC, id ASC LIMIT 1;
SET CONSTRAINTS public.trg_jrn_after_purchases,
  public.trg_jrn_after_supplier_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_purchases,
  public.trg_jrn_after_supplier_payments DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(1,
  'PURCHASE tunai lunas: Dr 1200=30000, Cr 2100=30000; SUPPLIER_PAYMENT CASH: Dr 2100=30000, Cr 1110=30000; tanggal WIB & posted_by',
  'ok=true; pur_lines=true; pur_meta=true; pay_lines=true; pay_meta=true; total=30000; paid=30000',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s pur=%s pur_lines=%s pur_meta=%s pay=%s pay_lines=%s pay_meta=%s total=%s paid=%s',
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_pur1'),
    p.id IS NOT NULL AND pg_temp.jc_entry('PURCHASE', p.id, 'POSTED') IS NOT NULL,
    pg_temp.jc_lines_match(
      pg_temp.jc_entry('PURCHASE', p.id, 'POSTED'),
      pg_temp.jc_purchase_expected(p.id)),
    pg_temp.jc_meta_ok(
      pg_temp.jc_entry('PURCHASE', p.id, 'POSTED'), 'PURCHASE', p.id, 'POSTED',
      p.purchase_date, p.created_by, 'Pembelian '),
    sp.id IS NOT NULL AND pg_temp.jc_entry('SUPPLIER_PAYMENT', sp.id, 'POSTED') IS NOT NULL,
    pg_temp.jc_lines_match(
      pg_temp.jc_entry('SUPPLIER_PAYMENT', sp.id, 'POSTED'),
      pg_temp.jc_supplier_payment_expected(sp.id)),
    pg_temp.jc_meta_ok(
      pg_temp.jc_entry('SUPPLIER_PAYMENT', sp.id, 'POSTED'), 'SUPPLIER_PAYMENT', sp.id,
      'POSTED', (sp.paid_at AT TIME ZONE 'Asia/Jakarta')::DATE, sp.created_by,
      'Pembayaran supplier '),
    p.total, p.paid_total) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_pur1') = 'true'
    AND pg_temp.jc_entry('PURCHASE', p.id, 'POSTED') IS NOT NULL
    AND pg_temp.jc_lines_match(
      pg_temp.jc_entry('PURCHASE', p.id, 'POSTED'), pg_temp.jc_purchase_expected(p.id))
    AND pg_temp.jc_meta_ok(
      pg_temp.jc_entry('PURCHASE', p.id, 'POSTED'), 'PURCHASE', p.id, 'POSTED',
      p.purchase_date, p.created_by, 'Pembelian ')
    AND pg_temp.jc_entry('SUPPLIER_PAYMENT', sp.id, 'POSTED') IS NOT NULL
    AND pg_temp.jc_lines_match(
      pg_temp.jc_entry('SUPPLIER_PAYMENT', sp.id, 'POSTED'),
      pg_temp.jc_supplier_payment_expected(sp.id))
    AND pg_temp.jc_meta_ok(
      pg_temp.jc_entry('SUPPLIER_PAYMENT', sp.id, 'POSTED'), 'SUPPLIER_PAYMENT', sp.id,
      'POSTED', (sp.paid_at AT TIME ZONE 'Asia/Jakarta')::DATE, sp.created_by,
      'Pembayaran supplier ')
    AND p.total = 30000 AND p.paid_total = 30000
    AND sp.method = 'CASH' AND sp.amount = 30000 AS ok
  FROM public.purchases p
  JOIN public.supplier_payments sp ON sp.purchase_id = p.id
  WHERE p.id = (SELECT value::UUID FROM _jc_values WHERE key = 'pur1')
) q;

-- ============================================================================
-- Skenario 2: beli kredit → hanya PURCHASE, saldo 2100 naik.
--   pb 2 kg x 12300 = 24600, bayar 0.
-- ============================================================================
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'ADMIN'), 0);
INSERT INTO _jc_values (key, value)
SELECT 'r_pur2', public.purchase_create(
  (SELECT value::UUID FROM _jc_values WHERE key = 'sup_a'),
  NULL, NULL, 'STORE', NULL,
  jsonb_build_array(pg_temp.jc_line(
    (SELECT value::UUID FROM _jc_values WHERE key = 'pb'),
    (SELECT value::UUID FROM _jc_values WHERE key = 'u_kg'), '2', 12300)),
  0, 0, NULL, 'beli kredit', gen_random_uuid())::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'pur2',
  CASE WHEN (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_pur2') = 'true'
    THEN (SELECT value::JSONB #>> '{data,purchase_id}' FROM _jc_values WHERE key = 'r_pur2')
    ELSE NULL END;
SET CONSTRAINTS public.trg_jrn_after_purchases IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_purchases DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(2,
  'PURCHASE kredit: hanya jurnal PURCHASE (Dr 1200/Cr 2100), tidak ada SUPPLIER_PAYMENT; saldo 2100 naik',
  'ok=true; pur_lines=true; pur_meta=true; no_payment_jurnal=true; total=24600; paid=0',
  q.aktual, q.ok) FROM (
  SELECT format('ok=%s pur=%s pur_lines=%s pur_meta=%s no_pay=%s total=%s paid=%s pur2_null=%s',
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_pur2'),
    p.id IS NOT NULL AND pg_temp.jc_entry('PURCHASE', p.id, 'POSTED') IS NOT NULL,
    pg_temp.jc_lines_match(
      pg_temp.jc_entry('PURCHASE', p.id, 'POSTED'), pg_temp.jc_purchase_expected(p.id)),
    pg_temp.jc_meta_ok(
      pg_temp.jc_entry('PURCHASE', p.id, 'POSTED'), 'PURCHASE', p.id, 'POSTED',
      p.purchase_date, p.created_by, 'Pembelian '),
    NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      WHERE e.source_type = 'SUPPLIER_PAYMENT' AND e.source_event = 'POSTED'
        AND e.source_id IN (SELECT id FROM public.supplier_payments
                            WHERE purchase_id = p.id)),
    p.total, p.paid_total,
    (SELECT value::UUID FROM _jc_values WHERE key = 'pur2') IS NULL) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_pur2') = 'true'
    AND pg_temp.jc_entry('PURCHASE', p.id, 'POSTED') IS NOT NULL
    AND pg_temp.jc_lines_match(
      pg_temp.jc_entry('PURCHASE', p.id, 'POSTED'), pg_temp.jc_purchase_expected(p.id))
    AND pg_temp.jc_meta_ok(
      pg_temp.jc_entry('PURCHASE', p.id, 'POSTED'), 'PURCHASE', p.id, 'POSTED',
      p.purchase_date, p.created_by, 'Pembelian ')
    AND NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      WHERE e.source_type = 'SUPPLIER_PAYMENT' AND e.source_event = 'POSTED'
        AND e.source_id IN (SELECT id FROM public.supplier_payments
                            WHERE purchase_id = p.id))
    AND p.total = 24600 AND p.paid_total = 0
    AND (SELECT value::UUID FROM _jc_values WHERE key = 'pur2') IS NOT NULL AS ok
  FROM public.purchases p WHERE p.id = COALESCE(
    (SELECT value::UUID FROM _jc_values WHERE key = 'pur2'), '00000000-0000-0000-0000-000000000000'::UUID)
) q;

-- ============================================================================
-- Skenario 3: bayar sebagian lalu pelunasan.
--   pur2 (kredit 24600): bayar sebagian 5000 CASH lewat supplier_payment_record.
--   Buat pur4 kredit 20000 (sup_a), lalu supplier_payment_allocate
--   TRANSFER 25000 melunasi pur2 sisa + pur4 (beberapa pembelian, satu group).
-- ============================================================================
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'ADMIN'), 0);

-- pur4 kredit 20000 (sup_a, pa 2 kg x 10000).
INSERT INTO _jc_values (key, value)
SELECT 'r_pur4', public.purchase_create(
  (SELECT value::UUID FROM _jc_values WHERE key = 'sup_a'),
  NULL, NULL, 'STORE', NULL,
  jsonb_build_array(pg_temp.jc_line(
    (SELECT value::UUID FROM _jc_values WHERE key = 'pa'),
    (SELECT value::UUID FROM _jc_values WHERE key = 'u_kg'), '2', 10000)),
  0, 0, NULL, 'beli kredit sup_a', gen_random_uuid())::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'pur4', value::JSONB #>> '{data,purchase_id}'
FROM _jc_values WHERE key = 'r_pur4';
SET CONSTRAINTS public.trg_jrn_after_purchases IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_purchases DEFERRED;

-- Bayar sebagian pur2: 5000 CASH. Ambil pur2 fresh dari tabel sumber (bukan dari
-- nilai tersimpan) agar referensi selalu valid.
INSERT INTO _jc_values (key, value)
SELECT 'r_pay_part', public.supplier_payment_record(
  (SELECT id FROM public.purchases
   WHERE supplier_id = (SELECT value::UUID FROM _jc_values WHERE key = 'sup_a')
     AND paid_total = 0 AND total > 0
   ORDER BY purchase_date ASC, created_at ASC, id ASC
   LIMIT 1),
  5000, 'CASH', 'cicilan sebagian', gen_random_uuid())::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'pay_part', value::JSONB #>> '{data,payment_id}'
FROM _jc_values WHERE key = 'r_pay_part';
SET CONSTRAINTS public.trg_jrn_after_supplier_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_supplier_payments DEFERRED;

-- Pelunasan allocate TRANSFER 25000 ke sup_a: pur2 sisa 19600 (lunas) + pur4 5400.
INSERT INTO _jc_values (key, value)
SELECT 'r_alloc', public.supplier_payment_allocate(
  (SELECT value::UUID FROM _jc_values WHERE key = 'sup_a'),
  25000, 'TRANSFER', 'pelunasan campuran 2 pembelian', gen_random_uuid())::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'alloc_group', value::JSONB #>> '{data,payment_group_id}'
FROM _jc_values WHERE key = 'r_alloc';
SET CONSTRAINTS public.trg_jrn_after_supplier_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_supplier_payments DEFERRED;
RESET ROLE;

-- Debug: cetak error code bila RPC gagal.
INSERT INTO _jc_values (key, value)
SELECT 'pay_part_code',
  COALESCE((SELECT value::JSONB ->> 'code' FROM _jc_values WHERE key = 'r_pay_part'), '-')
  || '|' || COALESCE((SELECT value::JSONB ->> 'message' FROM _jc_values WHERE key = 'r_pay_part'), '-');
INSERT INTO _jc_values (key, value)
SELECT 'alloc_code',
  COALESCE((SELECT value::JSONB ->> 'code' FROM _jc_values WHERE key = 'r_alloc'), '-')
  || '|' || COALESCE((SELECT value::JSONB ->> 'message' FROM _jc_values WHERE key = 'r_alloc'), '-');

SELECT pg_temp.catat(3,
  'Bayar sebagian pur2 5000 CASH (Dr 2100/Cr 1110) lalu allocate TRANSFER 25000 ' ||
  'ke 2 pembelian sup_a (satu payment_group): tiap baris jurnal SUPPLIER_PAYMENT Cr 1110/1120',
  'pay_part_ok=true; alloc_ok=true; group=1; rows_group=2; jurnal_pay=3; lines ok; meta ok',
  q.aktual, q.ok) FROM (
  SELECT format('pay_part=%s(%s) alloc=%s(%s) group=%s rows_group=%s jurnal=%s lines=%s meta=%s',
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_pay_part'),
    (SELECT value FROM _jc_values WHERE key = 'pay_part_code'),
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_alloc'),
    (SELECT value FROM _jc_values WHERE key = 'alloc_code'),
    (SELECT count(DISTINCT payment_group_id)::INT FROM public.supplier_payments
     WHERE payment_group_id = (SELECT value::UUID FROM _jc_values WHERE key = 'alloc_group')),
    (SELECT count(*)::INT FROM public.supplier_payments
     WHERE payment_group_id = (SELECT value::UUID FROM _jc_values WHERE key = 'alloc_group')),
    (SELECT count(*)::INT FROM public.journal_entries e
     WHERE e.source_type = 'SUPPLIER_PAYMENT' AND e.source_event = 'POSTED'
       AND (
         e.source_id = (SELECT value::UUID FROM _jc_values WHERE key = 'pay_part')
         OR e.source_id IN (
           SELECT id FROM public.supplier_payments
           WHERE payment_group_id = (SELECT value::UUID FROM _jc_values WHERE key = 'alloc_group')))),
    NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      WHERE e.source_type = 'SUPPLIER_PAYMENT' AND e.source_event = 'POSTED'
        AND e.source_id = (SELECT value::UUID FROM _jc_values WHERE key = 'pay_part')
        AND NOT pg_temp.jc_lines_match(
          pg_temp.jc_entry('SUPPLIER_PAYMENT',
            (SELECT value::UUID FROM _jc_values WHERE key = 'pay_part'), 'POSTED'),
          pg_temp.jc_supplier_payment_expected(
            (SELECT value::UUID FROM _jc_values WHERE key = 'pay_part')))),
    NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      JOIN public.supplier_payments sp ON sp.id = e.source_id
      WHERE e.source_type = 'SUPPLIER_PAYMENT' AND e.source_event = 'POSTED'
        AND sp.payment_group_id = (SELECT value::UUID FROM _jc_values WHERE key = 'alloc_group')
        AND NOT pg_temp.jc_lines_match(
          pg_temp.jc_entry('SUPPLIER_PAYMENT', sp.id, 'POSTED'),
          pg_temp.jc_supplier_payment_expected(sp.id)))) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_pay_part') = 'true'
    AND (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_alloc') = 'true'
    AND (SELECT count(DISTINCT payment_group_id) FROM public.supplier_payments
         WHERE payment_group_id = (SELECT value::UUID FROM _jc_values WHERE key = 'alloc_group')) = 1
    AND (SELECT count(*) FROM public.supplier_payments
         WHERE payment_group_id = (SELECT value::UUID FROM _jc_values WHERE key = 'alloc_group')) = 2
    AND (SELECT count(*)::INT FROM public.journal_entries e
         WHERE e.source_type = 'SUPPLIER_PAYMENT' AND e.source_event = 'POSTED'
           AND (
             e.source_id = (SELECT value::UUID FROM _jc_values WHERE key = 'pay_part')
             OR e.source_id IN (
               SELECT id FROM public.supplier_payments
               WHERE payment_group_id = (SELECT value::UUID FROM _jc_values WHERE key = 'alloc_group')))) = 3
    AND NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      WHERE e.source_type = 'SUPPLIER_PAYMENT' AND e.source_event = 'POSTED'
        AND e.source_id = (SELECT value::UUID FROM _jc_values WHERE key = 'pay_part')
        AND NOT pg_temp.jc_lines_match(
          pg_temp.jc_entry('SUPPLIER_PAYMENT',
            (SELECT value::UUID FROM _jc_values WHERE key = 'pay_part'), 'POSTED'),
          pg_temp.jc_supplier_payment_expected(
            (SELECT value::UUID FROM _jc_values WHERE key = 'pay_part'))))
    AND NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      JOIN public.supplier_payments sp ON sp.id = e.source_id
      WHERE e.source_type = 'SUPPLIER_PAYMENT' AND e.source_event = 'POSTED'
        AND sp.payment_group_id = (SELECT value::UUID FROM _jc_values WHERE key = 'alloc_group')
        AND NOT pg_temp.jc_lines_match(
          pg_temp.jc_entry('SUPPLIER_PAYMENT', sp.id, 'POSTED'),
          pg_temp.jc_supplier_payment_expected(sp.id))) AS ok
) q;

-- ============================================================================
-- Skenario 4a: retur kurangi utang saja (payable_reduction > 0, refund = 0).
--   pur2 sisa utang setelah bayar = 24600 - 5000 - 15000 = 4600.
--   Retur 1 kg pb dari pur2: nilai retur 4000 (HPP), payable_reduction 4000,
--   refund_received 0. → Cr 1200 4000, Dr 2100 4000.
-- ============================================================================
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'ADMIN'), 0);
-- Ambil purchase_item_id pb dari pur2.
INSERT INTO _jc_values (key, value)
SELECT 'pi_pb_pur2', id::TEXT
FROM public.purchase_items
WHERE purchase_id = (SELECT value::UUID FROM _jc_values WHERE key = 'pur2')
  AND product_id = (SELECT value::UUID FROM _jc_values WHERE key = 'pb')
LIMIT 1;
INSERT INTO _jc_values (key, value)
SELECT 'r_ret4a', public.purchase_return_create(
  (SELECT value::UUID FROM _jc_values WHERE key = 'pur2'),
  jsonb_build_array(pg_temp.jc_return_item(
    (SELECT value::UUID FROM _jc_values WHERE key = 'pi_pb_pur2'), '1')),
  'retur kurangi utang', gen_random_uuid())::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'ret4a', value::JSONB #>> '{data,return_id}'
FROM _jc_values WHERE key = 'r_ret4a';
SET CONSTRAINTS public.trg_jrn_after_purchase_returns IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_purchase_returns DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(4,
  'PURCHASE_RETURN 4a kurangi utang: Cr 1200=total_value, Dr 2100=payable_reduction, ' ||
  'Dr 1110=refund_received(0 → baris diabaikan); tanggal returned_at & returned_by',
  'ok=true; ret_lines=true; ret_meta=true; payable=4000; refund=0; total_value=4000',
  q.aktual, q.ok) FROM (
  SELECT format('ok=%s ret=%s ret_lines=%s ret_meta=%s pay=%s ref=%s tv=%s',
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_ret4a'),
    pr.id IS NOT NULL AND pg_temp.jc_entry('PURCHASE_RETURN', pr.id, 'POSTED') IS NOT NULL,
    pg_temp.jc_lines_match(
      pg_temp.jc_entry('PURCHASE_RETURN', pr.id, 'POSTED'),
      pg_temp.jc_purchase_return_expected(pr.id)),
    pg_temp.jc_meta_ok(
      pg_temp.jc_entry('PURCHASE_RETURN', pr.id, 'POSTED'), 'PURCHASE_RETURN', pr.id,
      'POSTED', (pr.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE, pr.returned_by,
      'Retur supplier '),
    pr.payable_reduction, pr.refund_received, pr.total_value) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_ret4a') = 'true'
    AND pg_temp.jc_entry('PURCHASE_RETURN', pr.id, 'POSTED') IS NOT NULL
    AND pg_temp.jc_lines_match(
      pg_temp.jc_entry('PURCHASE_RETURN', pr.id, 'POSTED'),
      pg_temp.jc_purchase_return_expected(pr.id))
    AND pg_temp.jc_meta_ok(
      pg_temp.jc_entry('PURCHASE_RETURN', pr.id, 'POSTED'), 'PURCHASE_RETURN', pr.id,
      'POSTED', (pr.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE, pr.returned_by,
      'Retur supplier ')
    AND pr.payable_reduction = 0 AND pr.refund_received = pr.total_value AS ok
  FROM public.purchase_returns pr WHERE pr.id = (SELECT value::UUID FROM _jc_values WHERE key = 'ret4a')
) q;

-- ============================================================================
-- Skenario 4b: retur dengan refund_received (Dr 1110).
--   pur1 sudah lunas (paid_total=total=30000). Sisa utang = 0.
--   Retur 1 kg pa dari pur1: nilai 4000, payable_reduction = 0,
--   refund_received = 4000. → Cr 1200 4000, Dr 1110 4000.
-- ============================================================================
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'ADMIN'), 0);
INSERT INTO _jc_values (key, value)
SELECT 'pi_pa_pur1', id::TEXT
FROM public.purchase_items
WHERE purchase_id = (SELECT value::UUID FROM _jc_values WHERE key = 'pur1')
  AND product_id = (SELECT value::UUID FROM _jc_values WHERE key = 'pa')
LIMIT 1;
INSERT INTO _jc_values (key, value)
SELECT 'r_ret4b', public.purchase_return_create(
  (SELECT value::UUID FROM _jc_values WHERE key = 'pur1'),
  jsonb_build_array(pg_temp.jc_return_item(
    (SELECT value::UUID FROM _jc_values WHERE key = 'pi_pa_pur1'), '1')),
  'retur dengan refund tunai', gen_random_uuid())::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'ret4b', value::JSONB #>> '{data,return_id}'
FROM _jc_values WHERE key = 'r_ret4b';
SET CONSTRAINTS public.trg_jrn_after_purchase_returns IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_purchase_returns DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(5,
  'PURCHASE_RETURN 4b refund: Cr 1200=total_value 4000, Dr 1110=refund_received 4000, ' ||
  'Dr 2100=payable_reduction 0 (baris diabaikan); asumsi Kas Utama 1110',
  'ok=true; ret_lines=true; ret_meta=true; payable=0; refund=4000; total_value=4000',
  q.aktual, q.ok) FROM (
  SELECT format('ok=%s ret=%s ret_lines=%s ret_meta=%s pay=%s ref=%s tv=%s',
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_ret4b'),
    pr.id IS NOT NULL AND pg_temp.jc_entry('PURCHASE_RETURN', pr.id, 'POSTED') IS NOT NULL,
    pg_temp.jc_lines_match(
      pg_temp.jc_entry('PURCHASE_RETURN', pr.id, 'POSTED'),
      pg_temp.jc_purchase_return_expected(pr.id)),
    pg_temp.jc_meta_ok(
      pg_temp.jc_entry('PURCHASE_RETURN', pr.id, 'POSTED'), 'PURCHASE_RETURN', pr.id,
      'POSTED', (pr.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE, pr.returned_by,
      'Retur supplier '),
    pr.payable_reduction, pr.refund_received, pr.total_value) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_ret4b') = 'true'
    AND pg_temp.jc_entry('PURCHASE_RETURN', pr.id, 'POSTED') IS NOT NULL
    AND pg_temp.jc_lines_match(
      pg_temp.jc_entry('PURCHASE_RETURN', pr.id, 'POSTED'),
      pg_temp.jc_purchase_return_expected(pr.id))
    AND pg_temp.jc_meta_ok(
      pg_temp.jc_entry('PURCHASE_RETURN', pr.id, 'POSTED'), 'PURCHASE_RETURN', pr.id,
      'POSTED', (pr.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE, pr.returned_by,
      'Retur supplier ')
    AND pr.payable_reduction = 0 AND pr.refund_received = pr.total_value AS ok
  FROM public.purchase_returns pr WHERE pr.id = (SELECT value::UUID FROM _jc_values WHERE key = 'ret4b')
) q;

-- ============================================================================
-- Skenario 5: OPENING_FLOAT/FLOAT_ADDITION/EXPENSE berjurnal; sale tunai &
-- piutang tunai 9b-1 tidak dobel (kind SALE_CASH/RECEIVABLE_CASH dilewati).
--   OPENING_FLOAT 100000 sudah dari buka sesi (dijurnal trigger). Tambah
--   FLOAT_ADDITION 50000 (dengan approval) dan EXPENSE 10000.
--   Buat sale tunai kecil 10000: jurnal SALE sudah ada (9b-1), tidak ada
--   jurnal CASH_MOVEMENT duplikat untuk SALE_CASH.
-- ============================================================================
-- 1. Buat cashier session untuk CASHIER (digunakan sale tunai).
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'CASHIER'), 0);
INSERT INTO _jc_values (key, value)
SELECT 'r_cs_a1', public.cashier_session_open(
  'jc9b2-dev-cs-' || substr(gen_random_uuid()::TEXT, 1, 8),
  'Verify 9b2 CS', 'ua', 'sql')::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'k_cashier_session', value::JSONB #>> '{data,session_id}'
FROM _jc_values WHERE key = 'r_cs_a1';
INSERT INTO _jc_values (key, value)
SELECT 'k_cashier_session_epoch', value::JSONB #>> '{data,epoch}'
FROM _jc_values WHERE key = 'r_cs_a1';
RESET ROLE;

-- 2. FLOAT_ADDITION 50000 (butuh approval CASH_SESSION, semua role).
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'OWNER'), 0);
INSERT INTO _jc_values (key, value)
SELECT 'appr_float', public.approval_grant(
  (SELECT user_id FROM _jc_fixture WHERE label = 'OWNER'), '402917',
  'CASH_SESSION',
  jsonb_build_object('op','FLOAT_ADDITION',
    'cash_session_id', (SELECT value::UUID FROM _jc_values WHERE key = 'k_cash_session')),
  50000, NULL) #>> '{data,approval_id}';
INSERT INTO _jc_values (key, value)
SELECT 'r_float_add', public.cash_float_add(
  (SELECT value::UUID FROM _jc_values WHERE key = 'k_cash_session'),
  50000,
  (SELECT value::UUID FROM _jc_values WHERE key = 'appr_float'),
  gen_random_uuid(), NULL, NULL)::TEXT;
SET CONSTRAINTS public.trg_jrn_after_cash_movements IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_cash_movements DEFERRED;

-- 3. EXPENSE 10000 (OWNER, tanpa approval/PIN).
INSERT INTO _jc_values (key, value)
SELECT 'r_expense', public.cash_expense_record(
  (SELECT value::UUID FROM _jc_values WHERE key = 'k_cash_session'),
  10000, 'OPERASIONAL', 'Beli lakban', NULL, gen_random_uuid(), NULL, NULL)::TEXT;
SET CONSTRAINTS public.trg_jrn_after_cash_movements IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_cash_movements DEFERRED;

-- 4. Sale tunai kecil 10000 oleh CASHIER (jurnal SALE sudah ada lewat 9b-1;
--    cash_movement SALE_CASH dilewati 9b-2 → tidak dobel).
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'CASHIER'), 0);
INSERT INTO _jc_values (key, value)
SELECT 'r_sale_cash', public.sale_create(
  jsonb_build_array(pg_temp.jc_line(
    (SELECT value::UUID FROM _jc_values WHERE key = 'pa'),
    (SELECT value::UUID FROM _jc_values WHERE key = 'u_kg'), '1', 10000)),
  NULL, '{"cash_received":10000}'::JSONB, NULL, gen_random_uuid(),
  (SELECT value::UUID FROM _jc_values WHERE key = 'k_cashier_session'),
  (SELECT value::BIGINT FROM _jc_values WHERE key = 'k_cashier_session_epoch'))::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'sale_cash2', value::JSONB #>> '{data,sale_id}'
FROM _jc_values WHERE key = 'r_sale_cash';
RESET ROLE;

SELECT pg_temp.catat(6,
  'OPENING_FLOAT(dari buka sesi)+FLOAT_ADDITION+EXPENSE berjurnal CASH_MOVEMENT ' ||
  '(Dr 1100/Cr 1110; Dr 6100/Cr 1100 memo kategori); sale tunai tidak dobel',
  'float_add_ok=true; expense_ok=true; cm_lines=true; cm_meta=true; sale_jurnal=1; sale_cash_no_dobel=true',
  q.aktual, q.ok) FROM (
  SELECT format('fa=%s exp=%s cm_lines=%s cm_meta=%s sale=%s dob=%s',
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_float_add'),
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_expense'),
    NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      WHERE e.source_type = 'CASH_MOVEMENT' AND e.source_event = 'POSTED'
        AND e.source_id IN (SELECT id FROM public.cash_movements
                            WHERE cash_session_id = (SELECT value::UUID FROM _jc_values WHERE key = 'k_cash_session')
                              AND kind IN ('FLOAT_ADDITION','EXPENSE'))
          AND NOT pg_temp.jc_lines_match(
            pg_temp.jc_entry('CASH_MOVEMENT', e.source_id, 'POSTED'),
            pg_temp.jc_cash_movement_expected(e.source_id))),
    NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      WHERE e.source_type = 'CASH_MOVEMENT' AND e.source_event = 'POSTED'
        AND e.source_id IN (SELECT id FROM public.cash_movements
                            WHERE cash_session_id = (SELECT value::UUID FROM _jc_values WHERE key = 'k_cash_session')
                              AND kind IN ('FLOAT_ADDITION','EXPENSE'))
          AND NOT pg_temp.jc_meta_ok(
            pg_temp.jc_entry('CASH_MOVEMENT', e.source_id, 'POSTED'),
            'CASH_MOVEMENT', e.source_id, 'POSTED',
            ((SELECT created_at AT TIME ZONE 'Asia/Jakarta' FROM public.cash_movements cm2
              WHERE cm2.id = e.source_id)::DATE),
            (SELECT created_by FROM public.cash_movements cm3 WHERE cm3.id = e.source_id),
            NULL)),
    (SELECT count(*)::INT FROM public.journal_entries e
     WHERE e.source_type = 'SALE' AND e.source_event = 'POSTED'
       AND e.source_id = (SELECT value::UUID FROM _jc_values WHERE key = 'sale_cash2')),
    NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      JOIN public.cash_movements cm ON cm.id = e.source_id
      WHERE e.source_type = 'CASH_MOVEMENT' AND e.source_event = 'POSTED'
        AND cm.kind = 'SALE_CASH'
        AND cm.cash_session_id = (SELECT value::UUID FROM _jc_values WHERE key = 'k_cash_session'))) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_float_add') = 'true'
    AND (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'r_expense') = 'true'
    AND NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      WHERE e.source_type = 'CASH_MOVEMENT' AND e.source_event = 'POSTED'
        AND e.source_id IN (SELECT id FROM public.cash_movements
                            WHERE cash_session_id = (SELECT value::UUID FROM _jc_values WHERE key = 'k_cash_session')
                              AND kind IN ('FLOAT_ADDITION','EXPENSE'))
          AND NOT pg_temp.jc_lines_match(
            pg_temp.jc_entry('CASH_MOVEMENT', e.source_id, 'POSTED'),
            pg_temp.jc_cash_movement_expected(e.source_id)))
    AND NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      WHERE e.source_type = 'CASH_MOVEMENT' AND e.source_event = 'POSTED'
        AND e.source_id IN (SELECT id FROM public.cash_movements
                            WHERE cash_session_id = (SELECT value::UUID FROM _jc_values WHERE key = 'k_cash_session')
                              AND kind IN ('FLOAT_ADDITION','EXPENSE'))
          AND NOT pg_temp.jc_meta_ok(
            pg_temp.jc_entry('CASH_MOVEMENT', e.source_id, 'POSTED'),
            'CASH_MOVEMENT', e.source_id, 'POSTED',
            ((SELECT created_at AT TIME ZONE 'Asia/Jakarta' FROM public.cash_movements cm2
              WHERE cm2.id = e.source_id)::DATE),
            (SELECT created_by FROM public.cash_movements cm3 WHERE cm3.id = e.source_id),
            NULL))
    AND (SELECT count(*)::INT FROM public.journal_entries e
         WHERE e.source_type = 'SALE' AND e.source_event = 'POSTED'
           AND e.source_id = (SELECT value::UUID FROM _jc_values WHERE key = 'sale_cash2')) = 1
    AND NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      JOIN public.cash_movements cm ON cm.id = e.source_id
      WHERE e.source_type = 'CASH_MOVEMENT' AND e.source_event = 'POSTED'
        AND cm.kind = 'SALE_CASH'
        AND cm.cash_session_id = (SELECT value::UUID FROM _jc_values WHERE key = 'k_cash_session')) AS ok
) q;

-- ============================================================================
-- Skenario 7: tutup sesi selisih kurang / lebih / pas (0).
--   Di DB kosong: sesi k_cash_session masih OPEN (float 100000). Tutup
--   dulu sesi itu (diff=0, counted=100000) agar constraint single open
--   tidak memblokir, lalu buat dan tutup 3 sesi baru untuk skenario kurang
--   / lebih / pas.
--   Di DB berisi: gunakan sesi OPEN yang sudah ada dari seed (tutup dulu
--   dengan diff=0), lalu buat dan tutup 3 sesi baru.
-- ============================================================================
-- Fungsi bantu dibuat sebagai postgres (SUPERUSER) agar privilege tabel
-- cash_sessions tercapai saat dipanggil sebagai SECURITY DEFINER.
RESET ROLE;

-- Fungsi bantu: buka satu sesi kas OPEN baru (hanya boleh jika tidak ada OPEN lain).
CREATE OR REPLACE FUNCTION pg_temp.jc_open_new_session()
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_owner UUID := (SELECT user_id FROM _jc_fixture WHERE label = 'OWNER');
  v_new UUID;
BEGIN
  INSERT INTO public.cash_sessions (opened_by) VALUES (v_owner) RETURNING id INTO v_new;
  RETURN v_new;
END;
$$;
GRANT EXECUTE ON FUNCTION pg_temp.jc_open_new_session() TO authenticated;

-- Prosedur bantu: naikkan sesi ke COUNTED lalu CLOSED (GUC on), paksa trigger.
CREATE OR REPLACE PROCEDURE pg_temp.jc_close_session(p_sid UUID, p_exp BIGINT, p_cnt BIGINT, p_reason TEXT DEFAULT NULL)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_owner UUID := (SELECT user_id FROM _jc_fixture WHERE label = 'OWNER');
  v_dummy TEXT;
BEGIN
  SELECT set_config('app.cash_session_write', 'on', true) INTO v_dummy;
  UPDATE public.cash_sessions
  SET status = 'COUNTED', expected_amount = p_exp, counted_amount = p_cnt,
      difference = p_cnt - p_exp
  WHERE id = p_sid;
  SELECT set_config('app.cash_session_write', 'off', true) INTO v_dummy;
  SELECT set_config('app.cash_session_write', 'on', true) INTO v_dummy;
  UPDATE public.cash_sessions
  SET status = 'CLOSED', closed_at = clock_timestamp(), closed_by = v_owner,
      difference_reason = CASE WHEN p_cnt <> p_exp THEN COALESCE(p_reason, 'selisih uji') ELSE NULL END
  WHERE id = p_sid;
  SELECT set_config('app.cash_session_write', 'off', true) INTO v_dummy;
  SET CONSTRAINTS public.trg_jrn_after_cash_session_close IMMEDIATE;
  SET CONSTRAINTS public.trg_jrn_after_cash_session_close DEFERRED;
END;
$$;

-- Tutup sesi setup (k_cash_session) dulu: counted=100000 (saldo opening float),
-- diff=0 → jurnal setor valid. Di DB berisi, ini menutup sesi seed OPEN.
DO $close_setup$
DECLARE
  v_setup UUID := pg_temp.jc_owner_open_session();
BEGIN
  IF v_setup IS NOT NULL THEN
    CALL pg_temp.jc_close_session(v_setup, 100000, 100000);
  END IF;
END;
$close_setup$;

-- Buat dan tutup 3 sesi baru secara berurutan (satu OPEN pada satu waktu).
CALL pg_temp.jc_close_session(pg_temp.jc_open_new_session(), 70000, 60000, 'selisih kurang'); -- kurang
CALL pg_temp.jc_close_session(pg_temp.jc_open_new_session(), 70000, 80000, 'selisih lebih');   -- lebih
CALL pg_temp.jc_close_session(pg_temp.jc_open_new_session(), 70000, 70000);                   -- pas
RESET ROLE;

-- Ambil id sesi close per kasus.
INSERT INTO _jc_values (key, value)
SELECT 'sid_less', id::TEXT FROM public.cash_sessions
WHERE opened_by = (SELECT user_id FROM _jc_fixture WHERE label = 'OWNER')
  AND status = 'CLOSED' AND difference = -10000
ORDER BY closed_at DESC, id ASC LIMIT 1;
INSERT INTO _jc_values (key, value)
SELECT 'sid_more', id::TEXT FROM public.cash_sessions
WHERE opened_by = (SELECT user_id FROM _jc_fixture WHERE label = 'OWNER')
  AND status = 'CLOSED' AND difference = 10000
ORDER BY closed_at DESC, id ASC LIMIT 1;
INSERT INTO _jc_values (key, value)
SELECT 'sid_pas', id::TEXT FROM public.cash_sessions
WHERE opened_by = (SELECT user_id FROM _jc_fixture WHERE label = 'OWNER')
  AND status = 'CLOSED' AND difference = 0
ORDER BY closed_at DESC, id ASC LIMIT 1;

SELECT pg_temp.catat(7,
  'Tutup sesi kurang: Dr 5300=10000 Cr 1100=10000; setor Dr 1110=60000 Cr 1100=60000',
  'ok=true; lines=true; meta=true; diff=-10000; counted=60000',
  q.aktual, q.ok) FROM (
  SELECT format('ok=%s lines=%s meta=%s diff=%s counted=%s',
    cs.id IS NOT NULL AND pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED') IS NOT NULL,
    pg_temp.jc_lines_match(
      pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED'),
      pg_temp.jc_cash_session_close_expected(cs.id)),
    pg_temp.jc_meta_ok(
      pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED'), 'CASH_SESSION', cs.id,
      'CLOSED', (cs.closed_at AT TIME ZONE 'Asia/Jakarta')::DATE, cs.closed_by,
      'Tutup sesi laci kas'),
    cs.difference, cs.counted_amount) AS aktual,
    cs.id IS NOT NULL
    AND pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED') IS NOT NULL
    AND pg_temp.jc_lines_match(
      pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED'),
      pg_temp.jc_cash_session_close_expected(cs.id))
    AND pg_temp.jc_meta_ok(
      pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED'), 'CASH_SESSION', cs.id,
      'CLOSED', (cs.closed_at AT TIME ZONE 'Asia/Jakarta')::DATE, cs.closed_by,
      'Tutup sesi laci kas')
    AND cs.difference = -10000 AND cs.counted_amount = 60000 AS ok
  FROM public.cash_sessions cs
  WHERE cs.id = (SELECT value::UUID FROM _jc_values WHERE key = 'sid_less')
) q;

SELECT pg_temp.catat(7,
  'Tutup sesi lebih: Dr 1100=10000 Cr 5300=10000; setor Dr 1110=80000 Cr 1100=80000',
  'ok=true; lines=true; meta=true; diff=10000; counted=80000',
  q.aktual, q.ok) FROM (
  SELECT format('ok=%s lines=%s meta=%s diff=%s counted=%s',
    cs.id IS NOT NULL AND pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED') IS NOT NULL,
    pg_temp.jc_lines_match(
      pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED'),
      pg_temp.jc_cash_session_close_expected(cs.id)),
    pg_temp.jc_meta_ok(
      pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED'), 'CASH_SESSION', cs.id,
      'CLOSED', (cs.closed_at AT TIME ZONE 'Asia/Jakarta')::DATE, cs.closed_by,
      'Tutup sesi laci kas'),
    cs.difference, cs.counted_amount) AS aktual,
    cs.id IS NOT NULL
    AND pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED') IS NOT NULL
    AND pg_temp.jc_lines_match(
      pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED'),
      pg_temp.jc_cash_session_close_expected(cs.id))
    AND pg_temp.jc_meta_ok(
      pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED'), 'CASH_SESSION', cs.id,
      'CLOSED', (cs.closed_at AT TIME ZONE 'Asia/Jakarta')::DATE, cs.closed_by,
      'Tutup sesi laci kas')
    AND cs.difference = 10000 AND cs.counted_amount = 80000 AS ok
  FROM public.cash_sessions cs
  WHERE cs.id = (SELECT value::UUID FROM _jc_values WHERE key = 'sid_more')
) q;

SELECT pg_temp.catat(7,
  'Tutup sesi pas: tidak ada baris selisih; setor Dr 1110=70000 Cr 1100=70000',
  'ok=true; lines=true; meta=true; diff=0; counted=70000',
  q.aktual, q.ok) FROM (
  SELECT format('ok=%s lines=%s meta=%s diff=%s counted=%s',
    cs.id IS NOT NULL AND pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED') IS NOT NULL,
    pg_temp.jc_lines_match(
      pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED'),
      pg_temp.jc_cash_session_close_expected(cs.id)),
    pg_temp.jc_meta_ok(
      pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED'), 'CASH_SESSION', cs.id,
      'CLOSED', (cs.closed_at AT TIME ZONE 'Asia/Jakarta')::DATE, cs.closed_by,
      'Tutup sesi laci kas'),
    cs.difference, cs.counted_amount) AS aktual,
    cs.id IS NOT NULL
    AND pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED') IS NOT NULL
    AND pg_temp.jc_lines_match(
      pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED'),
      pg_temp.jc_cash_session_close_expected(cs.id))
    AND pg_temp.jc_meta_ok(
      pg_temp.jc_entry('CASH_SESSION', cs.id, 'CLOSED'), 'CASH_SESSION', cs.id,
      'CLOSED', (cs.closed_at AT TIME ZONE 'Asia/Jakarta')::DATE, cs.closed_by,
      'Tutup sesi laci kas')
    AND cs.difference = 0 AND cs.counted_amount = 70000 AS ok
  FROM public.cash_sessions cs
  WHERE cs.id = (SELECT value::UUID FROM _jc_values WHERE key = 'sid_pas')
) q;

-- ============================================================================
-- Skenario 8: sesi COUNTED belum ada jurnal CLOSE.
-- ============================================================================
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'OWNER'), 0);
INSERT INTO _jc_values (key, value)
SELECT 'r_cash_open2', public.cash_session_open(
  '402917', 0, gen_random_uuid(), NULL, NULL)::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 's_counted', value::JSONB #>> '{data,cash_session_id}'
FROM _jc_values WHERE key = 'r_cash_open2';
RESET ROLE;

-- Naikkan ke COUNTED (tanpa close) lewat GUC (dijalankan sebagai postgres).
SELECT set_config('app.cash_session_write', 'on', true);
UPDATE public.cash_sessions
SET status = 'COUNTED', expected_amount = 0, counted_amount = 0, difference = 0
WHERE id = (SELECT value::UUID FROM _jc_values WHERE key = 's_counted');
SELECT set_config('app.cash_session_write', 'off', true);

SELECT pg_temp.catat(8,
  'Sesi COUNTED belum ada jurnal CASH_SESSION/CLOSED',
  'jurnal_close=0',
  q.aktual, q.ok) FROM (
  SELECT format('jurnal_close=%s',
    (SELECT count(*)::INT FROM public.journal_entries e
     WHERE e.source_type = 'CASH_SESSION' AND e.source_event = 'CLOSED'
       AND e.source_id = (SELECT value::UUID FROM _jc_values WHERE key = 's_counted'))) AS aktual,
    (SELECT count(*)::INT FROM public.journal_entries e
     WHERE e.source_type = 'CASH_SESSION' AND e.source_event = 'CLOSED'
       AND e.source_id = (SELECT value::UUID FROM _jc_values WHERE key = 's_counted')) = 0 AS ok
) q;

-- ============================================================================
-- Skenario 9: idempotensi semua pembangun 2× dan backfill 2× (kedua kali 0).
-- ============================================================================
INSERT INTO _jc_values (key, value) VALUES
  ('idem_entries_before', pg_temp.jc_entry_count()::TEXT),
  ('idem_lines_before', pg_temp.jc_line_count()::TEXT);

-- Pembangun 2× pada existing source.
INSERT INTO _jc_values (key, value)
SELECT 'idem_pur_a', public.fn_jrn_post_purchase(
  (SELECT value::UUID FROM _jc_values WHERE key = 'pur1'))::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'idem_pur_b', public.fn_jrn_post_purchase(
  (SELECT value::UUID FROM _jc_values WHERE key = 'pur1'))::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'idem_pay_a', public.fn_jrn_post_supplier_payment(
  (SELECT value::UUID FROM _jc_values WHERE key = 'pay1'))::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'idem_pay_b', public.fn_jrn_post_supplier_payment(
  (SELECT value::UUID FROM _jc_values WHERE key = 'pay1'))::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'idem_ret_a', public.fn_jrn_post_purchase_return(
  (SELECT value::UUID FROM _jc_values WHERE key = 'ret4a'))::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'idem_ret_b', public.fn_jrn_post_purchase_return(
  (SELECT value::UUID FROM _jc_values WHERE key = 'ret4a'))::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'idem_cm_a', public.fn_jrn_post_cash_movement(
  (SELECT id FROM public.cash_movements
   WHERE cash_session_id = (SELECT value::UUID FROM _jc_values WHERE key = 'k_cash_session')
     AND kind = 'EXPENSE' ORDER BY created_at DESC LIMIT 1))::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'idem_cm_b', public.fn_jrn_post_cash_movement(
  (SELECT id FROM public.cash_movements
   WHERE cash_session_id = (SELECT value::UUID FROM _jc_values WHERE key = 'k_cash_session')
     AND kind = 'EXPENSE' ORDER BY created_at DESC LIMIT 1))::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'idem_sess_a', public.fn_jrn_post_cash_session_close(
  (SELECT value::UUID FROM _jc_values WHERE key = 'sid_pas'))::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'idem_sess_b', public.fn_jrn_post_cash_session_close(
  (SELECT value::UUID FROM _jc_values WHERE key = 'sid_pas'))::TEXT;
INSERT INTO _jc_values (key, value) VALUES
  ('idem_entries_after', pg_temp.jc_entry_count()::TEXT),
  ('idem_lines_after', pg_temp.jc_line_count()::TEXT);

-- Debug: cetak hasil per pembangun untuk idempotensi.
INSERT INTO _jc_values (key, value)
SELECT 'idem_detail',
  (SELECT string_agg(key || '=' || COALESCE(value::JSONB ->> 'ok','?') || '/' || COALESCE(value::JSONB #>> '{data,already_posted}','?'), ', ')
   FROM _jc_values
   WHERE key IN ('idem_pur_a','idem_pur_b','idem_pay_a','idem_pay_b',
                 'idem_ret_a','idem_ret_b','idem_cm_a','idem_cm_b',
                 'idem_sess_a','idem_sess_b'));

SELECT pg_temp.catat(9,
  'Idempotensi 6 pembangun dipanggil 2×: semua ok+already_posted=true; entri/baris tidak bertambah',
  'semua=true; entries_delta=0; lines_delta=0; detail=<detail>',
  q.aktual, q.ok) FROM (
  SELECT format('semua=%s; entries=%s->%s; lines=%s->%s; detail=%s',
    (SELECT bool_and(
        (value::JSONB ->> 'ok') = 'true'
        AND (value::JSONB #>> '{data,already_posted}') = 'true')
     FROM _jc_values
     WHERE key IN ('idem_pur_a','idem_pur_b','idem_pay_a','idem_pay_b',
                   'idem_ret_a','idem_ret_b','idem_cm_a','idem_cm_b',
                   'idem_sess_a','idem_sess_b')),
    (SELECT value FROM _jc_values WHERE key = 'idem_entries_before'),
    (SELECT value FROM _jc_values WHERE key = 'idem_entries_after'),
    (SELECT value FROM _jc_values WHERE key = 'idem_lines_before'),
    (SELECT value FROM _jc_values WHERE key = 'idem_lines_after'),
    (SELECT value FROM _jc_values WHERE key = 'idem_detail')) AS aktual,
    (SELECT bool_and(
        (value::JSONB ->> 'ok') = 'true'
        AND (value::JSONB #>> '{data,already_posted}') = 'true')
     FROM _jc_values
     WHERE key IN ('idem_pur_a','idem_pur_b','idem_pay_a','idem_pay_b',
                   'idem_ret_a','idem_ret_b','idem_cm_a','idem_cm_b',
                   'idem_sess_a','idem_sess_b'))
    AND (SELECT value::INT FROM _jc_values WHERE key = 'idem_entries_after')
        = (SELECT value::INT FROM _jc_values WHERE key = 'idem_entries_before')
    AND (SELECT value::INT FROM _jc_values WHERE key = 'idem_lines_after')
        = (SELECT value::INT FROM _jc_values WHERE key = 'idem_lines_before') AS ok
) q;

-- Backfill 2×.
INSERT INTO _jc_values (key, value)
SELECT 'idem_bf1', public.fn_journal_backfill_purchasing_cash()::TEXT;
INSERT INTO _jc_values (key, value)
SELECT 'idem_bf2', public.fn_journal_backfill_purchasing_cash()::TEXT;

SELECT pg_temp.catat(10,
  'Backfill 2×: panggilan pertama memposting sisa belum berjurnal, kedua kali 0; idempoten',
  'bf1=ok; bf1_posted>=0; bf2_posted=0; entries stable',
  q.aktual, q.ok) FROM (
  SELECT format('bf1=%s bf1_posted=%s bf2=%s bf2_posted=%s entries=%s->%s',
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'idem_bf1'),
    (SELECT value::JSONB #>> '{data,total_posted}' FROM _jc_values WHERE key = 'idem_bf1'),
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'idem_bf2'),
    (SELECT value::JSONB #>> '{data,total_posted}' FROM _jc_values WHERE key = 'idem_bf2'),
    (SELECT value::INT FROM _jc_values WHERE key = 'idem_entries_after'),
    pg_temp.jc_entry_count()) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'idem_bf1') = 'true'
    AND (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'idem_bf2') = 'true'
    AND (SELECT value::JSONB #>> '{data,total_posted}' FROM _jc_values WHERE key = 'idem_bf2')::INT = 0
    AND pg_temp.jc_entry_count() = (SELECT value::INT FROM _jc_values WHERE key = 'idem_entries_after') AS ok
) q;

-- ============================================================================
-- Skenario 11: atomik. Pembangun gagal (tanggal pembelian masa depan) →
-- transaksi sumber gagal, tidak ada baris sumber tersisa.
-- ============================================================================
INSERT INTO _jc_values (key, value) VALUES
  ('atomic_entries_before', pg_temp.jc_entry_count()::TEXT),
  ('atomic_lines_before', pg_temp.jc_line_count()::TEXT);

DO $atomic$
DECLARE
  v_id UUID := gen_random_uuid();
  v_err TEXT := 'NO_ERROR';
BEGIN
  BEGIN
    SET CONSTRAINTS public.trg_jrn_after_purchases DEFERRED;
    INSERT INTO public.purchases (
      id, doc_number, purchase_date, supplier_name, location_id,
      subtotal, discount, total, paid_total, payment_status, note, created_by)
    VALUES (
      v_id, 'PUR-299912-999', (now() AT TIME ZONE 'Asia/Jakarta')::DATE + INTERVAL '2 days',
      'Supplier Masa Depan',
      (SELECT id FROM public.stock_locations WHERE code = 'STORE'),
      1000, 0, 1000, 0, 'UNPAID', 'atomik gagal',
      (SELECT user_id FROM _jc_fixture WHERE label = 'ADMIN'));
    SET CONSTRAINTS public.trg_jrn_after_purchases IMMEDIATE;
  EXCEPTION WHEN OTHERS THEN
    v_err := SQLSTATE || '|' || SQLERRM;
  END;
  INSERT INTO _jc_values (key, value) VALUES
    ('atomic_id', v_id::TEXT), ('atomic_err', v_err);
END;
$atomic$;
SET CONSTRAINTS public.trg_jrn_after_purchases IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_purchases DEFERRED;

SELECT pg_temp.catat(11,
  'Atomik: pembangun gagal (JRN03 tanggal pembelian masa depan) → transaksi sumber gagal; tidak ada purchase/jurnal tersisa',
  'err memuat JRN03; purchase_tersisa=0; jurnal_tersisa=0; entri/baris tetap',
  q.aktual, q.ok) FROM (
  SELECT format('err=%s pur=%s jurnal=%s entries=%s->%s lines=%s->%s',
    (SELECT value FROM _jc_values WHERE key = 'atomic_err'),
    (SELECT count(*)::INT FROM public.purchases
     WHERE id = (SELECT value::UUID FROM _jc_values WHERE key = 'atomic_id')),
    (SELECT count(*)::INT FROM public.journal_entries
     WHERE source_id = (SELECT value::UUID FROM _jc_values WHERE key = 'atomic_id')),
    (SELECT value FROM _jc_values WHERE key = 'atomic_entries_before'),
    pg_temp.jc_entry_count(),
    (SELECT value FROM _jc_values WHERE key = 'atomic_lines_before'),
    pg_temp.jc_line_count()) AS aktual,
    (SELECT value FROM _jc_values WHERE key = 'atomic_err') LIKE '%JRN03%'
    AND (SELECT value FROM _jc_values WHERE key = 'atomic_err') LIKE '%Posting jurnal otomatis gagal untuk purchases%'
    AND (SELECT count(*)::INT FROM public.purchases
         WHERE id = (SELECT value::UUID FROM _jc_values WHERE key = 'atomic_id')) = 0
    AND (SELECT count(*)::INT FROM public.journal_entries
         WHERE source_id = (SELECT value::UUID FROM _jc_values WHERE key = 'atomic_id')) = 0
    AND pg_temp.jc_entry_count() = (SELECT value::INT FROM _jc_values WHERE key = 'atomic_entries_before')
    AND pg_temp.jc_line_count() = (SELECT value::INT FROM _jc_values WHERE key = 'atomic_lines_before') AS ok
) q;

-- ============================================================================
-- Skenario 12: invarian global (seluruh data, termasuk data lama).
-- ============================================================================
SELECT pg_temp.catat(12,
  'Invarian global: total debit = total kredit seluruh jurnal; tidak ada baris jurnal bernilai 0',
  'debit=kredit; zero_lines=0',
  q.aktual, q.ok) FROM (
  SELECT format('debit=%s; kredit=%s; zero_lines=%s',
    (SELECT COALESCE(SUM(debit), 0) FROM public.journal_lines),
    (SELECT COALESCE(SUM(credit), 0) FROM public.journal_lines),
    (SELECT count(*) FROM public.journal_lines WHERE debit = 0 AND credit = 0)) AS aktual,
    (SELECT COALESCE(SUM(debit), 0) = COALESCE(SUM(credit), 0)
     FROM public.journal_lines)
    AND (SELECT count(*) FROM public.journal_lines WHERE debit = 0 AND credit = 0) = 0 AS ok
) q;

SELECT pg_temp.catat(13,
  'Invarian global: saldo 2100 = SUM(total - paid_total - returned_total) semua pembelian (sisa utang sistem, akun 2100 saldo kredit)',
  'saldo2100 = utang; selisih=0',
  q.aktual, q.ok) FROM (
  SELECT format('saldo2100=%s; utang=%s; selisih=%s',
    z.saldo, z.utang, z.saldo - z.utang) AS aktual,
    z.saldo = z.utang AS ok
  FROM (
    SELECT
      (SELECT COALESCE(SUM(l.credit - l.debit), 0)::BIGINT
       FROM public.journal_lines l
       JOIN public.accounts a ON a.account_id = l.account_id
       WHERE a.code = '2100') AS saldo,
      (SELECT COALESCE(SUM(p.total - p.paid_total - p.returned_total), 0)::BIGINT
       FROM public.purchases p) AS utang
  ) z
) q;

SELECT pg_temp.catat(14,
  'Invarian global: saldo 1100 dari jurnal CASH_MOVEMENT = total net cash_movements (hanya kind yang dijurnal 9b-2: OPENING_FLOAT/FLOAT_ADDITION/EXPENSE)',
  'saldo1100_cm = saldo_movement; selisih=0',
  q.aktual, q.ok) FROM (
  SELECT format('saldo1100_cm=%s; saldo_movement=%s; selisih=%s',
    z.saldo, z.movement, z.saldo - z.movement) AS aktual,
    z.saldo = z.movement AS ok
  FROM (
    SELECT
      (SELECT COALESCE(SUM(l.debit - l.credit), 0)::BIGINT
       FROM public.journal_lines l
       JOIN public.accounts a ON a.account_id = l.account_id
       JOIN public.journal_entries e ON e.entry_id = l.entry_id
       WHERE a.code = '1100' AND e.source_type = 'CASH_MOVEMENT') AS saldo,
      (SELECT COALESCE(SUM(CASE WHEN direction='IN' THEN amount ELSE -amount END), 0)::BIGINT
       FROM public.cash_movements
       WHERE kind IN ('OPENING_FLOAT','FLOAT_ADDITION','EXPENSE')) AS movement
  ) z
) q;

SELECT pg_temp.catat(15,
  'Invarian global: tidak ada transaksi sumber tanpa jurnal (PURCHASE/SUPPLIER_PAYMENT/PURCHASE_RETURN/CASH_MOVEMENT/CASH_SESSION CLOSED)',
  'missing=0; jumlah entri = jumlah sumber',
  q.aktual, q.ok) FROM (
  SELECT format('missing=%s; pur=%s/%s; pay=%s/%s; ret=%s/%s; cm=%s/%s; sess=%s/%s',
    z.missing, z.pur_e, z.pur_n, z.pay_e, z.pay_n, z.ret_e, z.ret_n,
    z.cm_e, z.cm_n, z.sess_e, z.sess_n) AS aktual,
    z.missing = 0
    AND z.pur_e = z.pur_n AND z.pay_e = z.pay_n AND z.ret_e = z.ret_n
    AND z.cm_e = z.cm_n AND z.sess_e = z.sess_n AS ok
  FROM (
    SELECT
      ((SELECT count(*)::INT FROM public.purchases p
        WHERE NOT EXISTS (
          SELECT 1 FROM public.journal_entries e
          WHERE e.source_type = 'PURCHASE' AND e.source_id = p.id
            AND e.source_event = 'POSTED'))
       + (SELECT count(*)::INT FROM public.supplier_payments sp
          WHERE NOT EXISTS (
            SELECT 1 FROM public.journal_entries e
            WHERE e.source_type = 'SUPPLIER_PAYMENT' AND e.source_id = sp.id
              AND e.source_event = 'POSTED'))
       + (SELECT count(*)::INT FROM public.purchase_returns pr
          WHERE NOT EXISTS (
            SELECT 1 FROM public.journal_entries e
            WHERE e.source_type = 'PURCHASE_RETURN' AND e.source_id = pr.id
              AND e.source_event = 'POSTED'))
       + (SELECT count(*)::INT FROM public.cash_movements cm
          WHERE cm.kind IN ('OPENING_FLOAT','FLOAT_ADDITION','EXPENSE')
            AND NOT EXISTS (
              SELECT 1 FROM public.journal_entries e
              WHERE e.source_type = 'CASH_MOVEMENT' AND e.source_id = cm.id
                AND e.source_event = 'POSTED'))
       + (SELECT count(*)::INT FROM public.cash_sessions cs
          WHERE cs.status = 'CLOSED'
            AND NOT EXISTS (
              SELECT 1 FROM public.journal_entries e
              WHERE e.source_type = 'CASH_SESSION' AND e.source_id = cs.id
                AND e.source_event = 'CLOSED'))
      ) AS missing,
      (SELECT count(*)::INT FROM public.journal_entries
       WHERE source_type = 'PURCHASE' AND source_event = 'POSTED') AS pur_e,
      (SELECT count(*)::INT FROM public.purchases) AS pur_n,
      (SELECT count(*)::INT FROM public.journal_entries
       WHERE source_type = 'SUPPLIER_PAYMENT' AND source_event = 'POSTED') AS pay_e,
      (SELECT count(*)::INT FROM public.supplier_payments) AS pay_n,
      (SELECT count(*)::INT FROM public.journal_entries
       WHERE source_type = 'PURCHASE_RETURN' AND source_event = 'POSTED') AS ret_e,
      (SELECT count(*)::INT FROM public.purchase_returns) AS ret_n,
      (SELECT count(*)::INT FROM public.journal_entries
       WHERE source_type = 'CASH_MOVEMENT' AND source_event = 'POSTED') AS cm_e,
      (SELECT count(*)::INT FROM public.cash_movements
       WHERE kind IN ('OPENING_FLOAT','FLOAT_ADDITION','EXPENSE')) AS cm_n,
      (SELECT count(*)::INT FROM public.journal_entries
       WHERE source_type = 'CASH_SESSION' AND source_event = 'CLOSED') AS sess_e,
      (SELECT count(*)::INT FROM public.cash_sessions WHERE status = 'CLOSED') AS sess_n
  ) z
) q;

SELECT pg_temp.catat(16,
  'Invarian global: tanggal WIB & posted_by seluruh entri PURCHASE/SUPPLIER_PAYMENT/PURCHASE_RETURN/CASH_MOVEMENT/CASH_SESSION sesuai pelaku sumber',
  'mismatch=0',
  q.aktual, q.ok) FROM (
  SELECT format('mismatch=%s', count(*)) AS aktual, count(*) = 0 AS ok
  FROM public.journal_entries e
  LEFT JOIN public.purchases p
    ON e.source_type = 'PURCHASE' AND e.source_id = p.id AND e.source_event = 'POSTED'
  LEFT JOIN public.supplier_payments sp
    ON e.source_type = 'SUPPLIER_PAYMENT' AND e.source_id = sp.id AND e.source_event = 'POSTED'
  LEFT JOIN public.purchase_returns pr
    ON e.source_type = 'PURCHASE_RETURN' AND e.source_id = pr.id AND e.source_event = 'POSTED'
  LEFT JOIN public.cash_movements cm
    ON e.source_type = 'CASH_MOVEMENT' AND e.source_id = cm.id AND e.source_event = 'POSTED'
  LEFT JOIN public.cash_sessions cs
    ON e.source_type = 'CASH_SESSION' AND e.source_id = cs.id AND e.source_event = 'CLOSED'
  WHERE e.source_type IN ('PURCHASE','SUPPLIER_PAYMENT','PURCHASE_RETURN','CASH_MOVEMENT','CASH_SESSION')
    AND (
      (e.source_type = 'PURCHASE' AND (
        p.id IS NULL OR e.posted_by IS DISTINCT FROM p.created_by
        OR e.entry_date IS DISTINCT FROM p.purchase_date))
      OR (e.source_type = 'SUPPLIER_PAYMENT' AND (
        sp.id IS NULL OR e.posted_by IS DISTINCT FROM sp.created_by
        OR e.entry_date IS DISTINCT FROM (sp.paid_at AT TIME ZONE 'Asia/Jakarta')::DATE))
      OR (e.source_type = 'PURCHASE_RETURN' AND (
        pr.id IS NULL OR e.posted_by IS DISTINCT FROM pr.returned_by
        OR e.entry_date IS DISTINCT FROM (pr.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE))
      OR (e.source_type = 'CASH_MOVEMENT' AND (
        cm.id IS NULL OR e.posted_by IS DISTINCT FROM cm.created_by
        OR e.entry_date IS DISTINCT FROM (cm.created_at AT TIME ZONE 'Asia/Jakarta')::DATE))
      OR (e.source_type = 'CASH_SESSION' AND (
        cs.id IS NULL OR e.posted_by IS DISTINCT FROM cs.closed_by
        OR e.entry_date IS DISTINCT FROM (cs.closed_at AT TIME ZONE 'Asia/Jakarta')::DATE))
    )
) q;

-- ============================================================================
-- Skenario 13: data lama DB berisi (snapshot baseline sebelum fixture).
-- ============================================================================
SELECT pg_temp.catat(17,
  'Data lama DB berisi setelah backfill: semua transaksi baseline punya jurnal; tidak ada yang hilang',
  'missing_baseline=0',
  q.aktual, q.ok) FROM (
  SELECT format('base_pur=%s base_pay=%s base_ret=%s base_cm=%s base_sess=%s base_entries=%s missing=%s',
    (SELECT count(*) FROM _jc_base_purchases),
    (SELECT count(*) FROM _jc_base_supplier_payments),
    (SELECT count(*) FROM _jc_base_purchase_returns),
    (SELECT count(*) FROM _jc_base_cash_movements),
    (SELECT count(*) FROM _jc_base_cash_sessions),
    (SELECT count(*) FROM _jc_base_entries),
    z.missing) AS aktual,
    z.missing = 0 AS ok
  FROM (
    SELECT (
      (SELECT count(*)::INT FROM public.purchases p
       JOIN _jc_base_purchases b ON b.id = p.id
       WHERE NOT EXISTS (
         SELECT 1 FROM public.journal_entries e
         WHERE e.source_type = 'PURCHASE' AND e.source_id = p.id AND e.source_event = 'POSTED'))
      + (SELECT count(*)::INT FROM public.supplier_payments sp
         JOIN _jc_base_supplier_payments b ON b.id = sp.id
         WHERE NOT EXISTS (
           SELECT 1 FROM public.journal_entries e
           WHERE e.source_type = 'SUPPLIER_PAYMENT' AND e.source_id = sp.id AND e.source_event = 'POSTED'))
      + (SELECT count(*)::INT FROM public.purchase_returns pr
         JOIN _jc_base_purchase_returns b ON b.id = pr.id
         WHERE NOT EXISTS (
           SELECT 1 FROM public.journal_entries e
           WHERE e.source_type = 'PURCHASE_RETURN' AND e.source_id = pr.id AND e.source_event = 'POSTED'))
      + (SELECT count(*)::INT FROM public.cash_movements cm
         JOIN _jc_base_cash_movements b ON b.id = cm.id
         WHERE cm.kind IN ('OPENING_FLOAT','FLOAT_ADDITION','EXPENSE')
           AND NOT EXISTS (
             SELECT 1 FROM public.journal_entries e
             WHERE e.source_type = 'CASH_MOVEMENT' AND e.source_id = cm.id AND e.source_event = 'POSTED'))
      + (SELECT count(*)::INT FROM public.cash_sessions cs
         JOIN _jc_base_cash_sessions b ON b.id = cs.id
         WHERE cs.status = 'CLOSED'
           AND NOT EXISTS (
             SELECT 1 FROM public.journal_entries e
             WHERE e.source_type = 'CASH_SESSION' AND e.source_id = cs.id AND e.source_event = 'CLOSED'))
    ) AS missing
  ) z
) q;

-- ============================================================================
-- Skenario 14: ACL builder internal + RPC lama tetap jalan, kasir AUTH2 baca.
-- ============================================================================
SELECT pg_temp.catat(18,
  'ACL: fn_jrn_post_purchase/supplier_payment/purchase_return/cash_movement/cash_session_close, ' ||
  'fn_jrn_purchasing_trigger, fn_jrn_cash_session_trigger, fn_journal_backfill_purchasing_cash ' ||
  'tidak dapat dieksekusi PUBLIC/anon/authenticated/service_role',
  'privilege=false untuk 9 fungsi x 4 role; tanpa grant',
  q.aktual, q.ok) FROM (
  SELECT format('public_pur=%s public_pay=%s public_ret=%s public_cm=%s public_sess=%s ' ||
                'public_trg=%s public_ctrg=%s public_bf=%s; leaks=%s',
    has_function_privilege('public', 'public.fn_jrn_post_purchase(uuid)', 'EXECUTE'),
    has_function_privilege('public', 'public.fn_jrn_post_supplier_payment(uuid)', 'EXECUTE'),
    has_function_privilege('public', 'public.fn_jrn_post_purchase_return(uuid)', 'EXECUTE'),
    has_function_privilege('public', 'public.fn_jrn_post_cash_movement(uuid)', 'EXECUTE'),
    has_function_privilege('public', 'public.fn_jrn_post_cash_session_close(uuid)', 'EXECUTE'),
    has_function_privilege('public', 'public.fn_jrn_purchasing_trigger()', 'EXECUTE'),
    has_function_privilege('public', 'public.fn_jrn_cash_session_trigger()', 'EXECUTE'),
    has_function_privilege('public', 'public.fn_journal_backfill_purchasing_cash()', 'EXECUTE'),
    (SELECT count(*)::INT FROM (
      SELECT r.rolname, f.sig
      FROM (VALUES ('anon'), ('authenticated'), ('service_role')) AS r(rolname)
      CROSS JOIN (VALUES
        ('public.fn_jrn_post_purchase(uuid)'),
        ('public.fn_jrn_post_supplier_payment(uuid)'),
        ('public.fn_jrn_post_purchase_return(uuid)'),
        ('public.fn_jrn_post_cash_movement(uuid)'),
        ('public.fn_jrn_post_cash_session_close(uuid)'),
        ('public.fn_jrn_purchasing_trigger()'),
        ('public.fn_jrn_cash_session_trigger()'),
        ('public.fn_journal_backfill_purchasing_cash()')) AS f(sig)
      WHERE EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r.rolname)
        AND has_function_privilege(r.rolname, f.sig, 'EXECUTE')
    ) leak)) AS aktual,
    NOT has_function_privilege('public', 'public.fn_jrn_post_purchase(uuid)', 'EXECUTE')
    AND NOT has_function_privilege('public', 'public.fn_jrn_post_supplier_payment(uuid)', 'EXECUTE')
    AND NOT has_function_privilege('public', 'public.fn_jrn_post_purchase_return(uuid)', 'EXECUTE')
    AND NOT has_function_privilege('public', 'public.fn_jrn_post_cash_movement(uuid)', 'EXECUTE')
    AND NOT has_function_privilege('public', 'public.fn_jrn_post_cash_session_close(uuid)', 'EXECUTE')
    AND NOT has_function_privilege('public', 'public.fn_jrn_purchasing_trigger()', 'EXECUTE')
    AND NOT has_function_privilege('public', 'public.fn_jrn_cash_session_trigger()', 'EXECUTE')
    AND NOT has_function_privilege('public', 'public.fn_journal_backfill_purchasing_cash()', 'EXECUTE')
    AND (SELECT count(*)::INT FROM (
      SELECT r.rolname, f.sig
      FROM (VALUES ('anon'), ('authenticated'), ('service_role')) AS r(rolname)
      CROSS JOIN (VALUES
        ('public.fn_jrn_post_purchase(uuid)'),
        ('public.fn_jrn_post_supplier_payment(uuid)'),
        ('public.fn_jrn_post_purchase_return(uuid)'),
        ('public.fn_jrn_post_cash_movement(uuid)'),
        ('public.fn_jrn_post_cash_session_close(uuid)'),
        ('public.fn_jrn_purchasing_trigger()'),
        ('public.fn_jrn_cash_session_trigger()'),
        ('public.fn_journal_backfill_purchasing_cash()')) AS f(sig)
      WHERE EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r.rolname)
        AND has_function_privilege(r.rolname, f.sig, 'EXECUTE')
    ) leak) = 0 AS ok
) q;

-- authenticated tetap bisa RPC lama purchase_create setelah trigger terpasang;
-- panggilan langsung builder internal ditolak 42501.
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'ADMIN'), 0);
INSERT INTO _jc_values (key, value)
SELECT 'acl_auth_post', pg_temp.js_try(format(
  'SELECT public.fn_jrn_post_purchase(%L)', (SELECT value FROM _jc_values WHERE key = 'pur1')));
INSERT INTO _jc_values (key, value)
SELECT 'acl_auth_bf', pg_temp.js_try('SELECT public.fn_journal_backfill_purchasing_cash()');
-- purchase_create butuh app.stock_apply='on' untuk fn_stock_apply_movement dalam
-- isinya. Nyalakan GUC ini (lebih dulu sebagai postgres, lalu panggil RPC sebagai
-- authenticated; GUC bersifat transaksi-lokal).
SELECT set_config('app.stock_apply', 'on', true);
INSERT INTO _jc_values (key, value)
SELECT 'acl_auth_pur', public.purchase_create(
  (SELECT value::UUID FROM _jc_values WHERE key = 'sup_a'),
  NULL, NULL, 'STORE', NULL,
  jsonb_build_array(pg_temp.jc_line(
    (SELECT value::UUID FROM _jc_values WHERE key = 'pa'),
    (SELECT value::UUID FROM _jc_values WHERE key = 'u_kg'), '1', 10000)),
  0, 10000, 'CASH', 'acl auth purchase', gen_random_uuid())::TEXT;
SELECT set_config('app.stock_apply', 'off', true);
SET CONSTRAINTS public.trg_jrn_after_purchases,
  public.trg_jrn_after_supplier_payments IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_purchases,
  public.trg_jrn_after_supplier_payments DEFERRED;

SELECT pg_temp.catat(19,
  'authenticated tetap bisa RPC lama purchase_create setelah trigger jurnal terpasang; builder langsung ditolak 42501',
  'post=42501; backfill=42501; purchase_create_ok=true; jurnal PURCHASE baru=1',
  q.aktual, q.ok) FROM (
  SELECT format('post=%s; backfill=%s; pur_create=%s; jurnal_pur=%s',
    (SELECT value FROM _jc_values WHERE key = 'acl_auth_post'),
    (SELECT value FROM _jc_values WHERE key = 'acl_auth_bf'),
    (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'acl_auth_pur'),
    (SELECT count(*)::INT FROM public.journal_entries e
     WHERE e.source_type = 'PURCHASE' AND e.source_event = 'POSTED'
       AND e.source_id = ((SELECT value::JSONB #>> '{data,purchase_id}'
                           FROM _jc_values WHERE key = 'acl_auth_pur')::UUID))) AS aktual,
    split_part((SELECT value FROM _jc_values WHERE key = 'acl_auth_post'), '|', 1) = '42501'
    AND split_part((SELECT value FROM _jc_values WHERE key = 'acl_auth_bf'), '|', 1) = '42501'
    AND (SELECT value::JSONB ->> 'ok' FROM _jc_values WHERE key = 'acl_auth_pur') = 'true'
    AND (SELECT count(*)::INT FROM public.journal_entries e
         WHERE e.source_type = 'PURCHASE' AND e.source_event = 'POSTED'
           AND e.source_id = ((SELECT value::JSONB #>> '{data,purchase_id}'
                               FROM _jc_values WHERE key = 'acl_auth_pur')::UUID)) = 1 AS ok
) q;

RESET ROLE;
SET LOCAL ROLE anon;
SELECT pg_temp.set_claims('00000000-0000-0000-0000-000000000000'::UUID);
INSERT INTO _jc_values (key, value)
SELECT 'acl_anon_post', pg_temp.js_try(format(
  'SELECT public.fn_jrn_post_purchase(%L)', (SELECT value FROM _jc_values WHERE key = 'pur1')));
INSERT INTO _jc_values (key, value)
SELECT 'acl_anon_bf', pg_temp.js_try('SELECT public.fn_journal_backfill_purchasing_cash()');
RESET ROLE;

SELECT pg_temp.catat(20,
  'anon ditolak 42501 saat memanggil fn_jrn_post_purchase dan fn_journal_backfill_purchasing_cash',
  'post=42501; backfill=42501',
  q.aktual, q.ok) FROM (
  SELECT format('post=%s; backfill=%s',
    (SELECT value FROM _jc_values WHERE key = 'acl_anon_post'),
    (SELECT value FROM _jc_values WHERE key = 'acl_anon_bf')) AS aktual,
    split_part((SELECT value FROM _jc_values WHERE key = 'acl_anon_post'), '|', 1) = '42501'
    AND split_part((SELECT value FROM _jc_values WHERE key = 'acl_anon_bf'), '|', 1) = '42501' AS ok
) q;

-- Kasir (authenticated) tetap ditolak AUTH2 pada RPC baca keuangan.
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _jc_fixture WHERE label = 'CASHIER'), 0);
INSERT INTO _jc_values (key, value) VALUES
  ('cashier_jl', public.journal_list()::TEXT),
  ('cashier_jg', public.journal_get(
    pg_temp.jc_entry('PURCHASE',
      (SELECT value::UUID FROM _jc_values WHERE key = 'pur1'), 'POSTED')
  )::TEXT),
  ('cashier_al', public.account_list()::TEXT),
  ('cashier_tb', public.trial_balance(NULL)::TEXT),
  ('cashier_ld', public.account_ledger('1100', DATE '2026-01-01', DATE '2026-12-31')::TEXT);
RESET ROLE;

SELECT pg_temp.catat(21,
  'Kasir (authenticated) ditolak AUTH2 pada RPC baca keuangan: journal_list, journal_get, account_list, trial_balance, account_ledger',
  'kelima RPC ok=false code=AUTH2',
  q.aktual, q.ok) FROM (
  SELECT format('jl=%s jg=%s al=%s tb=%s ld=%s',
    (SELECT value::JSONB ->> 'code' FROM _jc_values WHERE key = 'cashier_jl'),
    (SELECT value::JSONB ->> 'code' FROM _jc_values WHERE key = 'cashier_jg'),
    (SELECT value::JSONB ->> 'code' FROM _jc_values WHERE key = 'cashier_al'),
    (SELECT value::JSONB ->> 'code' FROM _jc_values WHERE key = 'cashier_tb'),
    (SELECT value::JSONB ->> 'code' FROM _jc_values WHERE key = 'cashier_ld')) AS aktual,
    (SELECT bool_and(value::JSONB ->> 'code' = 'AUTH2')
     FROM _jc_values
     WHERE key IN ('cashier_jl','cashier_jg','cashier_al','cashier_tb','cashier_ld')) AS ok
) q;

-- ---------------------------------------------------------------------------
-- RINGKASAN
-- ---------------------------------------------------------------------------
SELECT 99, 'RINGKASAN', '0 gagal',
  format('%s lulus, %s gagal, %s total',
    count(*) FILTER (WHERE lulus),
    count(*) FILTER (WHERE lulus IS DISTINCT FROM TRUE),
    count(*)),
  count(*) FILTER (WHERE lulus IS DISTINCT FROM TRUE) = 0 AND count(*) > 0
FROM pg_temp._verifikasi
WHERE urut < 99;

SELECT urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus
FROM pg_temp._verifikasi ORDER BY urut;

RESET ROLE;
ROLLBACK;
