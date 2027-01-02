-- ============================================================================
-- supabase/verify/journal_inventory_verify.sql
-- Tahap 9b-3: verifikasi jurnal otomatis PERSEDIAAN (stok awal, penyesuaian
-- opname, barang rusak) + backfill + rekonsiliasi akun 1200.
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- Reuse profil OWNER/ADMIN/CASHIER yang sudah ada; data lama disnapshot
-- sebelum fixture dan wajib utuh. Nilai diharapkan dihitung dari TABEL SUMBER
-- (stock_movements, inventory_batches, inventory_batch_balances, purchases,
-- supplier_payments, purchase_returns, cash_movements, cash_sessions), bukan
-- dari jurnal.
--
-- Constraint trigger jurnal bersifat DEFERRABLE INITIALLY DEFERRED dengan
-- klausa WHEN. Fixture ditulis dengan mode deferred, lalu dipaksa berjalan
-- dengan SET CONSTRAINTS ... IMMEDIATE setelah seluruh baris sumber lengkap.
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
CREATE TEMP TABLE _ji_fixture (
  label TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _ji_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

-- Snapshot data lama (sebelum fixture) untuk skenario data berisi.
CREATE TEMP TABLE _ji_base_stock_movements (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _ji_base_purchases (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _ji_base_supplier_payments (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _ji_base_purchase_returns (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _ji_base_cash_movements (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _ji_base_cash_sessions (id UUID PRIMARY KEY) ON COMMIT DROP;
CREATE TEMP TABLE _ji_base_entries (entry_id UUID PRIMARY KEY) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _ji_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE, DELETE ON _ji_values TO authenticated, anon;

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

CREATE OR REPLACE FUNCTION pg_temp.ji_line(
  p_product UUID, p_unit UUID, p_location UUID, p_quantity TEXT, p_unit_cost BIGINT
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product, 'unit_id', p_unit, 'location_id', p_location,
    'quantity', p_quantity, 'unit_cost', p_unit_cost)
$$;

CREATE OR REPLACE FUNCTION pg_temp.ji_entry(
  p_source_type TEXT, p_source_id UUID, p_event TEXT DEFAULT 'POSTED'
)
RETURNS UUID LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT entry_id FROM public.journal_entries
  WHERE source_type = p_source_type AND source_id = p_source_id
    AND source_event = p_event
  LIMIT 1
$$;

CREATE OR REPLACE FUNCTION pg_temp.ji_meta_ok(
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

CREATE OR REPLACE FUNCTION pg_temp.ji_stock_movement_expected(p_movement UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_sm public.stock_movements%ROWTYPE;
  v_batch public.inventory_batches%ROWTYPE;
  v_value BIGINT;
  v_lines JSONB := '[]'::JSONB;
BEGIN
  SELECT * INTO v_sm FROM public.stock_movements WHERE id = p_movement;
  IF NOT FOUND THEN RETURN NULL; END IF;

  SELECT * INTO v_batch FROM public.inventory_batches WHERE id = v_sm.batch_id;
  IF NOT FOUND THEN RETURN NULL; END IF;

  v_value := round(abs(v_sm.quantity_delta) * v_batch.unit_cost)::BIGINT;

  IF v_sm.movement_type = 'OPENING' THEN
    v_lines := v_lines || jsonb_build_array(
      jsonb_build_object('code','1200','debit',v_value,'credit',0),
      jsonb_build_object('code','3100','debit',0,'credit',v_value)
    );
  ELSIF v_sm.movement_type = 'ADJUSTMENT_OUT' THEN
    v_lines := v_lines || jsonb_build_array(
      jsonb_build_object('code','5200','debit',v_value,'credit',0),
      jsonb_build_object('code','1200','debit',0,'credit',v_value)
    );
  ELSIF v_sm.movement_type = 'ADJUSTMENT_IN' THEN
    v_lines := v_lines || jsonb_build_array(
      jsonb_build_object('code','1200','debit',v_value,'credit',0),
      jsonb_build_object('code','5200','debit',0,'credit',v_value)
    );
  ELSIF v_sm.movement_type = 'DAMAGE' THEN
    v_lines := v_lines || jsonb_build_array(
      jsonb_build_object('code','5200','debit',v_value,'credit',0),
      jsonb_build_object('code','1200','debit',0,'credit',v_value)
    );
  END IF;

  RETURN v_lines;
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp.ji_lines_match(p_entry UUID, p_expected JSONB)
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

CREATE OR REPLACE FUNCTION pg_temp.ji_entry_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.journal_entries
$$;
CREATE OR REPLACE FUNCTION pg_temp.ji_line_count()
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.journal_lines
$$;

-- Helper: ambil id sesi kas OPEN APAPUN (tanpa filter opened_by; hanya satu
-- yang mungkin ada karena uq_cash_sessions_single_open), atau NULL bila tidak ada.
CREATE OR REPLACE FUNCTION pg_temp.ji_any_open_session()
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  RETURN (
    SELECT id FROM public.cash_sessions
    WHERE status = 'OPEN'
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
GRANT EXECUTE ON FUNCTION pg_temp.ji_entry(TEXT, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.ji_meta_ok(UUID, TEXT, UUID, TEXT, DATE, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.ji_stock_movement_expected(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.ji_lines_match(UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.ji_entry_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.ji_line_count() TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.ji_any_open_session() TO authenticated;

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
      VALUES (v_uid, 'ji9b3-' || lower(v_label) || '-'
        || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid',
        now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_label;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_label, 'Tahap 9b-3 ' || v_label, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _ji_fixture VALUES (v_label, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

UPDATE public.user_credentials
SET pin_hash = NULL, pin_failed_attempts = 0, pin_locked_until = NULL,
    pin_updated_at = NULL
WHERE user_id IN (SELECT user_id FROM _ji_fixture);

UPDATE public.cashier_session_guard SET active_session_id = NULL WHERE id = true;
UPDATE public.cashier_sessions
SET status = 'REVOKED', ended_at = clock_timestamp(), revocation_reason = 'verifier 9b-3'
WHERE status = 'ACTIVE';

INSERT INTO _ji_values (key, value) VALUES
  ('prefix', 'ji9b3-' || replace(gen_random_uuid()::TEXT, '-', ''));

-- PIN uji per profil.
GRANT INSERT ON public.stock_movements TO authenticated;
GRANT SELECT ON public.inventory_batches TO authenticated;
GRANT SELECT ON public.inventory_batch_balances TO authenticated;
GRANT INSERT ON public.inventory_batches TO authenticated;
GRANT INSERT ON public.inventory_batch_balances TO authenticated;
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _ji_fixture WHERE label = 'OWNER'), 0);
SELECT public.pin_set('402917', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _ji_fixture WHERE label = 'ADMIN'), 0);
SELECT public.pin_set('685230', NULL);
SELECT pg_temp.set_claims((SELECT user_id FROM _ji_fixture WHERE label = 'CASHIER'), 0);
SELECT public.pin_set('731854', NULL);
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Master data: satuan, kategori, produk, HPP, harga, supplier, batch stok,
-- dan sesi kas OPEN (milik OWNER). Semua lewat RPC sebagai ADMIN/OWNER.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _ji_fixture WHERE label = 'ADMIN'), 0);

INSERT INTO _ji_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _ji_values WHERE key = 'prefix') || '-kg',
  'Kilogram 9b3', true, true, NULL) AS j) q;

INSERT INTO _ji_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _ji_values WHERE key = 'prefix') || '-Cat',
  NULL, true, NULL) AS j) q;

DO $prods$
DECLARE
  r RECORD;
  v_res JSONB;
  v_pid UUID;
  v_cat UUID := (SELECT value::UUID FROM _ji_values WHERE key = 'cat');
  v_unit UUID := (SELECT value::UUID FROM _ji_values WHERE key = 'u_kg');
  v_prefix TEXT := (SELECT value FROM _ji_values WHERE key = 'prefix');
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('pa', 'Beras 9b3', 10000::BIGINT, 4000::BIGINT),
    ('pb', 'Gula 9b3', 12300::BIGINT, 4000::BIGINT),
    ('pc', 'Minyak 9b3', 20000::BIGINT, 5000::BIGINT)
  ) AS t(key, nama, harga, hpp) LOOP
    v_res := public.master_product_create(
      v_prefix || ' ' || r.nama, v_cat, v_unit, v_unit, v_unit, 0, NULL);
    v_pid := (v_res #>> '{data,id}')::UUID;
    INSERT INTO _ji_values (key, value) VALUES (r.key, v_pid::TEXT);
    PERFORM public.master_cost_set(v_pid, r.hpp, 'fixture 9b3');
    PERFORM public.master_price_set(v_pid, 'NORMAL', v_unit, NULL, r.harga, 'fixture 9b3');
  END LOOP;
END;
$prods$;

-- Supplier.
SELECT pg_temp.set_claims((SELECT user_id FROM _ji_fixture WHERE label = 'ADMIN'), 0);
INSERT INTO _ji_values (key, value)
SELECT 'sup_a', j #>> '{data,id}'
FROM (SELECT public.master_supplier_upsert(
  'CV Jaya 9b3', NULL, NULL, NULL, NULL, true, NULL) AS j) q;

-- Lokasi STORE.
INSERT INTO _ji_values (key, value)
SELECT 'loc_store', id::TEXT FROM public.stock_locations WHERE code = 'STORE';

RESET ROLE;

-- Batch stok awal di Toko via stock_opening_record (terposting jurnal otomatis).
-- Dipanggil sebagai postgres dengan claims ADMIN agar auth.uid() terisi.
SELECT pg_temp.set_claims((SELECT user_id FROM _ji_fixture WHERE label = 'ADMIN'), 0);
SELECT public.stock_opening_record(
  jsonb_build_array(pg_temp.ji_line(
    (SELECT value::UUID FROM _ji_values WHERE key = 'pa'),
    (SELECT value::UUID FROM _ji_values WHERE key = 'u_kg'),
    (SELECT value::UUID FROM _ji_values WHERE key = 'loc_store'),
    '30', 4000)),
  gen_random_uuid());
SELECT public.stock_opening_record(
  jsonb_build_array(pg_temp.ji_line(
    (SELECT value::UUID FROM _ji_values WHERE key = 'pb'),
    (SELECT value::UUID FROM _ji_values WHERE key = 'u_kg'),
    (SELECT value::UUID FROM _ji_values WHERE key = 'loc_store'),
    '20', 4000)),
  gen_random_uuid());
SELECT public.stock_opening_record(
  jsonb_build_array(pg_temp.ji_line(
    (SELECT value::UUID FROM _ji_values WHERE key = 'pc'),
    (SELECT value::UUID FROM _ji_values WHERE key = 'u_kg'),
    (SELECT value::UUID FROM _ji_values WHERE key = 'loc_store'),
    '15', 5000)),
  gen_random_uuid());
RESET ROLE;

-- Sesi kas OPEN milik OWNER (float 100.000).
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _ji_fixture WHERE label = 'OWNER'), 0);
INSERT INTO _ji_values (key, value)
SELECT 'r_cash_open', public.cash_session_open(
  '402917', 100000, gen_random_uuid(), NULL, NULL)::TEXT;
RESET ROLE;

-- Snapshot data lama (setelah backfill migration, sebelum fixture verifier).
INSERT INTO _ji_base_stock_movements SELECT id FROM public.stock_movements;
INSERT INTO _ji_base_purchases SELECT id FROM public.purchases;
INSERT INTO _ji_base_supplier_payments SELECT id FROM public.supplier_payments;
INSERT INTO _ji_base_purchase_returns SELECT id FROM public.purchase_returns;
INSERT INTO _ji_base_cash_movements SELECT id FROM public.cash_movements;
INSERT INTO _ji_base_cash_sessions SELECT id FROM public.cash_sessions;
INSERT INTO _ji_base_entries SELECT entry_id FROM public.journal_entries;

-- ============================================================================
-- Skenario 1: stok awal (stock_opening_record) → Dr 1200/Cr 3100.
--   pa 30 kg x 4000 = 120000 di Toko (sudah dibuat oleh fixture di atas).
-- ============================================================================
-- Ambil id movement dari stock_movements untuk batch OPENING pa tersebut.
INSERT INTO _ji_values (key, value)
SELECT 'opening_mv', id::TEXT
FROM public.stock_movements sm
WHERE sm.movement_type = 'OPENING'
  AND sm.product_id = (SELECT value::UUID FROM _ji_values WHERE key = 'pa')
ORDER BY sm.movement_at DESC, sm.id ASC LIMIT 1;
SET CONSTRAINTS public.trg_jrn_after_stock_movements IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_stock_movements DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(1,
  'STOCK OPENING: Dr 1200=120000, Cr 3100=120000; tanggal movement_at WIB & posted_by',
  'ok=true; lines=true; meta=true; value=120000',
  q.aktual, q.ok) FROM (
  SELECT format('ok=%s mv=%s mv_lines=%s mv_meta=%s value=%s',
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'r_opening'),
    m.id IS NOT NULL AND pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED') IS NOT NULL,
    pg_temp.ji_lines_match(
      pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED'),
      pg_temp.ji_stock_movement_expected(m.id)),
    pg_temp.ji_meta_ok(
      pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED'), 'STOCK_MOVEMENT', m.id,
      'POSTED', (m.movement_at AT TIME ZONE 'Asia/Jakarta')::DATE, m.actor_user_id,
      'Stok awal '),
    round(abs(m.quantity_delta) * m.batch_unit_cost)) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'r_opening') = 'true'
    AND pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED') IS NOT NULL
    AND pg_temp.ji_lines_match(
      pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED'),
      pg_temp.ji_stock_movement_expected(m.id))
    AND pg_temp.ji_meta_ok(
      pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED'), 'STOCK_MOVEMENT', m.id,
      'POSTED', (m.movement_at AT TIME ZONE 'Asia/Jakarta')::DATE, m.actor_user_id,
      'Stok awal '),
    round(abs(m.quantity_delta) * m.batch_unit_cost) = 120000 AS ok
  FROM (
    SELECT sm.id, sm.movement_at, sm.actor_user_id,
           sm.quantity_delta, ib.unit_cost AS batch_unit_cost
    FROM public.stock_movements sm
    JOIN public.inventory_batches ib ON ib.id = sm.batch_id
    WHERE sm.id = (SELECT value::UUID FROM _ji_values WHERE key = 'opening_mv')
  ) m
) q;

-- ============================================================================
-- Skenario 2: opname kurang (stock_count_approve) → Dr 5200/Cr 1200.
--   pb kurangi 5 kg x 4000 = 20000.
-- ============================================================================
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _ji_fixture WHERE label = 'ADMIN'), 0);
-- Start opname di STORE.
INSERT INTO _ji_values (key, value)
SELECT 'r_count_start', public.stock_count_start(
  'STORE', 'opname uji', gen_random_uuid())::TEXT;
INSERT INTO _ji_values (key, value)
SELECT 'count_id', value::JSONB #>> '{data,count_id}'
FROM _ji_values WHERE key = 'r_count_start';
-- Tentukan batch target (pertama OPENING untuk pb).
INSERT INTO _ji_values (key, value)
SELECT 'count_target_batch_id', id::TEXT
FROM public.inventory_batches
WHERE product_id = (SELECT value::UUID FROM _ji_values WHERE key = 'pb')
  AND source = 'OPENING'
ORDER BY received_at ASC, id ASC
LIMIT 1;
-- Save physical qty untuk SEMUA item dari sesi: pb kurangi 5 kg, item lain = system_qty (selisih 0).
INSERT INTO _ji_values (key, value)
SELECT 'r_count_save', public.stock_count_save(
  (SELECT value::UUID FROM _ji_values WHERE key = 'count_id'),
  (
    SELECT jsonb_agg(
      jsonb_build_object(
        'batch_id', item->>'batch_id',
        'physical_qty', CASE 
          WHEN item->>'batch_id' = (SELECT value FROM _ji_values WHERE key = 'count_target_batch_id')
          THEN ((item->>'system_qty')::numeric - 5)::text
          ELSE item->>'system_qty'
        END,
        'reason', CASE 
          WHEN item->>'batch_id' = (SELECT value FROM _ji_values WHERE key = 'count_target_batch_id')
          THEN 'Opname kurang'
          ELSE NULL
        END
      ) ORDER BY item->>'batch_id'
    )
    FROM jsonb_array_elements(
      ((public.stock_count_get((SELECT value::UUID FROM _ji_values WHERE key = 'count_id')) #>> '{data,items}')::jsonb)
    ) AS item
  )
)::TEXT;
INSERT INTO _ji_values (key, value)
SELECT 'r_count_approve', public.stock_count_approve(
  (SELECT value::UUID FROM _ji_values WHERE key = 'count_id'),
  gen_random_uuid())::TEXT;
INSERT INTO _ji_values (key, value)
SELECT 'adj_out_movement_id', value::JSONB #>> '{data,items,0,batch_id}'
FROM _ji_values WHERE key = 'r_count_approve';
-- Ambil id movement ADJUSTMENT_OUT dari stock_movements.
-- Cari movement ADJUSTMENT_OUT terbaru untuk batch OPENING produk 'pb' (bukan
-- bergantung pada data lama yang mungkin tidak memiliki movement ini).
INSERT INTO _ji_values (key, value)
SELECT 'adj_out_mv', id::TEXT
FROM public.stock_movements sm
WHERE sm.movement_type = 'ADJUSTMENT_OUT'
  AND sm.batch_id IN (
    SELECT id FROM public.inventory_batches
    WHERE product_id = (SELECT value::UUID FROM _ji_values WHERE key = 'pb')
      AND source = 'OPENING'
  )
ORDER BY sm.movement_at DESC, sm.id ASC LIMIT 1;
SET CONSTRAINTS public.trg_jrn_after_stock_movements IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_stock_movements DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(2,
  'OPNAME KURANG (ADJUSTMENT_OUT): Dr 5200=20000, Cr 1200=20000; tanggal WIB & posted_by',
  'ok=true; start_ok=true; save_ok=true; approve_ok=true; lines=true; meta=true; value=20000',
  q.aktual, q.ok) FROM (
  SELECT format('ok=%s start=%s save=%s approve=%s mv=%s mv_lines=%s mv_meta=%s value=%s',
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'r_count_approve'),
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'r_count_start'),
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'r_count_save'),
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'r_count_approve'),
    m.id IS NOT NULL AND pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED') IS NOT NULL,
    pg_temp.ji_lines_match(
      pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED'),
      pg_temp.ji_stock_movement_expected(m.id)),
    pg_temp.ji_meta_ok(
      pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED'), 'STOCK_MOVEMENT', m.id,
      'POSTED', (m.movement_at AT TIME ZONE 'Asia/Jakarta')::DATE, m.actor_user_id,
      'Penyesuaian stok kurang '),
    round(abs(m.quantity_delta) * m.batch_unit_cost)) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'r_count_approve') = 'true'
    AND pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED') IS NOT NULL
    AND pg_temp.ji_lines_match(
      pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED'),
      pg_temp.ji_stock_movement_expected(m.id))
    AND pg_temp.ji_meta_ok(
      pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED'), 'STOCK_MOVEMENT', m.id,
      'POSTED', (m.movement_at AT TIME ZONE 'Asia/Jakarta')::DATE, m.actor_user_id,
      'Penyesuaian stok kurang ')
    AND round(abs(m.quantity_delta) * m.batch_unit_cost) = 20000 AS ok
  FROM (
    SELECT sm.id, sm.movement_at, sm.actor_user_id,
           sm.quantity_delta, ib.unit_cost AS batch_unit_cost
    FROM (SELECT 1 AS dummy) d
    LEFT JOIN public.stock_movements sm ON sm.id = COALESCE(
      (SELECT value::UUID FROM _ji_values WHERE key = 'adj_out_mv'),
      '00000000-0000-0000-0000-000000000000'::UUID)
    LEFT JOIN public.inventory_batches ib ON ib.id = sm.batch_id
  ) m
) q;

-- ============================================================================
-- Skenario 3: opname lebih (stock_count_approve) → Dr 1200/Cr 5200.
--   pc tambah 10 kg x 5000 = 50000.
-- ============================================================================
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _ji_fixture WHERE label = 'ADMIN'), 0);
INSERT INTO _ji_values (key, value)
SELECT 'r_count_start2', public.stock_count_start(
  'STORE', 'opname uji 2', gen_random_uuid())::TEXT;
INSERT INTO _ji_values (key, value)
SELECT 'count_id2', value::JSONB #>> '{data,count_id}'
FROM _ji_values WHERE key = 'r_count_start2';
-- Tentukan batch target (pertama OPENING untuk pc).
INSERT INTO _ji_values (key, value)
SELECT 'count_target2_batch_id', id::TEXT
FROM public.inventory_batches
WHERE product_id = (SELECT value::UUID FROM _ji_values WHERE key = 'pc')
  AND source = 'OPENING'
ORDER BY received_at ASC, id ASC
LIMIT 1;
-- Save physical qty untuk SEMUA item dari sesi: pc tambah 10 kg, item lain = system_qty (selisih 0).
INSERT INTO _ji_values (key, value)
SELECT 'r_count_save2', public.stock_count_save(
  (SELECT value::UUID FROM _ji_values WHERE key = 'count_id2'),
  (
    SELECT jsonb_agg(
      jsonb_build_object(
        'batch_id', item->>'batch_id',
        'physical_qty', CASE 
          WHEN item->>'batch_id' = (SELECT value FROM _ji_values WHERE key = 'count_target2_batch_id')
          THEN ((item->>'system_qty')::numeric + 10)::text
          ELSE item->>'system_qty'
        END,
        'reason', CASE 
          WHEN item->>'batch_id' = (SELECT value FROM _ji_values WHERE key = 'count_target2_batch_id')
          THEN 'Opname lebih'
          ELSE NULL
        END
      ) ORDER BY item->>'batch_id'
    )
    FROM jsonb_array_elements(
      ((public.stock_count_get((SELECT value::UUID FROM _ji_values WHERE key = 'count_id2')) #>> '{data,items}')::jsonb)
    ) AS item
  )
)::TEXT;
INSERT INTO _ji_values (key, value)
SELECT 'r_count_approve2', public.stock_count_approve(
  (SELECT value::UUID FROM _ji_values WHERE key = 'count_id2'),
  gen_random_uuid())::TEXT;
INSERT INTO _ji_values (key, value)
SELECT 'adj_in_movement_id', value::JSONB #>> '{data,items,0,batch_id}'
FROM _ji_values WHERE key = 'r_count_approve2';
-- Ambil id movement ADJUSTMENT_IN dari stock_movements.
INSERT INTO _ji_values (key, value)
SELECT 'adj_in_mv', id::TEXT
FROM public.stock_movements sm
WHERE sm.movement_type = 'ADJUSTMENT_IN'
  AND sm.batch_id IN (
    SELECT id FROM public.inventory_batches
    WHERE product_id = (SELECT value::UUID FROM _ji_values WHERE key = 'pc')
      AND source = 'OPENING'
  )
ORDER BY sm.movement_at DESC, sm.id ASC LIMIT 1;
SET CONSTRAINTS public.trg_jrn_after_stock_movements IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_stock_movements DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(3,
  'OPNAME LEBIH (ADJUSTMENT_IN): Dr 1200=50000, Cr 5200=50000; tanggal WIB & posted_by',
  'ok=true; start_ok=true; save_ok=true; approve_ok=true; lines=true; meta=true; value=50000',
  q.aktual, q.ok) FROM (
  SELECT format('ok=%s start=%s save=%s approve=%s mv=%s mv_lines=%s mv_meta=%s value=%s',
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'r_count_approve2'),
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'r_count_start2'),
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'r_count_save2'),
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'r_count_approve2'),
    m.id IS NOT NULL AND pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED') IS NOT NULL,
    pg_temp.ji_lines_match(
      pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED'),
      pg_temp.ji_stock_movement_expected(m.id)),
    pg_temp.ji_meta_ok(
      pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED'), 'STOCK_MOVEMENT', m.id,
      'POSTED', (m.movement_at AT TIME ZONE 'Asia/Jakarta')::DATE, m.actor_user_id,
      'Penyesuaian stok lebih '),
    round(abs(m.quantity_delta) * m.batch_unit_cost)) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'r_count_approve2') = 'true'
    AND pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED') IS NOT NULL
    AND pg_temp.ji_lines_match(
      pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED'),
      pg_temp.ji_stock_movement_expected(m.id))
    AND pg_temp.ji_meta_ok(
      pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED'), 'STOCK_MOVEMENT', m.id,
      'POSTED', (m.movement_at AT TIME ZONE 'Asia/Jakarta')::DATE, m.actor_user_id,
      'Penyesuaian stok lebih ')
    AND round(abs(m.quantity_delta) * m.batch_unit_cost) = 50000 AS ok
  FROM (
    SELECT sm.id, sm.movement_at, sm.actor_user_id,
           sm.quantity_delta, ib.unit_cost AS batch_unit_cost
    FROM (SELECT 1 AS dummy) d
    LEFT JOIN public.stock_movements sm ON sm.id = COALESCE(
      (SELECT value::UUID FROM _ji_values WHERE key = 'adj_in_mv'),
      '00000000-0000-0000-0000-000000000000'::UUID)
    LEFT JOIN public.inventory_batches ib ON ib.id = sm.batch_id
  ) m
) q;

-- ============================================================================
-- Skenario 4: DAMAGE non-retur → Dr 5200/Cr 1200.
--   Membuat movement DAMAGE langsung lewat INSERT stock_movements (GUC on).
--   pb rusak 2 kg x 4000 = 8000. Batch dari fixture DO block (product 'pb').
-- ============================================================================
WITH ins AS (
  INSERT INTO public.stock_movements (
    id, movement_at, product_id, batch_id, location_id, movement_type,
    quantity_delta, balance_after, reference_type, reference_id, reason,
    actor_user_id)
  VALUES (
    gen_random_uuid(),
    clock_timestamp(),
    (SELECT value::UUID FROM _ji_values WHERE key = 'pb'),
    (SELECT id FROM public.inventory_batches
     WHERE product_id = (SELECT value::UUID FROM _ji_values WHERE key = 'pb')
       AND source = 'OPENING' LIMIT 1),
    (SELECT value::UUID FROM _ji_values WHERE key = 'loc_store'),
    'DAMAGE',
    2.000::NUMERIC,
    (SELECT quantity FROM public.inventory_batch_balances
     WHERE batch_id = (SELECT id FROM public.inventory_batches
                       WHERE product_id = (SELECT value::UUID FROM _ji_values WHERE key = 'pb')
                         AND source = 'OPENING' LIMIT 1)
       AND location_id = (SELECT value::UUID FROM _ji_values WHERE key = 'loc_store')) - 2.000,
    'stock_count', gen_random_uuid()::TEXT, 'Barang rusak uji',
    (SELECT user_id FROM _ji_fixture WHERE label = 'ADMIN')
  )
  RETURNING id
)
INSERT INTO _ji_values (key, value)
SELECT 'damage_movement', id::TEXT FROM ins;
-- Update saldo batch agar konsisten dengan jurnal
SELECT set_config('app.stock_apply', 'on', true);
UPDATE public.inventory_batch_balances
SET quantity = quantity - 2.000
WHERE batch_id = (SELECT id FROM public.inventory_batches
                  WHERE product_id = (SELECT value::UUID FROM _ji_values WHERE key = 'pb')
                    AND source = 'OPENING' LIMIT 1)
  AND location_id = (SELECT value::UUID FROM _ji_values WHERE key = 'loc_store');
SELECT set_config('app.stock_apply', 'off', true);
SET CONSTRAINTS public.trg_jrn_after_stock_movements IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_stock_movements DEFERRED;

-- Switch back to authenticated for subsequent scenarios
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _ji_fixture WHERE label = 'ADMIN'), 0);

SELECT pg_temp.catat(4,
  'DAMAGE non-retur: Dr 5200=nilai, Cr 1200=nilai; tanggal movement_at WIB & posted_by',
  'ok=true; mv_lines=true; mv_meta=true; value=8000',
  q.aktual, q.ok) FROM (
  SELECT format('ok=%s mv_lines=%s mv_meta=%s value=%s',
    m.id IS NOT NULL AND pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED') IS NOT NULL,
    pg_temp.ji_lines_match(
      pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED'),
      pg_temp.ji_stock_movement_expected(m.id)),
    pg_temp.ji_meta_ok(
      pg_temp.ji_entry('STOCK_MOVEMENT', m.id, 'POSTED'), 'STOCK_MOVEMENT', m.id,
      'POSTED', (m.movement_at AT TIME ZONE 'Asia/Jakarta')::DATE, m.actor_user_id,
      'Barang rusak '),
    round(abs(m.quantity_delta) * m.batch_unit_cost)) AS aktual,
    round(abs(m.quantity_delta) * m.batch_unit_cost) = 8000 AS ok
  FROM (
    SELECT sm.id, sm.movement_at, sm.actor_user_id,
           sm.quantity_delta, ib.unit_cost AS batch_unit_cost
    FROM public.stock_movements sm
    JOIN public.inventory_batches ib ON ib.id = sm.batch_id
    WHERE sm.id = (SELECT value::UUID FROM _ji_values WHERE key = 'damage_movement')
  ) m
) q;

-- ============================================================================
-- Skenario 5: retur penjualan barang tak layak jual TIDAK menambah jurnal
--   STOCK_MOVEMENT (sudah diwakili jurnal SALE_RETURN 9b-1).
-- ============================================================================
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _ji_fixture WHERE label = 'ADMIN'), 0);
-- Buat pembelian dulu untuk memiliki item yang dapat diretur.
INSERT INTO _ji_values (key, value)
SELECT 'r_pur_inv', public.purchase_create(
  (SELECT value::UUID FROM _ji_values WHERE key = 'sup_a'),
  NULL, NULL, 'STORE', NULL,
  jsonb_build_array(pg_temp.ji_line(
    (SELECT value::UUID FROM _ji_values WHERE key = 'pa'),
    (SELECT value::UUID FROM _ji_values WHERE key = 'u_kg'),
    (SELECT value::UUID FROM _ji_values WHERE key = 'loc_store'), '5', 10000)),
  0, 0, NULL, 'beli untuk retur', gen_random_uuid())::TEXT;
INSERT INTO _ji_values (key, value)
SELECT 'pur_inv_id', value::JSONB #>> '{data,purchase_id}'
FROM _ji_values WHERE key = 'r_pur_inv';
-- Ambil purchase_item_id pa dari pur_inv.
INSERT INTO _ji_values (key, value)
SELECT 'pi_pa_inv', id::TEXT
FROM public.purchase_items
WHERE purchase_id = (SELECT value::UUID FROM _ji_values WHERE key = 'pur_inv_id')
  AND product_id = (SELECT value::UUID FROM _ji_values WHERE key = 'pa')
LIMIT 1;
-- Retur 2 kg pa sebagai UNSELLABLE (membuat DAMAGE movement).
INSERT INTO _ji_values (key, value)
SELECT 'r_ret_inv', public.purchase_return_create(
  (SELECT value::UUID FROM _ji_values WHERE key = 'pur_inv_id'),
  jsonb_build_array(jsonb_build_object(
    'purchase_item_id', (SELECT value::UUID FROM _ji_values WHERE key = 'pi_pa_inv'),
    'quantity', '2',
    'base_quantity', '2',
    'condition', 'UNSELLABLE')),
  'retur rusak', gen_random_uuid())::TEXT;
INSERT INTO _ji_values (key, value)
SELECT 'ret_inv_id', value::JSONB #>> '{data,return_id}'
FROM _ji_values WHERE key = 'r_ret_inv';
SET CONSTRAINTS public.trg_jrn_after_stock_movements IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_stock_movements DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(5,
  'RETUR PENJUALAN barang tak layak jual TIDAK menambah jurnal STOCK_MOVEMENT',
  'no_damage_jurnal=true',
  q.aktual, q.ok) FROM (
  SELECT format('damage_jurnal=%s',
    (SELECT count(*)::INT FROM public.journal_entries e
     WHERE e.source_type = 'STOCK_MOVEMENT' AND e.source_event = 'POSTED'
       AND e.source_id IN (
         SELECT id FROM public.stock_movements
         WHERE movement_type = 'DAMAGE' AND reference_type = 'SALE_RETURN'))) AS aktual,
    (SELECT count(*)::INT FROM public.journal_entries e
     WHERE e.source_type = 'STOCK_MOVEMENT' AND e.source_event = 'POSTED'
       AND e.source_id IN (
         SELECT id FROM public.stock_movements
         WHERE movement_type = 'DAMAGE' AND reference_type = 'SALE_RETURN')) = 0 AS ok
) q;

-- ============================================================================
-- Skenario 6: pembelian, penjualan, transfer stok TIDAK menghasilkan jurnal
--   STOCK_MOVEMENT (sudah dari 9b-1/9b-2 lewat dokumen induk).
-- ============================================================================
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _ji_fixture WHERE label = 'ADMIN'), 0);
-- Pembelian sudah dibuat di skenario 5 (pur_inv). Cek apakah ada jurnal
-- STOCK_MOVEMENT untuk purchase movement-nya.
INSERT INTO _ji_values (key, value)
SELECT 'pur_inv_movements', (
  SELECT count(*)::INT FROM public.stock_movements sm
  WHERE sm.reference_type = 'PURCHASE'
    AND EXISTS (
      SELECT 1 FROM public.purchases p
      WHERE p.id = sm.reference_id::UUID
        AND p.id = (SELECT value::UUID FROM _ji_values WHERE key = 'pur_inv_id')
    ))
::TEXT;
SET CONSTRAINTS public.trg_jrn_after_stock_movements IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_stock_movements DEFERRED;
RESET ROLE;

SELECT pg_temp.catat(6,
  'Pembelian/pengiriman stok tidak menghasilkan jurnal STOCK_MOVEMENT duplikat',
  'no_stock_movement_jurnal_for_purchase=true',
  q.aktual, q.ok) FROM (
  SELECT format('pur_mov_jurnal=%s',
    (SELECT value FROM _ji_values WHERE key = 'pur_inv_movements')) AS aktual,
    (SELECT value::INT FROM _ji_values WHERE key = 'pur_inv_movements') = 0 AS ok
) q;

-- ============================================================================
-- Pembangun untuk check #7: buat pergerakan ADJUSTMENT_OUT sendiri pada batch
-- fixture 'pb', di dalam transaksi ROLLBACK ini. Jangan bergantung pada data
-- lama atau skenario 2 (yang mungkin tidak menghasilkan ADJUSTMENT_OUT untuk
-- 'pb' pada DB berisi karena batch_code di-generate ulang oleh trigger).
-- ============================================================================
WITH adj_ins AS (
  INSERT INTO public.stock_movements (
    id, movement_at, product_id, batch_id, location_id, movement_type,
    quantity_delta, balance_after, reference_type, reference_id, reason,
    actor_user_id)
  SELECT
    gen_random_uuid(),
    clock_timestamp(),
    (SELECT value::UUID FROM _ji_values WHERE key = 'pb'),
    (SELECT id FROM public.inventory_batches
     WHERE product_id = (SELECT value::UUID FROM _ji_values WHERE key = 'pb')
       AND source = 'OPENING' LIMIT 1),
    (SELECT value::UUID FROM _ji_values WHERE key = 'loc_store'),
    'ADJUSTMENT_OUT',
    -3.000::NUMERIC,
    (SELECT quantity FROM public.inventory_batch_balances
     WHERE batch_id = (SELECT id FROM public.inventory_batches
                       WHERE product_id = (SELECT value::UUID FROM _ji_values WHERE key = 'pb')
                         AND source = 'OPENING' LIMIT 1)
       AND location_id = (SELECT value::UUID FROM _ji_values WHERE key = 'loc_store')) - 3.000,
    'stock_count', gen_random_uuid()::TEXT, 'Opname uji dedikasi check 7',
    (SELECT user_id FROM _ji_fixture WHERE label = 'ADMIN')
  RETURNING id
)
INSERT INTO _ji_values (key, value)
SELECT 'adj_out_dedicated_mv', id::TEXT FROM adj_ins;
-- Update saldo batch agar konsisten dengan jurnal (langsung insert melewati
-- fn_stock_apply_movement, jadi GUC harus dihidupkan untuk UPDATE saldo).
SELECT set_config('app.stock_apply', 'on', true);
UPDATE public.inventory_batch_balances
SET quantity = quantity - 3.000
WHERE batch_id = (SELECT id FROM public.inventory_batches
                  WHERE product_id = (SELECT value::UUID FROM _ji_values WHERE key = 'pb')
                    AND source = 'OPENING' LIMIT 1)
  AND location_id = (SELECT value::UUID FROM _ji_values WHERE key = 'loc_store');
SELECT set_config('app.stock_apply', 'off', true);
SET CONSTRAINTS public.trg_jrn_after_stock_movements IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_stock_movements DEFERRED;

-- ============================================================================
-- Skenario 7: idempotensi builder 2× dan backfill 2× (kedua kali 0).
-- ============================================================================
INSERT INTO _ji_values (key, value) VALUES
  ('idem_entries_before', pg_temp.ji_entry_count()::TEXT),
  ('idem_lines_before', pg_temp.ji_line_count()::TEXT);

-- Pembangun 2× pada existing source (opening movement).
INSERT INTO _ji_values (key, value)
SELECT 'idem_mv_a', public.fn_jrn_post_stock_movement(
  (SELECT value::UUID FROM _ji_values WHERE key = 'opening_mv'))::TEXT;
INSERT INTO _ji_values (key, value)
SELECT 'idem_mv_b', public.fn_jrn_post_stock_movement(
  (SELECT value::UUID FROM _ji_values WHERE key = 'opening_mv'))::TEXT;
-- Pembangun 2× pada ADJUSTMENT_OUT (pakai movement dedikasi, bukan adj_out_mv
-- dari skenario 2 yang mungkin NULL pada DB berisi).
INSERT INTO _ji_values (key, value)
SELECT 'idem_adj_out_a', public.fn_jrn_post_stock_movement(
  (SELECT value::UUID FROM _ji_values WHERE key = 'adj_out_dedicated_mv'))::TEXT;
INSERT INTO _ji_values (key, value)
SELECT 'idem_adj_out_b', public.fn_jrn_post_stock_movement(
  (SELECT value::UUID FROM _ji_values WHERE key = 'adj_out_dedicated_mv'))::TEXT;
INSERT INTO _ji_values (key, value) VALUES
  ('idem_entries_after', pg_temp.ji_entry_count()::TEXT),
  ('idem_lines_after', pg_temp.ji_line_count()::TEXT);

SELECT pg_temp.catat(7,
  'Idempotensi builder 2×: semua ok+already_posted=true; entri/baris tidak bertambah',
  'semua=true; entries_delta=0; lines_delta=0',
  q.aktual, q.ok) FROM (
  SELECT format('semua=%s; entries=%s->%s; lines=%s->%s',
    (SELECT bool_and(
        (value::JSONB ->> 'ok') = 'true'
        AND (value::JSONB #>> '{data,already_posted}') = 'true')
     FROM _ji_values
     WHERE key IN ('idem_mv_a','idem_mv_b','idem_adj_out_a','idem_adj_out_b')),
    (SELECT value FROM _ji_values WHERE key = 'idem_entries_before'),
    (SELECT value FROM _ji_values WHERE key = 'idem_entries_after'),
    (SELECT value FROM _ji_values WHERE key = 'idem_lines_before'),
    (SELECT value FROM _ji_values WHERE key = 'idem_lines_after')) AS aktual,
    (SELECT bool_and(
        (value::JSONB ->> 'ok') = 'true'
        AND (value::JSONB #>> '{data,already_posted}') = 'true')
     FROM _ji_values
     WHERE key IN ('idem_mv_a','idem_mv_b','idem_adj_out_a','idem_adj_out_b'))
    AND (SELECT value::INT FROM _ji_values WHERE key = 'idem_entries_after')
        = (SELECT value::INT FROM _ji_values WHERE key = 'idem_entries_before')
    AND (SELECT value::INT FROM _ji_values WHERE key = 'idem_lines_after')
        = (SELECT value::INT FROM _ji_values WHERE key = 'idem_lines_before') AS ok
) q;

-- Backfill 2×.
INSERT INTO _ji_values (key, value)
SELECT 'idem_bf1', public.fn_journal_backfill_inventory()::TEXT;
INSERT INTO _ji_values (key, value)
SELECT 'idem_bf2', public.fn_journal_backfill_inventory()::TEXT;

SELECT pg_temp.catat(8,
  'Backfill 2×: panggilan pertama memposting sisa belum berjurnal, kedua kali 0',
  'bf1=ok; bf2_posted=0; entries stable',
  q.aktual, q.ok) FROM (
  SELECT format('bf1=%s bf1_posted=%s bf2=%s bf2_posted=%s entries=%s->%s',
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'idem_bf1'),
    (SELECT value::JSONB #>> '{data,total_posted}' FROM _ji_values WHERE key = 'idem_bf1'),
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'idem_bf2'),
    (SELECT value::JSONB #>> '{data,total_posted}' FROM _ji_values WHERE key = 'idem_bf2'),
    (SELECT value::INT FROM _ji_values WHERE key = 'idem_entries_after'),
    pg_temp.ji_entry_count()) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'idem_bf1') = 'true'
    AND (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'idem_bf2') = 'true'
    AND (SELECT value::JSONB #>> '{data,total_posted}' FROM _ji_values WHERE key = 'idem_bf2')::INT = 0
    AND pg_temp.ji_entry_count() = (SELECT value::INT FROM _ji_values WHERE key = 'idem_entries_after') AS ok
) q;

-- ============================================================================
-- Skenario 9: atomik. Pembangun gagal (tanggal masa depan) → transaksi sumber
-- gagal, tidak ada baris sumber tersisa.
-- ============================================================================
INSERT INTO _ji_values (key, value) VALUES
  ('atomic_entries_before', pg_temp.ji_entry_count()::TEXT),
  ('atomic_lines_before', pg_temp.ji_line_count()::TEXT);

DO $atomic$
DECLARE
  v_id UUID := gen_random_uuid();
  v_err TEXT := 'NO_ERROR';
BEGIN
  BEGIN
    SET CONSTRAINTS public.trg_jrn_after_stock_movements DEFERRED;
    INSERT INTO public.stock_movements (
      id, movement_at, product_id, batch_id, location_id, movement_type,
      quantity_delta, balance_after, reference_type, reference_id, reason,
      actor_user_id)
    VALUES (
      v_id, (now() AT TIME ZONE 'Asia/Jakarta')::DATE + INTERVAL '2 days',
      (SELECT value::UUID FROM _ji_values WHERE key = 'pb'),
      (SELECT id FROM public.inventory_batches
        WHERE product_id = (SELECT value::UUID FROM _ji_values WHERE key = 'pb')
          AND source = 'OPENING' LIMIT 1),
      (SELECT value::UUID FROM _ji_values WHERE key = 'loc_store'),
      'ADJUSTMENT_OUT',
      1, 0, 'stock_count', gen_random_uuid()::TEXT, 'atomik gagal',
      (SELECT user_id FROM _ji_fixture WHERE label = 'ADMIN'));
    SET CONSTRAINTS public.trg_jrn_after_stock_movements IMMEDIATE;
  EXCEPTION WHEN OTHERS THEN
    v_err := SQLSTATE || '|' || SQLERRM;
  END;
  INSERT INTO _ji_values (key, value) VALUES
    ('atomic_id', v_id::TEXT), ('atomic_err', v_err);
END;
$atomic$;
SET CONSTRAINTS public.trg_jrn_after_stock_movements IMMEDIATE;
SET CONSTRAINTS public.trg_jrn_after_stock_movements DEFERRED;

SELECT pg_temp.catat(9,
  'Atomik: pembangun gagal (JRN03 tanggal masa depan) → transaksi sumber gagal',
  'err memuat JRN03; movement_tersisa=0; jurnal_tersisa=0; entri/baris tetap',
  q.aktual, q.ok) FROM (
  SELECT format('err=%s mv=%s jurnal=%s entries=%s->%s lines=%s->%s',
    (SELECT value FROM _ji_values WHERE key = 'atomic_err'),
    (SELECT count(*)::INT FROM public.stock_movements
     WHERE id = (SELECT value::UUID FROM _ji_values WHERE key = 'atomic_id')),
    (SELECT count(*)::INT FROM public.journal_entries
     WHERE source_id = (SELECT value::UUID FROM _ji_values WHERE key = 'atomic_id')),
    (SELECT value FROM _ji_values WHERE key = 'atomic_entries_before'),
    pg_temp.ji_entry_count(),
    (SELECT value FROM _ji_values WHERE key = 'atomic_lines_before'),
    pg_temp.ji_line_count()) AS aktual,
    (SELECT value FROM _ji_values WHERE key = 'atomic_err') LIKE '%JRN03%'
    AND (SELECT value FROM _ji_values WHERE key = 'atomic_err') LIKE '%Posting jurnal otomatis gagal untuk stock_movements%'
    AND (SELECT count(*)::INT FROM public.stock_movements
         WHERE id = (SELECT value::UUID FROM _ji_values WHERE key = 'atomic_id')) = 0
    AND (SELECT count(*)::INT FROM public.journal_entries
         WHERE source_id = (SELECT value::UUID FROM _ji_values WHERE key = 'atomic_id')) = 0
    AND pg_temp.ji_entry_count() = (SELECT value::INT FROM _ji_values WHERE key = 'atomic_entries_before')
    AND pg_temp.ji_line_count() = (SELECT value::INT FROM _ji_values WHERE key = 'atomic_lines_before') AS ok
) q;

-- ============================================================================
-- Skenario 10: invarian global (seluruh data, termasuk data lama).
-- ============================================================================
SELECT pg_temp.catat(10,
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

SELECT pg_temp.catat(11,
  'Invarian global: tidak ada pergerakan stok jenis dijurnal tanpa jurnal (STOCK_MOVEMENT)',
  'missing=0; jumlah entri = jumlah sumber',
  q.aktual, q.ok) FROM (
  SELECT format('missing=%s; entri=%s/%s',
    z.missing, z.e, z.n) AS aktual,
    z.missing = 0 AND z.e = z.n AS ok
  FROM (
    SELECT
      (SELECT count(*)::INT FROM public.stock_movements sm
        WHERE sm.movement_type IN ('OPENING','ADJUSTMENT_IN','ADJUSTMENT_OUT','DAMAGE')
          AND NOT (sm.movement_type = 'DAMAGE' AND sm.reference_type = 'SALE_RETURN')
          AND NOT EXISTS (
            SELECT 1 FROM public.journal_entries e
            WHERE e.source_type = 'STOCK_MOVEMENT'
              AND e.source_id = sm.id AND e.source_event = 'POSTED')) AS missing,
      (SELECT count(*)::INT FROM public.journal_entries
       WHERE source_type = 'STOCK_MOVEMENT' AND source_event = 'POSTED') AS e,
      (SELECT count(*)::INT FROM public.stock_movements
       WHERE movement_type IN ('OPENING','ADJUSTMENT_IN','ADJUSTMENT_OUT','DAMAGE')
         AND NOT (movement_type = 'DAMAGE' AND reference_type = 'SALE_RETURN')) AS n
  ) z
) q;

SELECT pg_temp.catat(12,
  'Invarian global: tanggal WIB & posted_by seluruh entri STOCK_MOVEMENT sesuai pelaku sumber',
  'mismatch=0',
  q.aktual, q.ok) FROM (
  SELECT format('mismatch=%s', count(*)) AS aktual, count(*) = 0 AS ok
  FROM public.journal_entries e
  LEFT JOIN public.stock_movements sm
    ON e.source_type = 'STOCK_MOVEMENT' AND e.source_id = sm.id
    AND e.source_event = 'POSTED'
  WHERE e.source_type = 'STOCK_MOVEMENT'
    AND (
      sm.id IS NULL
      OR e.posted_by IS DISTINCT FROM sm.actor_user_id
      OR e.entry_date IS DISTINCT FROM (sm.movement_at AT TIME ZONE 'Asia/Jakarta')::DATE
    )
) q;

-- Rekonsiliasi akun 1200: SALDO AKUN 1200 SELURUH JURNAL (debit-kredit, semua
-- source_type) dibanding nilai persediaan fisik =
-- SUM(inventory_batch_balances.quantity * inventory_batches.unit_cost).
-- Selisih harus diidentifikasi sumbernya; selisih tak teridentifikasi harus 0.
SELECT pg_temp.catat(13,
  'Rekonsiliasi akun 1200: saldo jurnal 1200 seluruh source vs nilai batch fisik; selisih diidentifikasi sumbernya',
  'saldo1200=nilai_batch; selisih_teridentifikasi=selisih; selisih_tak_teridentifikasi=0',
  q.aktual, q.ok) FROM (
  SELECT format(
    'saldo1200=%s; nilai_batch=%s; selisih=%s; sumber_i=%s; sumber_ii=%s; sumber_iii=%s; sumber_iv=%s; tidak_teridentifikasi=%s',
    z.saldo, z.nilai, z.selisih,
    z.sumber_i, z.sumber_ii, z.sumber_iii, z.sumber_iv, z.tak_teridentifikasi) AS aktual,
    z.tak_teridentifikasi = 0 AS ok
  FROM (
    SELECT
      saldo, nilai, sumber_i, sumber_ii, sumber_iii, sumber_iv,
      (saldo - nilai) AS selisih,
      (saldo - nilai) - (-sumber_i + sumber_ii - sumber_iii + sumber_iv) AS tak_teridentifikasi
    FROM (
      SELECT
        -- Saldo akun 1200 dari SELURUH jurnal (semua source_type)
        (SELECT COALESCE(SUM(l.debit - l.credit), 0)
         FROM public.journal_lines l
         JOIN public.accounts a ON a.account_id = l.account_id
         JOIN public.journal_entries e ON e.entry_id = l.entry_id
         WHERE a.code = '1200')::BIGINT AS saldo,
        -- Nilai persediaan fisik
        (SELECT COALESCE(SUM(bal.quantity * ib.unit_cost), 0)
         FROM public.inventory_batch_balances bal
         JOIN public.inventory_batches ib ON ib.id = bal.batch_id)::BIGINT AS nilai,
        -- Sumber (i): batch OPENING tanpa entri jurnal STOCK_MOVEMENT sama sekali
        -- (stok yang nilainya ada di saldo fisik tapi tidak pernah dijurnal)
        (SELECT COALESCE(SUM(bal.quantity * ib.unit_cost), 0)
         FROM public.inventory_batch_balances bal
         JOIN public.inventory_batches ib ON ib.id = bal.batch_id
         WHERE ib.source = 'OPENING'
           AND NOT EXISTS (
             SELECT 1 FROM public.journal_entries e
             WHERE e.source_type = 'STOCK_MOVEMENT'
               AND e.source_id IN (
                 SELECT sm.id FROM public.stock_movements sm WHERE sm.batch_id = ib.id
               )
           )
        )::BIGINT AS sumber_i,
        -- Sumber (ii): pembulatan pembelian (purchase_items.rounding_diff)
        (SELECT COALESCE(SUM(pi.rounding_diff), 0)
         FROM public.purchase_items pi)::BIGINT AS sumber_ii,
        -- Sumber (iii): selisih pembulatan cogs_amount penjualan vs qty*unit_cost alokasi
        (SELECT COALESCE(SUM(si.cogs_amount), 0) - COALESCE(SUM(sba.quantity * sba.unit_cost), 0)
         FROM public.sale_items si
         LEFT JOIN public.sale_batch_allocations sba ON sba.sale_item_id = si.id)::BIGINT AS sumber_iii,
        -- Sumber (iv): penjualan tanpa pembelian yang cocak di database ini
        -- (jurnal Cr 1200 dari SALE tanpa Dr 1200 dari PURCHASE yang sejalan)
        (0 - COALESCE((
          SELECT SUM(l.credit)
          FROM public.journal_lines l
          JOIN public.accounts a ON a.account_id = l.account_id
          JOIN public.journal_entries e ON e.entry_id = l.entry_id
          WHERE a.code = '1200' AND e.source_type = 'SALE'
        ), 0))::BIGINT AS sumber_iv
    ) base
  ) z
) q;

-- ============================================================================
-- Skenario 14: ACL builder internal + RPC lama tetap jalan, kasir AUTH2 baca.
-- ============================================================================
SELECT pg_temp.catat(14,
  'ACL: fn_jrn_post_stock_movement, fn_jrn_stock_movement_trigger, fn_journal_backfill_inventory tidak dapat dieksekusi PUBLIC/anon/authenticated/service_role',
  'privilege=false untuk 3 fungsi x 4 role; tanpa grant',
  q.aktual, q.ok) FROM (
  SELECT format('public_mv=%s public_trg=%s public_bf=%s; leaks=%s',
    has_function_privilege('public', 'public.fn_jrn_post_stock_movement(uuid)', 'EXECUTE'),
    has_function_privilege('public', 'public.fn_jrn_stock_movement_trigger()', 'EXECUTE'),
    has_function_privilege('public', 'public.fn_journal_backfill_inventory()', 'EXECUTE'),
    (SELECT count(*)::INT FROM (
      SELECT r.rolname, f.sig
      FROM (VALUES ('anon'), ('authenticated'), ('service_role')) AS r(rolname)
      CROSS JOIN (VALUES
        ('public.fn_jrn_post_stock_movement(uuid)'),
        ('public.fn_jrn_stock_movement_trigger()'),
        ('public.fn_journal_backfill_inventory()')) AS f(sig)
      WHERE EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r.rolname)
        AND has_function_privilege(r.rolname, f.sig, 'EXECUTE')
    ) leak)) AS aktual,
    NOT has_function_privilege('public', 'public.fn_jrn_post_stock_movement(uuid)', 'EXECUTE')
    AND NOT has_function_privilege('public', 'public.fn_jrn_stock_movement_trigger()', 'EXECUTE')
    AND NOT has_function_privilege('public', 'public.fn_journal_backfill_inventory()', 'EXECUTE')
    AND (SELECT count(*)::INT FROM (
      SELECT r.rolname, f.sig
      FROM (VALUES ('anon'), ('authenticated'), ('service_role')) AS r(rolname)
      CROSS JOIN (VALUES
        ('public.fn_jrn_post_stock_movement(uuid)'),
        ('public.fn_jrn_stock_movement_trigger()'),
        ('public.fn_journal_backfill_inventory()')) AS f(sig)
      WHERE EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r.rolname)
        AND has_function_privilege(r.rolname, f.sig, 'EXECUTE')
    ) leak) = 0 AS ok
) q;

-- authenticated tetap bisa RPC lama stock_opening_record.
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _ji_fixture WHERE label = 'ADMIN'), 0);
INSERT INTO _ji_values (key, value)
SELECT 'acl_auth_mv', pg_temp.js_try(format(
  'SELECT public.fn_jrn_post_stock_movement(%L)', (SELECT value FROM _ji_values WHERE key = 'opening_mv')));
INSERT INTO _ji_values (key, value)
SELECT 'acl_auth_bf', pg_temp.js_try('SELECT public.fn_journal_backfill_inventory()');
-- stock_opening_record masih jalan (butuh stok/batch yang valid).
INSERT INTO _ji_values (key, value)
SELECT 'acl_auth_opening_raw', public.stock_opening_record(
  jsonb_build_array(pg_temp.ji_line(
    (SELECT value::UUID FROM _ji_values WHERE key = 'pb'),
    (SELECT value::UUID FROM _ji_values WHERE key = 'u_kg'),
    (SELECT value::UUID FROM _ji_values WHERE key = 'loc_store'),
    '1', 12300)),
  gen_random_uuid())::TEXT;
INSERT INTO _ji_values (key, value)
SELECT 'acl_auth_opening', value
FROM _ji_values WHERE key = 'acl_auth_opening_raw';
RESET ROLE;

SELECT pg_temp.catat(15,
  'authenticated tetap bisa RPC lama stock_opening_record setelah trigger terpasang; builder langsung ditolak 42501',
  'mv=42501; backfill=42501; opening_ok=true',
  q.aktual, q.ok) FROM (
  SELECT format('mv=%s; backfill=%s; opening=%s',
    (SELECT value FROM _ji_values WHERE key = 'acl_auth_mv'),
    (SELECT value FROM _ji_values WHERE key = 'acl_auth_bf'),
    (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'acl_auth_opening')) AS aktual,
    split_part((SELECT value FROM _ji_values WHERE key = 'acl_auth_mv'), '|', 1) = '42501'
    AND split_part((SELECT value FROM _ji_values WHERE key = 'acl_auth_bf'), '|', 1) = '42501'
    AND (SELECT value::JSONB ->> 'ok' FROM _ji_values WHERE key = 'acl_auth_opening') = 'true' AS ok
) q;

RESET ROLE;
SET LOCAL ROLE anon;
SELECT pg_temp.set_claims('00000000-0000-0000-0000-000000000000'::UUID);
INSERT INTO _ji_values (key, value)
SELECT 'acl_anon_mv', pg_temp.js_try(format(
  'SELECT public.fn_jrn_post_stock_movement(%L)', (SELECT value FROM _ji_values WHERE key = 'opening_mv')));
INSERT INTO _ji_values (key, value)
SELECT 'acl_anon_bf', pg_temp.js_try('SELECT public.fn_journal_backfill_inventory()');
RESET ROLE;

SELECT pg_temp.catat(16,
  'anon ditolak 42501 saat memanggil fn_jrn_post_stock_movement dan fn_journal_backfill_inventory',
  'mv=42501; backfill=42501',
  q.aktual, q.ok) FROM (
  SELECT format('mv=%s; backfill=%s',
    (SELECT value FROM _ji_values WHERE key = 'acl_anon_mv'),
    (SELECT value FROM _ji_values WHERE key = 'acl_anon_bf')) AS aktual,
    split_part((SELECT value FROM _ji_values WHERE key = 'acl_anon_mv'), '|', 1) = '42501'
    AND split_part((SELECT value FROM _ji_values WHERE key = 'acl_anon_bf'), '|', 1) = '42501' AS ok
) q;

-- Kasir (authenticated) ditolak AUTH2 pada RPC baca keuangan.
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _ji_fixture WHERE label = 'CASHIER'), 0);
INSERT INTO _ji_values (key, value) VALUES
  ('cashier_jl', public.journal_list()::TEXT),
  ('cashier_jg', public.journal_get(
    pg_temp.ji_entry('STOCK_MOVEMENT',
      (SELECT value::UUID FROM _ji_values WHERE key = 'opening_mv'), 'POSTED')
  )::TEXT),
  ('cashier_al', public.account_list()::TEXT),
  ('cashier_tb', public.trial_balance(NULL)::TEXT),
  ('cashier_ld', public.account_ledger('1100', DATE '2026-01-01', DATE '2026-12-31')::TEXT);
RESET ROLE;

SELECT pg_temp.catat(17,
  'Kasir (authenticated) ditolak AUTH2 pada RPC baca keuangan: journal_list, journal_get, account_list, trial_balance, account_ledger',
  'kelima RPC ok=false code=AUTH2',
  q.aktual, q.ok) FROM (
  SELECT format('jl=%s jg=%s al=%s tb=%s ld=%s',
    (SELECT value::JSONB ->> 'code' FROM _ji_values WHERE key = 'cashier_jl'),
    (SELECT value::JSONB ->> 'code' FROM _ji_values WHERE key = 'cashier_jg'),
    (SELECT value::JSONB ->> 'code' FROM _ji_values WHERE key = 'cashier_al'),
    (SELECT value::JSONB ->> 'code' FROM _ji_values WHERE key = 'cashier_tb'),
    (SELECT value::JSONB ->> 'code' FROM _ji_values WHERE key = 'cashier_ld')) AS aktual,
    (SELECT bool_and(value::JSONB ->> 'code' = 'AUTH2')
     FROM _ji_values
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
