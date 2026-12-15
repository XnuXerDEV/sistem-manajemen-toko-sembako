-- ============================================================================
-- supabase/verify/stock_counts_verify.sql
-- Tahap 5c: verifikasi stok opname (tabel, trigger, dan enam RPC opname).
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- Tahan terhadap data lain: nama produk fixture berawalan unik per jalankan
-- (ocv-<uuid>), counts daftar dibandingkan sebagai selisih baseline, snapshot
-- opname hanya diassert pada batch fixture, dan opname IN_PROGRESS lama di
-- kedua lokasi dibatalkan dulu lewat jalur resmi (stock_count_cancel) di
-- dalam transaksi uji sebelum fixture dimulai (transaksi di-ROLLBACK di akhir,
-- jadi pembatalan itu tidak permanen). Hasil akhir: satu tabel
-- pemeriksaan | hasil_diharapkan | hasil_aktual | lulus.
-- Jumlah baris hasil: 77 pemeriksaan bernomor + 1 RINGKASAN = 78 baris.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut INTEGER PRIMARY KEY,
  pemeriksaan TEXT NOT NULL,
  hasil_diharapkan TEXT NOT NULL,
  hasil_aktual TEXT,
  lulus BOOLEAN
) ON COMMIT DROP;
CREATE TEMP TABLE _oc_fixture (
  role_code TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _oc_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;
CREATE TEMP TABLE _oc_docs (
  label TEXT PRIMARY KEY,
  count_id UUID NOT NULL,
  doc_number TEXT NOT NULL
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _oc_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE ON _oc_values TO authenticated;
GRANT INSERT, SELECT ON _oc_docs TO authenticated;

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
CREATE OR REPLACE FUNCTION pg_temp.oc_item(
  p_product UUID,
  p_location TEXT,
  p_quantity TEXT,
  p_unit_cost TEXT,
  p_received TEXT DEFAULT NULL,
  p_expires TEXT DEFAULT NULL,
  p_notes TEXT DEFAULT NULL
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product,
    'location_code', p_location,
    'quantity', p_quantity,
    'unit_cost', p_unit_cost,
    'received_at', p_received,
    'expires_at', p_expires,
    'notes', p_notes
  );
$$;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.oc_item(UUID, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT) TO authenticated;

-- Dua tabel opname ada dengan RLS ENABLE dan FORCE.
SELECT pg_temp.catat(1, 'Dua tabel opname ada dengan RLS ENABLE+FORCE',
  '2 tabel; rls=true; force=true', q.aktual, q.ok)
FROM (
  SELECT string_agg(c.relname || '=' || c.relrowsecurity || '/' || c.relforcerowsecurity, ', ' ORDER BY c.relname) AS aktual,
    count(*) = 2 AND bool_and(c.relrowsecurity AND c.relforcerowsecurity) AS ok
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relname IN ('stock_counts', 'stock_count_items')
) q;

-- Kolom wajib tersedia.
SELECT pg_temp.catat(2, 'Kolom wajib tabel opname tersedia',
  'stock_counts 10; stock_count_items 7', q.aktual, q.ok)
FROM (
  SELECT format('counts=%s items=%s',
    (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
      AND table_name = 'stock_counts' AND column_name IN ('id','doc_number','location_id','status','note','started_by','started_at','decided_by','decided_at','cancel_reason')),
    (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
      AND table_name = 'stock_count_items' AND column_name IN ('id','count_id','batch_id','product_id','system_qty','physical_qty','reason'))
  ) AS aktual,
  (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
    AND table_name = 'stock_counts' AND column_name IN ('id','doc_number','location_id','status','note','started_by','started_at','decided_by','decided_at','cancel_reason')) = 10
  AND (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
    AND table_name = 'stock_count_items' AND column_name IN ('id','count_id','batch_id','product_id','system_qty','physical_qty','reason')) = 7 AS ok
) q;

-- Unique partial index: satu opname IN_PROGRESS per lokasi.
SELECT pg_temp.catat(3, 'Unique partial index satu IN_PROGRESS per lokasi',
  'ux_stock_counts_one_in_progress_per_location ada dan partial',
  q.aktual, q.ok)
FROM (
  SELECT format('exists=%s partial=%s pred=%s',
    to_regclass('public.ux_stock_counts_one_in_progress_per_location') IS NOT NULL,
    (SELECT pg_get_indexdef(indexrelid) ILIKE '%WHERE%'
      FROM pg_index WHERE indexrelid = 'public.ux_stock_counts_one_in_progress_per_location'::regclass),
    (SELECT pg_get_expr(indpred, indrelid)
      FROM pg_index WHERE indexrelid = 'public.ux_stock_counts_one_in_progress_per_location'::regclass)) AS aktual,
    to_regclass('public.ux_stock_counts_one_in_progress_per_location') IS NOT NULL
    AND (SELECT pg_get_indexdef(indexrelid) ILIKE '%WHERE%'
      FROM pg_index WHERE indexrelid = 'public.ux_stock_counts_one_in_progress_per_location'::regclass) AS ok
) q;

SELECT pg_temp.catat(4, 'CHECK kunci tabel opname',
  'doc OPN; consistency; status; system; physical',
  q.aktual, q.ok)
FROM (
  SELECT format('doc=%s consistency=%s status=%s system=%s physical=%s',
    EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.stock_counts'::regclass
      AND contype = 'c' AND pg_get_constraintdef(oid) ~ 'OPN-'),
    EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_stock_counts_status_consistency'),
    EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.stock_counts'::regclass
      AND contype = 'c' AND pg_get_constraintdef(oid) ~ 'IN_PROGRESS'),
    EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.stock_count_items'::regclass
      AND contype = 'c' AND pg_get_constraintdef(oid) ~ 'system_qty'),
    EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.stock_count_items'::regclass
      AND contype = 'c' AND pg_get_constraintdef(oid) ~ 'physical_qty')
  ) AS aktual,
  EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.stock_counts'::regclass
    AND contype = 'c' AND pg_get_constraintdef(oid) ~ 'OPN-')
  AND EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_stock_counts_status_consistency')
  AND EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.stock_counts'::regclass
    AND contype = 'c' AND pg_get_constraintdef(oid) ~ 'IN_PROGRESS')
  AND EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.stock_count_items'::regclass
    AND contype = 'c' AND pg_get_constraintdef(oid) ~ 'system_qty')
  AND EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.stock_count_items'::regclass
    AND contype = 'c' AND pg_get_constraintdef(oid) ~ 'physical_qty') AS ok
) q;

-- Policy SELECT hanya OWNER/ADMIN pada kedua tabel.
SELECT pg_temp.catat(5, 'Policy SELECT hanya OWNER/ADMIN pada dua tabel',
  '2 policy SELECT dengan OWNER+ADMIN', q.aktual, q.ok)
FROM (
  SELECT string_agg(p.polname, ', ' ORDER BY p.polname) AS aktual,
    count(*) = 2 AND bool_and(p.polcmd = 'r'
      AND pg_get_expr(p.polqual, p.polrelid) ILIKE '%OWNER%'
      AND pg_get_expr(p.polqual, p.polrelid) ILIKE '%ADMIN%') AS ok
  FROM pg_policy p
  JOIN pg_class c ON c.oid = p.polrelid
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relname IN ('stock_counts', 'stock_count_items')
) q;

-- Tanpa hak tulis langsung; SELECT authenticated ada pada kedua tabel (policy yang membatasi).
SELECT pg_temp.catat(6, 'Tanpa hak tulis langsung ke tabel opname',
  'write=0; select=true', q.aktual, q.ok)
FROM (
  SELECT format('write=%s select=%s',
    (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('stock_counts', 'stock_count_items')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE')),
    (SELECT bool_and(has_table_privilege('authenticated', 'public.' || t, 'SELECT'))
      FROM unnest(ARRAY['stock_counts', 'stock_count_items']) t)) AS aktual,
    NOT EXISTS (SELECT 1 FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('stock_counts', 'stock_count_items')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE'))
    AND (SELECT bool_and(has_table_privilege('authenticated', 'public.' || t, 'SELECT'))
      FROM unnest(ARRAY['stock_counts', 'stock_count_items']) t) AS ok
) q;

-- Trigger penjaga terpasang.
SELECT pg_temp.catat(7, 'Trigger guard opname terpasang',
  '2 trigger ada', q.aktual, q.ok)
FROM (
  SELECT string_agg(tgname, ', ' ORDER BY tgname) AS aktual,
    count(*) = 2 AS ok
  FROM pg_trigger
  WHERE NOT tgisinternal
    AND tgname IN ('trg_stock_counts_guard', 'trg_stock_count_items_guard')
) q;

-- Signature dan ACL enam RPC publik serta fungsi penomoran internal.
SELECT pg_temp.catat(8, 'Signature/ACL enam RPC opname dan fungsi internal',
  '6 RPC authenticated; 1 internal tanpa authenticated', q.aktual, q.ok)
FROM (
  SELECT format('rpc=%s internal=%s',
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('stock_count_start', 'stock_count_save', 'stock_count_approve',
          'stock_count_cancel', 'stock_count_list', 'stock_count_get')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')),
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname = 'fn_stock_next_opn_number'
        AND p.prosecdef
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE'))
  ) AS aktual,
  to_regprocedure('public.stock_count_start(text,text,uuid)') IS NOT NULL
  AND to_regprocedure('public.stock_count_save(uuid,jsonb)') IS NOT NULL
  AND to_regprocedure('public.stock_count_approve(uuid,uuid)') IS NOT NULL
  AND to_regprocedure('public.stock_count_cancel(uuid,text)') IS NOT NULL
  AND to_regprocedure('public.stock_count_list(text,text,integer,integer)') IS NOT NULL
  AND to_regprocedure('public.stock_count_get(uuid)') IS NOT NULL
  AND to_regprocedure('public.fn_stock_next_opn_number()') IS NOT NULL
  AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN ('stock_count_start', 'stock_count_save', 'stock_count_approve',
        'stock_count_cancel', 'stock_count_list', 'stock_count_get')
      AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
      AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 6
  AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname = 'fn_stock_next_opn_number'
      AND p.prosecdef
      AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')) = 1 AS ok
) q;

-- Indeks pendukung ada.
SELECT pg_temp.catat(9, 'Indeks pendukung opname ada',
  '4 indeks ada', q.aktual, q.ok)
FROM (
  SELECT string_agg(nama, ', ' ORDER BY nama) AS aktual,
    count(*) = 4 AS ok
  FROM (VALUES
    ('idx_stock_counts_location_status'), ('idx_stock_counts_status_started'),
    ('idx_stock_count_items_count'), ('idx_stock_count_items_batch')
  ) v(nama)
  WHERE to_regclass('public.' || nama) IS NOT NULL
) q;

-- Fixture role.
DO $fixtures$
DECLARE
  v_role TEXT;
  v_uid UUID;
  v_role_id UUID;
BEGIN
  FOREACH v_role IN ARRAY ARRAY['OWNER', 'ADMIN', 'CASHIER'] LOOP
    SELECT user_id INTO v_uid FROM public.profiles
    WHERE role_code = v_role ORDER BY user_id LIMIT 1;
    IF v_uid IS NULL THEN
      v_uid := gen_random_uuid();
      INSERT INTO auth.users (id, email, created_at, updated_at)
      VALUES (v_uid, 'ocv-' || lower(v_role) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Tahap 5c ' || v_role, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _oc_fixture VALUES (v_role, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

INSERT INTO _oc_values (key, value) VALUES
  ('prefix', 'ocv-' || replace(gen_random_uuid()::TEXT, '-', '')),
  ('ks_wh', gen_random_uuid()::TEXT),
  ('ks_store', gen_random_uuid()::TEXT),
  ('k_approve', gen_random_uuid()::TEXT),
  ('k_approve2', gen_random_uuid()::TEXT),
  ('ks2_store', gen_random_uuid()::TEXT),
  ('period', to_char(clock_timestamp() AT TIME ZONE 'Asia/Jakarta', 'YYYYMM'));

SELECT pg_temp.catat(10, 'Tiga role fixture aktif',
  'OWNER, ADMIN, CASHIER aktif', q.aktual, q.ok)
FROM (
  SELECT string_agg(role_code, ', ' ORDER BY role_code) AS aktual,
    count(*) = 3 AND bool_and(is_active) AS ok
  FROM public.profiles
  WHERE user_id IN (SELECT user_id FROM _oc_fixture)
) q;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _oc_fixture WHERE role_code = 'ADMIN'))::TEXT, true);

-- Batalkan opname IN_PROGRESS lama lewat jalur resmi (di dalam transaksi uji;
-- di-ROLLBACK di akhir file sehingga tidak permanen).
DO $cleanup_old$
DECLARE
  v_id UUID;
BEGIN
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', (SELECT user_id FROM _oc_fixture WHERE role_code = 'ADMIN'))::TEXT, true);
  FOR v_id IN SELECT id FROM public.stock_counts WHERE status = 'IN_PROGRESS'
  LOOP
    PERFORM public.stock_count_cancel(v_id, 'dibatalkan uji verifier');
  END LOOP;
END;
$cleanup_old$;

-- Baseline counts SESUDAH pembersihan opname lama.
INSERT INTO _oc_values (key, value)
SELECT v.k, v.v
FROM (SELECT public.stock_count_list(NULL, 'ALL', 1, 0) AS r) x
CROSS JOIN LATERAL (VALUES
  ('base_all', x.r #>> '{data,counts,all}'),
  ('base_in_progress', x.r #>> '{data,counts,in_progress}'),
  ('base_approved', x.r #>> '{data,counts,approved}'),
  ('base_cancelled', x.r #>> '{data,counts,cancelled}'),
  ('base_total', x.r #>> '{data,total}')
) v(k, v);

SELECT pg_temp.catat(11, 'Tidak ada opname IN_PROGRESS setelah pembersihan fixture',
  'in_progress baseline = 0',
  (SELECT value FROM _oc_values WHERE key = 'base_in_progress'),
  (SELECT value FROM _oc_values WHERE key = 'base_in_progress') = '0');

INSERT INTO _oc_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _oc_values WHERE key = 'prefix') || '-kg', 'Kilogram 5c', true, true, NULL) AS j) q;
INSERT INTO _oc_values (key, value)
SELECT 'u_pcs', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _oc_values WHERE key = 'prefix') || '-pcs', 'Pcs 5c', false, true, NULL) AS j) q;
INSERT INTO _oc_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert((SELECT value FROM _oc_values WHERE key = 'prefix') || '-Cat', NULL, true, NULL) AS j) q;

INSERT INTO _oc_values (key, value)
SELECT 'p_beras', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _oc_values WHERE key = 'prefix') || ' Beras', (SELECT value::UUID FROM _oc_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _oc_values WHERE key = 'u_kg'), (SELECT value::UUID FROM _oc_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _oc_values WHERE key = 'u_kg'), 5, NULL) AS j) q;
INSERT INTO _oc_values (key, value)
SELECT 'p_kecap', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _oc_values WHERE key = 'prefix') || ' Kecap', (SELECT value::UUID FROM _oc_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _oc_values WHERE key = 'u_kg'), (SELECT value::UUID FROM _oc_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _oc_values WHERE key = 'u_kg'), 2, NULL) AS j) q;
INSERT INTO _oc_values (key, value)
SELECT 'p_telur', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _oc_values WHERE key = 'prefix') || ' Telur', (SELECT value::UUID FROM _oc_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _oc_values WHERE key = 'u_pcs'), (SELECT value::UUID FROM _oc_values WHERE key = 'u_pcs'),
  (SELECT value::UUID FROM _oc_values WHERE key = 'u_pcs'), 10, NULL) AS j) q;

SELECT pg_temp.catat(12, 'ADMIN membuat satuan, kategori, tiga produk fixture',
  'semua id terisi',
  format('kg=%s pcs=%s cat=%s beras=%s kecap=%s telur=%s',
    (SELECT value FROM _oc_values WHERE key = 'u_kg'),
    (SELECT value FROM _oc_values WHERE key = 'u_pcs'),
    (SELECT value FROM _oc_values WHERE key = 'cat'),
    (SELECT value FROM _oc_values WHERE key = 'p_beras'),
    (SELECT value FROM _oc_values WHERE key = 'p_kecap'),
    (SELECT value FROM _oc_values WHERE key = 'p_telur')),
  (SELECT count(*) FROM _oc_values WHERE key IN ('u_kg','u_pcs','cat','p_beras','p_kecap','p_telur') AND value IS NOT NULL) = 6);

-- Stok awal fixture lewat RPC 5a.
DO $opening$
DECLARE
  v_today DATE := (now() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_payload JSONB;
  v_res JSONB;
BEGIN
  v_payload := jsonb_build_array(
    pg_temp.oc_item((SELECT value::UUID FROM _oc_values WHERE key = 'p_beras'), 'WAREHOUSE', '10', '10000',
      (((v_today - 10) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today + 30)::TEXT, 'of1'),
    pg_temp.oc_item((SELECT value::UUID FROM _oc_values WHERE key = 'p_beras'), 'WAREHOUSE', '5', '11000',
      (((v_today - 8) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today + 5)::TEXT, 'of2'),
    pg_temp.oc_item((SELECT value::UUID FROM _oc_values WHERE key = 'p_beras'), 'WAREHOUSE', '3', '12000',
      (((v_today - 4) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today - 1)::TEXT, 'of4'),
    pg_temp.oc_item((SELECT value::UUID FROM _oc_values WHERE key = 'p_beras'), 'WAREHOUSE', '4', '13000',
      (((v_today - 3) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today + 40)::TEXT, 'of5'),
    pg_temp.oc_item((SELECT value::UUID FROM _oc_values WHERE key = 'p_telur'), 'WAREHOUSE', '3', '28500',
      (((v_today - 2) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, NULL, 'ot1'),
    pg_temp.oc_item((SELECT value::UUID FROM _oc_values WHERE key = 'p_kecap'), 'STORE', '1', '22000',
      (((v_today - 3) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today + 5)::TEXT, 'ok1'),
    pg_temp.oc_item((SELECT value::UUID FROM _oc_values WHERE key = 'p_beras'), 'STORE', '2', '10500',
      (((v_today - 6) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today + 20)::TEXT, 'os1')
  );
  INSERT INTO _oc_values (key, value) VALUES ('opening_result', '');
  v_res := public.stock_opening_record(v_payload, gen_random_uuid());
  UPDATE _oc_values SET value = v_res::TEXT WHERE key = 'opening_result';
END;
$opening$;

INSERT INTO _oc_values (key, value)
SELECT 'b_' || notes, id::TEXT
FROM public.inventory_batches
WHERE notes IN ('of1', 'of2', 'of4', 'of5', 'ot1', 'ok1', 'os1');

SELECT pg_temp.catat(13, 'Stok awal fixture tersimpan (tujuh batch)',
  'ok=true; batch=7',
  format('ok=%s batch=%s',
    (SELECT value::JSONB ->> 'ok' FROM _oc_values WHERE key = 'opening_result'),
    (SELECT count(*) FROM public.inventory_batches WHERE notes IN ('of1','of2','of4','of5','ot1','ok1','os1'))),
  (SELECT value::JSONB ->> 'ok' FROM _oc_values WHERE key = 'opening_result') = 'true'
  AND (SELECT count(*) FROM public.inventory_batches WHERE notes IN ('of1','of2','of4','of5','ot1','ok1','os1')) = 7);

SELECT public.stock_batch_set_status((SELECT value::UUID FROM _oc_values WHERE key = 'b_of5'), 'QUARANTINE', 'uji karantina') AS karantina_of5;

-- Nilai persediaan fixture sebelum opname.
INSERT INTO _oc_values (key, value)
SELECT 'value_before', COALESCE(SUM(bal.quantity * b.unit_cost), 0)::TEXT
FROM public.inventory_batch_balances bal
JOIN public.inventory_batches b ON b.id = bal.batch_id
WHERE b.product_id IN (
  (SELECT value::UUID FROM _oc_values WHERE key = 'p_beras'),
  (SELECT value::UUID FROM _oc_values WHERE key = 'p_kecap'),
  (SELECT value::UUID FROM _oc_values WHERE key = 'p_telur')
);

-- Mulai opname Gudang.
INSERT INTO _oc_values (key, value)
SELECT 'opn1_result', r::TEXT
FROM (SELECT public.stock_count_start('WAREHOUSE', 'opname gudang mingguan',
  (SELECT value::UUID FROM _oc_values WHERE key = 'ks_wh')) AS r) x;
INSERT INTO _oc_docs (label, count_id, doc_number)
SELECT 'opn1', (value::JSONB #>> '{data,count_id}')::UUID, value::JSONB #>> '{data,doc_number}'
FROM _oc_values WHERE key = 'opn1_result';

SELECT pg_temp.catat(14, 'Start opname Gudang membuat snapshot batch fixture',
  'ok=true; doc OPN-<period>-NNN; f1=10 f2=5 (kedaluwarsa f4=3 & karantina f5=4 ikut)',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s doc=%s f1=%s f2=%s f4=%s f5=%s t1=%s',
    (SELECT value::JSONB ->> 'ok' FROM _oc_values WHERE key = 'opn1_result'),
    (SELECT doc_number FROM _oc_docs WHERE label = 'opn1'),
    (SELECT i.system_qty FROM public.stock_count_items i
      WHERE i.count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
        AND i.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')),
    (SELECT i.system_qty FROM public.stock_count_items i
      WHERE i.count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
        AND i.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of2')),
    (SELECT i.system_qty FROM public.stock_count_items i
      WHERE i.count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
        AND i.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of4')),
    (SELECT i.system_qty FROM public.stock_count_items i
      WHERE i.count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
        AND i.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of5')),
    (SELECT i.system_qty FROM public.stock_count_items i
      WHERE i.count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
        AND i.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_ot1'))) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _oc_values WHERE key = 'opn1_result') = 'true'
    AND (SELECT doc_number FROM _oc_docs WHERE label = 'opn1')
        ~ ('^OPN-' || (SELECT value FROM _oc_values WHERE key = 'period') || '-[0-9]{3,}$')
    AND (SELECT i.system_qty FROM public.stock_count_items i
      WHERE i.count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
        AND i.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')) = 10
    AND (SELECT i.system_qty FROM public.stock_count_items i
      WHERE i.count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
        AND i.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of2')) = 5
    AND (SELECT i.system_qty FROM public.stock_count_items i
      WHERE i.count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
        AND i.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of4')) = 3
    AND (SELECT i.system_qty FROM public.stock_count_items i
      WHERE i.count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
        AND i.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of5')) = 4
    AND (SELECT i.system_qty FROM public.stock_count_items i
      WHERE i.count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
        AND i.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_ot1')) = 3 AS ok
) q;

SELECT pg_temp.catat_rpc(15, 'Opname kedua di lokasi sama ditolak MD02', '{ok:false, MD02}',
  public.stock_count_start('WAREHOUSE', NULL, gen_random_uuid()), 'MD02');

-- Mulai opname Toko: boleh bersamaan dengan Gudang; nomor berurutan.
INSERT INTO _oc_values (key, value)
SELECT 'opns_result', r::TEXT
FROM (SELECT public.stock_count_start('STORE', 'opname toko',
  (SELECT value::UUID FROM _oc_values WHERE key = 'ks_store')) AS r) x;
INSERT INTO _oc_docs (label, count_id, doc_number)
SELECT 'opnS', (value::JSONB #>> '{data,count_id}')::UUID, value::JSONB #>> '{data,doc_number}'
FROM _oc_values WHERE key = 'opns_result';

SELECT pg_temp.catat(16, 'Opname Toko boleh bersamaan; nomor berurutan',
  'ok=true; suffix(opnS)=suffix(opn1)+1',
  format('ok=%s opn1=%s opnS=%s',
    (SELECT value::JSONB ->> 'ok' FROM _oc_values WHERE key = 'opns_result'),
    (SELECT doc_number FROM _oc_docs WHERE label = 'opn1'),
    (SELECT doc_number FROM _oc_docs WHERE label = 'opnS')),
  (SELECT value::JSONB ->> 'ok' FROM _oc_values WHERE key = 'opns_result') = 'true'
  AND split_part((SELECT doc_number FROM _oc_docs WHERE label = 'opnS'), '-', 3)::INT
    = split_part((SELECT doc_number FROM _oc_docs WHERE label = 'opn1'), '-', 3)::INT + 1);

SELECT pg_temp.catat_rpc(17, 'Start lokasi tidak dikenal -> MD02', '{ok:false, MD02}',
  public.stock_count_start('SIDEWAYS', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(18, 'Start idempotency_key NULL -> MD02', '{ok:false, MD02}',
  public.stock_count_start('STORE', NULL, NULL), 'MD02');
SELECT pg_temp.catat_rpc(19, 'Start catatan 501 karakter -> MD02', '{ok:false, MD02}',
  public.stock_count_start('STORE', repeat('x', 501), gen_random_uuid()), 'MD02');

-- Replay start dengan key sama mengembalikan dokumen sama (bukan MD02 opname berjalan).
WITH r AS (
  SELECT public.stock_count_start('WAREHOUSE', 'opname gudang mingguan',
    (SELECT value::UUID FROM _oc_values WHERE key = 'ks_wh')) AS j
)
SELECT pg_temp.catat(20, 'Replay start mengembalikan opname yang sama',
  'doc_number sama dengan opn1',
  format('doc=%s same=%s',
    r.j #>> '{data,doc_number}',
    (r.j #>> '{data,doc_number}') = (SELECT doc_number FROM _oc_docs WHERE label = 'opn1')),
  (r.j #>> '{data,doc_number}') = (SELECT doc_number FROM _oc_docs WHERE label = 'opn1')
  AND (r.j #>> '{data,count_id}') = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1'))
FROM r;

-- Save sebagian: f1 kurang 2, f2 lebih 2.
INSERT INTO _oc_values (key, value)
SELECT 'save1_result', r::TEXT
FROM (SELECT public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opn1'),
  jsonb_build_array(
    jsonb_build_object('batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1'), 'physical_qty', 8, 'reason', 'kurang dua kemasan'),
    jsonb_build_object('batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_of2'), 'physical_qty', 7, 'reason', 'lebih dua kemasan')
  )) AS r) x;

SELECT pg_temp.catat(21, 'Save sebagian tersimpan dengan selisih benar',
  'ok=true; saved=2; f1 diff=-2; f2 diff=+2',
  format('ok=%s saved=%s f1diff=%s f2diff=%s',
    (SELECT value::JSONB ->> 'ok' FROM _oc_values WHERE key = 'save1_result'),
    (SELECT value::JSONB #>> '{data,saved_count}' FROM _oc_values WHERE key = 'save1_result'),
    (SELECT i.physical_qty - i.system_qty FROM public.stock_count_items i
      WHERE i.count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
        AND i.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')),
    (SELECT i.physical_qty - i.system_qty FROM public.stock_count_items i
      WHERE i.count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
        AND i.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of2'))),
  (SELECT value::JSONB ->> 'ok' FROM _oc_values WHERE key = 'save1_result') = 'true'
  AND (SELECT value::JSONB #>> '{data,saved_count}' FROM _oc_values WHERE key = 'save1_result') = '2'
  AND (SELECT i.physical_qty - i.system_qty FROM public.stock_count_items i
      WHERE i.count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
        AND i.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')) = -2
  AND (SELECT i.physical_qty - i.system_qty FROM public.stock_count_items i
      WHERE i.count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
        AND i.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of2')) = 2);

-- Approve sebelum lengkap -> MD02 dengan missing_count >= 3 (f4, f5, t1 fixture).
WITH r AS (
  SELECT public.stock_count_approve((SELECT count_id FROM _oc_docs WHERE label = 'opn1'), gen_random_uuid()) AS j
)
SELECT pg_temp.catat(22, 'Approve sebelum fisik lengkap -> MD02 memuat missing_count',
  'MD02; missing_count>=3',
  format('code=%s missing=%s',
    r.j #>> '{error,code}', r.j #>> '{error,missing_count}'),
  r.j #>> '{error,code}' = 'MD02'
  AND (r.j #>> '{error,missing_count}')::INT >= 3)
FROM r;

-- Validasi save.
SELECT pg_temp.catat_rpc(23, 'Save batch bukan milik opname -> MD02', '{ok:false, MD02}',
  public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opn1'),
    jsonb_build_array(jsonb_build_object(
      'batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_ok1'), 'physical_qty', 1))), 'MD02');
SELECT pg_temp.catat_rpc(24, 'Save kuantitas negatif -> MD02', '{ok:false, MD02}',
  public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opn1'),
    jsonb_build_array(jsonb_build_object(
      'batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1'), 'physical_qty', -1))), 'MD02');
SELECT pg_temp.catat_rpc(25, 'Save kuantitas 4 desimal -> MD02', '{ok:false, MD02}',
  public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opn1'),
    jsonb_build_array(jsonb_build_object(
      'batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1'), 'physical_qty', 1.2345))), 'MD02');
SELECT pg_temp.catat_rpc(26, 'Save pecahan pada satuan bulat -> MD02', '{ok:false, MD02}',
  public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opn1'),
    jsonb_build_array(jsonb_build_object(
      'batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_ot1'), 'physical_qty', 1.5))), 'MD02');
SELECT pg_temp.catat_rpc(27, 'Save batch dobel dalam payload -> MD02', '{ok:false, MD02}',
  public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opn1'),
    jsonb_build_array(
      jsonb_build_object('batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1'), 'physical_qty', 8),
      jsonb_build_object('batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1'), 'physical_qty', 8))), 'MD02');
SELECT pg_temp.catat_rpc(28, 'Save opname tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.stock_count_save(gen_random_uuid(),
    jsonb_build_array(jsonb_build_object(
      'batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1'), 'physical_qty', 8))), 'MD03');
SELECT pg_temp.catat_rpc(29, 'Save count_id NULL -> MD02', '{ok:false, MD02}',
  public.stock_count_save(NULL::UUID,
    jsonb_build_array(jsonb_build_object(
      'batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1'), 'physical_qty', 8))), 'MD02');

-- Lengkapi save: f4 selisih 0 dan t1 selisih 0 tanpa alasan; f5 kurang 2 tanpa alasan dulu.
SELECT public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opn1'),
  jsonb_build_array(
    jsonb_build_object('batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_of4'), 'physical_qty', 3),
    jsonb_build_object('batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_ot1'), 'physical_qty', 3),
    jsonb_build_object('batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_of5'), 'physical_qty', 2)
  )) AS save_lengkap_tanpa_alasan_f5;

-- Isi item lama yang belum terisi (hanya ada di database berisi) dengan
-- fisik = sistem agar approve berikutnya mencapai pemeriksaan alasan.
DO $fill_old_opn1$
DECLARE
  v_items JSONB;
BEGIN
  SELECT jsonb_agg(jsonb_build_object('batch_id', batch_id, 'physical_qty', system_qty))
  INTO v_items
  FROM public.stock_count_items
  WHERE count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
    AND physical_qty IS NULL;
  IF v_items IS NOT NULL THEN
    PERFORM public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opn1'), v_items);
  END IF;
END;
$fill_old_opn1$;

WITH r AS (
  SELECT public.stock_count_approve((SELECT count_id FROM _oc_docs WHERE label = 'opn1'), gen_random_uuid()) AS j
)
SELECT pg_temp.catat(30, 'Approve dengan selisih tanpa alasan -> MD02',
  'MD02; missing_reason_count>=1',
  format('code=%s missing_reason=%s',
    r.j #>> '{error,code}', r.j #>> '{error,missing_reason_count}'),
  r.j #>> '{error,code}' = 'MD02'
  AND (r.j #>> '{error,missing_reason_count}')::INT >= 1)
FROM r;

-- Pemindahan di tengah opname: Beras Gudang->Toko 3 (batch f1 tertua di Gudang).
SELECT public.stock_transfer_create('WAREHOUSE_TO_STORE',
  jsonb_build_array(jsonb_build_object(
    'product_id', (SELECT value::UUID FROM _oc_values WHERE key = 'p_beras'), 'quantity', 3)),
  'pindah saat opname', NULL, gen_random_uuid()) AS transfer_tengah;

SELECT pg_temp.catat(31, 'Transfer di tengah opname mengurangi saldo Gudang f1',
  'f1 WH=7 sesudah transfer 3',
  format('f1WH=%s',
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE'))),
  (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 7);

-- Beri alasan f5 lalu setujui.
SELECT public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opn1'),
  jsonb_build_array(jsonb_build_object(
    'batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_of5'),
    'physical_qty', 2, 'reason', 'rusak sebagian'))) AS save_f5_alasan;

-- Isi sisa item snapshot (batch lama di database berisi) dengan fisik = sistem
-- (selisih 0) lewat RPC save, agar approve tidak bergantung pada data lama.
DO $fill_opn1$
DECLARE
  v_items JSONB;
BEGIN
  SELECT jsonb_agg(jsonb_build_object('batch_id', batch_id, 'physical_qty', system_qty))
  INTO v_items
  FROM public.stock_count_items
  WHERE count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')
    AND physical_qty IS NULL;
  IF v_items IS NOT NULL THEN
    PERFORM public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opn1'), v_items);
  END IF;
END;
$fill_opn1$;

INSERT INTO _oc_values (key, value)
SELECT 'approve_result', r::TEXT
FROM (SELECT public.stock_count_approve((SELECT count_id FROM _oc_docs WHERE label = 'opn1'),
  (SELECT value::UUID FROM _oc_values WHERE key = 'k_approve')) AS r) x;

SELECT pg_temp.catat(32, 'Approve sukses: delta diterapkan ke saldo saat ini',
  'ok=true; APPROVED; f1 WH=5 (7-2); f2 WH=7 (5+2); f5 WH=2 (4-2); f4/t1 tetap',
  format('ok=%s status=%s f1=%s f2=%s f5=%s f4=%s t1=%s total=%s diffcount=%s',
    (SELECT value::JSONB ->> 'ok' FROM _oc_values WHERE key = 'approve_result'),
    (SELECT status FROM public.stock_counts WHERE id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1')),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of2')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of5')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of4')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_ot1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')),
    (SELECT value::JSONB #>> '{data,total_difference_value}' FROM _oc_values WHERE key = 'approve_result'),
    (SELECT value::JSONB #>> '{data,difference_count}' FROM _oc_values WHERE key = 'approve_result')),
  (SELECT value::JSONB ->> 'ok' FROM _oc_values WHERE key = 'approve_result') = 'true'
  AND (SELECT value::JSONB #>> '{data,total_difference_value}' FROM _oc_values WHERE key = 'approve_result') = '-24000'
  AND (SELECT value::JSONB #>> '{data,difference_count}' FROM _oc_values WHERE key = 'approve_result') = '3'
  AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 5
  AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of2')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 7
  AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of5')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 2
  AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of4')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 3
  AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_ot1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 3);

-- Movement penyesuaian: OUT f1 -2, IN f2 +2, OUT f5 (karantina) -2; nol tanpa movement.
SELECT pg_temp.catat(33, 'Movement ADJUSTMENT sesuai delta dengan reference STOCK_COUNT',
  '3 movement; f4/t1 nol tanpa movement; HPP batch tetap',
  q.aktual, q.ok)
FROM (
  SELECT format('n=%s f1=%s/%s f2=%s/%s f5=%s/%s f4=%s cost1=%s cost5=%s',
    count(*),
    (SELECT movement_type FROM public.stock_movements m
      WHERE m.reference_type = 'STOCK_COUNT' AND m.reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')
        AND m.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')),
    (SELECT quantity_delta FROM public.stock_movements m
      WHERE m.reference_type = 'STOCK_COUNT' AND m.reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')
        AND m.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')),
    (SELECT movement_type FROM public.stock_movements m
      WHERE m.reference_type = 'STOCK_COUNT' AND m.reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')
        AND m.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of2')),
    (SELECT quantity_delta FROM public.stock_movements m
      WHERE m.reference_type = 'STOCK_COUNT' AND m.reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')
        AND m.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of2')),
    (SELECT movement_type FROM public.stock_movements m
      WHERE m.reference_type = 'STOCK_COUNT' AND m.reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')
        AND m.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of5')),
    (SELECT quantity_delta FROM public.stock_movements m
      WHERE m.reference_type = 'STOCK_COUNT' AND m.reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')
        AND m.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of5')),
    (SELECT count(*) FROM public.stock_movements m
      WHERE m.reference_type = 'STOCK_COUNT' AND m.reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')
        AND m.batch_id IN ((SELECT value::UUID FROM _oc_values WHERE key = 'b_of4'),
                           (SELECT value::UUID FROM _oc_values WHERE key = 'b_ot1'))),
    (SELECT unit_cost FROM public.inventory_batches WHERE id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')),
    (SELECT unit_cost FROM public.inventory_batches WHERE id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of5'))) AS aktual,
    (SELECT count(*) FROM public.stock_movements m
      WHERE m.reference_type = 'STOCK_COUNT' AND m.reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')) = 3
    AND (SELECT movement_type FROM public.stock_movements m
      WHERE m.reference_type = 'STOCK_COUNT' AND m.reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')
        AND m.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')) = 'ADJUSTMENT_OUT'
    AND (SELECT quantity_delta FROM public.stock_movements m
      WHERE m.reference_type = 'STOCK_COUNT' AND m.reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')
        AND m.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')) = -2
    AND (SELECT movement_type FROM public.stock_movements m
      WHERE m.reference_type = 'STOCK_COUNT' AND m.reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')
        AND m.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of2')) = 'ADJUSTMENT_IN'
    AND (SELECT quantity_delta FROM public.stock_movements m
      WHERE m.reference_type = 'STOCK_COUNT' AND m.reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')
        AND m.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of2')) = 2
    AND (SELECT movement_type FROM public.stock_movements m
      WHERE m.reference_type = 'STOCK_COUNT' AND m.reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')
        AND m.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of5')) = 'ADJUSTMENT_OUT'
    AND (SELECT count(*) FROM public.stock_movements m
      WHERE m.reference_type = 'STOCK_COUNT' AND m.reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')
        AND m.batch_id IN ((SELECT value::UUID FROM _oc_values WHERE key = 'b_of4'),
                           (SELECT value::UUID FROM _oc_values WHERE key = 'b_ot1'))) = 0
    AND (SELECT unit_cost FROM public.inventory_batches WHERE id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')) = 10000
    AND (SELECT unit_cost FROM public.inventory_batches WHERE id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of5')) = 13000 AS ok
  FROM public.stock_movements m
  WHERE m.reference_type = 'STOCK_COUNT' AND m.reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')
) q;

-- Kartu stok memuat movement ADJUSTMENT dari opname ini.
SELECT pg_temp.catat(34, 'Kartu stok memuat ADJUSTMENT_OUT opname',
  'kartu f1 menemukan ADJUSTMENT_OUT reference STOCK_COUNT',
  format('found=%s',
    EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'movement_type' = 'ADJUSTMENT_OUT'
        AND i->>'reference_type' = 'STOCK_COUNT'
        AND i->>'reference_id' = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1'))),
  EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'movement_type' = 'ADJUSTMENT_OUT'
        AND i->>'reference_type' = 'STOCK_COUNT'
        AND i->>'reference_id' = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opn1')))
FROM (SELECT public.stock_card_list((SELECT value::UUID FROM _oc_values WHERE key = 'p_beras'),
  (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1'), 'ALL', 200, 0) AS r) x;

-- Replay approve dengan key sama; key baru -> MD02.
WITH r AS (
  SELECT public.stock_count_approve((SELECT count_id FROM _oc_docs WHERE label = 'opn1'),
    (SELECT value::UUID FROM _oc_values WHERE key = 'k_approve')) AS j
)
SELECT pg_temp.catat(35, 'Replay approve mengembalikan hasil lama',
  'total_difference_value sama -24000',
  format('total=%s same=%s',
    r.j #>> '{data,total_difference_value}',
    (r.j #>> '{data,total_difference_value}') = '-24000'),
  (r.j #>> '{data,total_difference_value}') = '-24000'
  AND r.j #>> '{data,status}' = 'APPROVED')
FROM r;

SELECT pg_temp.catat_rpc(36, 'Approve kedua dengan key baru -> MD02', '{ok:false, MD02}',
  public.stock_count_approve((SELECT count_id FROM _oc_docs WHERE label = 'opn1'),
    (SELECT value::UUID FROM _oc_values WHERE key = 'k_approve2')), 'MD02');
SELECT pg_temp.catat_rpc(37, 'Approve idempotency_key NULL -> MD02', '{ok:false, MD02}',
  public.stock_count_approve((SELECT count_id FROM _oc_docs WHERE label = 'opn1'), NULL), 'MD02');

-- Cancel opname Toko (opnS): save sebagian, alasan pendek, lalu batal yang sah.
SELECT public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opnS'),
  jsonb_build_array(jsonb_build_object(
    'batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_os1'),
    'physical_qty', 1, 'reason', 'kurang satu'))) AS save_opns;

SELECT pg_temp.catat_rpc(38, 'Cancel dengan alasan pendek -> MD02', '{ok:false, MD02}',
  public.stock_count_cancel((SELECT count_id FROM _oc_docs WHERE label = 'opnS'), 'ab'), 'MD02');

SELECT public.stock_count_cancel((SELECT count_id FROM _oc_docs WHERE label = 'opnS'),
  'salah hitung lokasi') AS cancel_opns;

SELECT pg_temp.catat(39, 'Cancel sukses menjadi CANCELLED tanpa mengubah stok',
  'status CANCELLED; cancel_reason tersimpan; saldo s1 STORE tetap 2',
  format('status=%s reason=%s s1ST=%s',
    (SELECT status FROM public.stock_counts WHERE id = (SELECT count_id FROM _oc_docs WHERE label = 'opnS')),
    (SELECT cancel_reason FROM public.stock_counts WHERE id = (SELECT count_id FROM _oc_docs WHERE label = 'opnS')),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_os1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE'))),
  (SELECT status FROM public.stock_counts WHERE id = (SELECT count_id FROM _oc_docs WHERE label = 'opnS')) = 'CANCELLED'
  AND (SELECT cancel_reason FROM public.stock_counts WHERE id = (SELECT count_id FROM _oc_docs WHERE label = 'opnS')) = 'salah hitung lokasi'
  AND (SELECT decided_by FROM public.stock_counts WHERE id = (SELECT count_id FROM _oc_docs WHERE label = 'opnS'))
      = (SELECT user_id FROM _oc_fixture WHERE role_code = 'ADMIN')
  AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_os1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE')) = 2);

SELECT pg_temp.catat_rpc(40, 'Save sesudah cancel -> MD02', '{ok:false, MD02}',
  public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opnS'),
    jsonb_build_array(jsonb_build_object(
      'batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_os1'), 'physical_qty', 2))), 'MD02');
SELECT pg_temp.catat_rpc(41, 'Approve sesudah cancel -> MD02', '{ok:false, MD02}',
  public.stock_count_approve((SELECT count_id FROM _oc_docs WHERE label = 'opnS'), gen_random_uuid()), 'MD02');

-- STK02: delta membuat saldo negatif -> seluruh approve batal.
INSERT INTO _oc_values (key, value)
SELECT 'opns2_result', r::TEXT
FROM (SELECT public.stock_count_start('STORE', 'opname toko kedua',
  (SELECT value::UUID FROM _oc_values WHERE key = 'ks2_store')) AS r) x;
INSERT INTO _oc_docs (label, count_id, doc_number)
SELECT 'opnS2', (value::JSONB #>> '{data,count_id}')::UUID, value::JSONB #>> '{data,doc_number}'
FROM _oc_values WHERE key = 'opns2_result';

-- Snapshot opnS2 memuat f1 di Toko sebesar 3 (hasil transfer tengah).
SELECT public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opnS2'),
  jsonb_build_array(
    jsonb_build_object('batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1'), 'physical_qty', 0, 'reason', 'habis semua'),
    jsonb_build_object('batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_os1'), 'physical_qty', 2),
    jsonb_build_object('batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_ok1'), 'physical_qty', 1)
  )) AS save_opns2;

-- Barang f1 di Toko dipindah ke Gudang sebelum approve.
SELECT public.stock_transfer_create('STORE_TO_WAREHOUSE',
  jsonb_build_array(jsonb_build_object(
    'product_id', (SELECT value::UUID FROM _oc_values WHERE key = 'p_beras'), 'quantity', 3)),
  'balik gudang', NULL, gen_random_uuid()) AS transfer_keluar_opns2;

-- Isi sisa item snapshot opnS2 (batch lama) dengan fisik = sistem (selisih 0).
DO $fill_opns2$
DECLARE
  v_items JSONB;
BEGIN
  SELECT jsonb_agg(jsonb_build_object('batch_id', batch_id, 'physical_qty', system_qty))
  INTO v_items
  FROM public.stock_count_items
  WHERE count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opnS2')
    AND physical_qty IS NULL;
  IF v_items IS NOT NULL THEN
    PERFORM public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opnS2'), v_items);
  END IF;
END;
$fill_opns2$;

WITH r AS (
  SELECT public.stock_count_approve((SELECT count_id FROM _oc_docs WHERE label = 'opnS2'), gen_random_uuid()) AS j
)
SELECT pg_temp.catat(42, 'Delta membuat saldo negatif -> STK02 dan atomik batal',
  'STK02; status tetap IN_PROGRESS; movement opnS2=0; saldo tidak berubah',
  format('code=%s avail=%s status=%s moves=%s f1ST=%s f1WH=%s',
    r.j #>> '{error,code}', r.j #>> '{error,available}',
    (SELECT status FROM public.stock_counts WHERE id = (SELECT count_id FROM _oc_docs WHERE label = 'opnS2')),
    (SELECT count(*) FROM public.stock_movements
      WHERE reference_type = 'STOCK_COUNT'
        AND reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opnS2')),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE')),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE'))),
  r.j #>> '{error,code}' = 'STK02'
  AND (r.j #>> '{error,available}')::NUMERIC = 0
  AND (SELECT status FROM public.stock_counts WHERE id = (SELECT count_id FROM _oc_docs WHERE label = 'opnS2')) = 'IN_PROGRESS'
  AND (SELECT count(*) FROM public.stock_movements
      WHERE reference_type = 'STOCK_COUNT'
        AND reference_id = (SELECT count_id::TEXT FROM _oc_docs WHERE label = 'opnS2')) = 0
  AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE')) = 0
  AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _oc_values WHERE key = 'b_of1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 8)
FROM r;

SELECT public.stock_count_cancel((SELECT count_id FROM _oc_docs WHERE label = 'opnS2'),
  'dibatalkan karena saldo berubah') AS cancel_opns2;

-- Nilai persediaan fixture tetap (opname hanya memindahkan nilai antar salutasi
-- yang sama; selisih opname mengubah kuantitas SEDANGKAN nilai total terhadap
-- HPP berubah mengikuti selisih — yang tetap adalah HPP per batch; nilai total
-- sebelum/sesudah approve berbeda sebesar total_difference_value).
SELECT pg_temp.catat(43, 'Total selisih nilai approve sama dengan hitungan baris',
  'total_difference_value = -24000',
  (SELECT value::JSONB #>> '{data,total_difference_value}' FROM _oc_values WHERE key = 'approve_result'),
  (SELECT value::JSONB #>> '{data,total_difference_value}' FROM _oc_values WHERE key = 'approve_result') = '-24000');

-- Daftar: total dan counts sebagai selisih baseline (3 dokumen fixture).
SELECT pg_temp.catat(44, 'Daftar total/counts sebagai selisih baseline',
  'all+3 approved+1 cancelled+2 in_progress+0',
  format('total_delta=%s all=%s/%s inprog=%s/%s appr=%s/%s canc=%s/%s',
    (r #>> '{data,total}')::INT - (SELECT value::INT FROM _oc_values WHERE key = 'base_total'),
    r #>> '{data,counts,all}', (SELECT value FROM _oc_values WHERE key = 'base_all'),
    r #>> '{data,counts,in_progress}', (SELECT value FROM _oc_values WHERE key = 'base_in_progress'),
    r #>> '{data,counts,approved}', (SELECT value FROM _oc_values WHERE key = 'base_approved'),
    r #>> '{data,counts,cancelled}', (SELECT value FROM _oc_values WHERE key = 'base_cancelled')),
  (r #>> '{data,total}')::INT - (SELECT value::INT FROM _oc_values WHERE key = 'base_total') = 3
  AND (r #>> '{data,counts,all}')::INT - (SELECT value::INT FROM _oc_values WHERE key = 'base_all') = 3
  AND (r #>> '{data,counts,in_progress}')::INT - (SELECT value::INT FROM _oc_values WHERE key = 'base_in_progress') = 0
  AND (r #>> '{data,counts,approved}')::INT - (SELECT value::INT FROM _oc_values WHERE key = 'base_approved') = 1
  AND (r #>> '{data,counts,cancelled}')::INT - (SELECT value::INT FROM _oc_values WHERE key = 'base_cancelled') = 2)
FROM (SELECT public.stock_count_list(NULL, 'ALL', 200, 0) AS r) x;

SELECT pg_temp.catat(45, 'Filter daftar per lokasi dan status',
  'WAREHOUSE memuat opn1; APPROVED memuat opn1 bukan opnS',
  format('wh=%s appr=%s',
    EXISTS (SELECT 1 FROM jsonb_array_elements(w #> '{data,items}') i
      WHERE i->>'doc_number' = (SELECT doc_number FROM _oc_docs WHERE label = 'opn1')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(a #> '{data,items}') i
      WHERE i->>'doc_number' = (SELECT doc_number FROM _oc_docs WHERE label = 'opn1'))
    AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(a #> '{data,items}') i
      WHERE i->>'doc_number' = (SELECT doc_number FROM _oc_docs WHERE label = 'opnS'))),
  EXISTS (SELECT 1 FROM jsonb_array_elements(w #> '{data,items}') i
      WHERE i->>'doc_number' = (SELECT doc_number FROM _oc_docs WHERE label = 'opn1'))
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(a #> '{data,items}') i
      WHERE i->>'doc_number' = (SELECT doc_number FROM _oc_docs WHERE label = 'opn1'))
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(a #> '{data,items}') i
      WHERE i->>'doc_number' = (SELECT doc_number FROM _oc_docs WHERE label = 'opnS')))
FROM (SELECT public.stock_count_list('WAREHOUSE', 'ALL', 200, 0) AS w,
  public.stock_count_list(NULL, 'APPROVED', 200, 0) AS a) x;

SELECT pg_temp.catat(46, 'Paginasi daftar konsisten',
  'limit1 items=1; total=baseline+3',
  format('items=%s total_delta=%s',
    jsonb_array_length(r #> '{data,items}'),
    (r #>> '{data,total}')::INT - (SELECT value::INT FROM _oc_values WHERE key = 'base_total')),
  jsonb_array_length(r #> '{data,items}') = 1
  AND (r #>> '{data,total}')::INT - (SELECT value::INT FROM _oc_values WHERE key = 'base_total') = 3)
FROM (SELECT public.stock_count_list(NULL, 'ALL', 1, 0) AS r) x;

SELECT pg_temp.catat_rpc(47, 'Daftar status tidak dikenal -> MD02', '{ok:false, MD02}',
  public.stock_count_list(NULL, 'BROKEN', 50, 0), 'MD02');
SELECT pg_temp.catat_rpc(48, 'Daftar lokasi tidak dikenal -> MD02', '{ok:false, MD02}',
  public.stock_count_list('SIDEWAYS', 'ALL', 50, 0), 'MD02');
SELECT pg_temp.catat_rpc(49, 'Daftar limit 0 -> MD02', '{ok:false, MD02}',
  public.stock_count_list(NULL, 'ALL', 0, 0), 'MD02');

-- Detail opname yang disetujui.
SELECT pg_temp.catat(50, 'Detail opn1 lengkap dengan ringkasan',
  'status APPROVED; f5 QUARANTINE; diffcount=3; total=-24000',
  q.aktual, q.ok)
FROM (
  SELECT format('status=%s loc=%s f5status=%s f1diff=%s diffcount=%s total=%s',
    r #>> '{data,status}', r #>> '{data,location_code}',
    (SELECT i #>> '{batch_status}' FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'batch_id' = (SELECT value FROM _oc_values WHERE key = 'b_of5')),
    (SELECT i #>> '{difference}' FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'batch_id' = (SELECT value FROM _oc_values WHERE key = 'b_of1')),
    r #>> '{data,summary,difference_count}', r #>> '{data,summary,total_difference_value}') AS aktual,
    r->>'ok' = 'true'
    AND r #>> '{data,status}' = 'APPROVED'
    AND r #>> '{data,location_code}' = 'WAREHOUSE'
    AND (SELECT i #>> '{batch_status}' FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'batch_id' = (SELECT value FROM _oc_values WHERE key = 'b_of5')) = 'QUARANTINE'
    AND (SELECT (i #>> '{difference}')::NUMERIC FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'batch_id' = (SELECT value FROM _oc_values WHERE key = 'b_of1')) = -2
    AND r #>> '{data,summary,difference_count}' = '3'
    AND r #>> '{data,summary,total_difference_value}' = '-24000' AS ok
  FROM (SELECT public.stock_count_get((SELECT count_id FROM _oc_docs WHERE label = 'opn1')) AS r) x
) q;

SELECT pg_temp.catat_rpc(51, 'Detail opname tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.stock_count_get(gen_random_uuid()), 'MD03');
SELECT pg_temp.catat_rpc(52, 'Detail count_id NULL -> MD02', '{ok:false, MD02}',
  public.stock_count_get(NULL::UUID), 'MD02');

-- Otorisasi CASHIER: semua RPC ditolak.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _oc_fixture WHERE role_code = 'CASHIER'))::TEXT, true);
SELECT pg_temp.catat_rpc(53, 'CASHIER start ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_count_start('STORE', NULL, gen_random_uuid()), 'AUTH2');
SELECT pg_temp.catat_rpc(54, 'CASHIER save ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opnS2'),
    jsonb_build_array(jsonb_build_object('batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_os1'), 'physical_qty', 2))), 'AUTH2');
SELECT pg_temp.catat_rpc(55, 'CASHIER approve ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_count_approve(gen_random_uuid(), gen_random_uuid()), 'AUTH2');
SELECT pg_temp.catat_rpc(56, 'CASHIER cancel ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_count_cancel(gen_random_uuid(), 'alasan kasir'), 'AUTH2');
SELECT pg_temp.catat_rpc(57, 'CASHIER list ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_count_list(NULL, 'ALL', 50, 0), 'AUTH2');
SELECT pg_temp.catat_rpc(58, 'CASHIER get ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_count_get((SELECT count_id FROM _oc_docs WHERE label = 'opn1')), 'AUTH2');

SELECT pg_temp.catat(59, 'CASHIER SELECT langsung tabel opname = 0 baris',
  'stock_counts/stock_count_items 0 baris untuk kasir',
  format('%s/%s',
    (SELECT count(*) FROM public.stock_counts),
    (SELECT count(*) FROM public.stock_count_items)),
  (SELECT count(*) FROM public.stock_counts) = 0
  AND (SELECT count(*) FROM public.stock_count_items) = 0);

-- Otorisasi OWNER: list/get boleh; start/save/approve/cancel ditolak.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _oc_fixture WHERE role_code = 'OWNER'))::TEXT, true);
SELECT pg_temp.catat_rpc(60, 'OWNER start ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_count_start('STORE', NULL, gen_random_uuid()), 'AUTH2');
SELECT pg_temp.catat_rpc(61, 'OWNER save ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_count_save((SELECT count_id FROM _oc_docs WHERE label = 'opnS2'),
    jsonb_build_array(jsonb_build_object('batch_id', (SELECT value::UUID FROM _oc_values WHERE key = 'b_os1'), 'physical_qty', 2))), 'AUTH2');
SELECT pg_temp.catat_rpc(62, 'OWNER approve ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_count_approve(gen_random_uuid(), gen_random_uuid()), 'AUTH2');
SELECT pg_temp.catat_rpc(63, 'OWNER cancel ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_count_cancel(gen_random_uuid(), 'alasan owner'), 'AUTH2');
SELECT pg_temp.catat(64, 'OWNER list dan get boleh',
  'ok=true keduanya',
  format('list=%s get=%s',
    (SELECT public.stock_count_list(NULL, 'ALL', 1, 0) ->> 'ok'),
    (SELECT public.stock_count_get((SELECT count_id FROM _oc_docs WHERE label = 'opn1')) ->> 'ok')),
  (SELECT public.stock_count_list(NULL, 'ALL', 1, 0) ->> 'ok') = 'true'
  AND (SELECT public.stock_count_get((SELECT count_id FROM _oc_docs WHERE label = 'opn1')) ->> 'ok') = 'true'
  AND (SELECT count(*) FROM public.stock_counts) >= 3);
SELECT pg_temp.catat(65, 'OWNER SELECT langsung melihat opname fixture',
  'stock_counts >= 3 baris terlihat owner',
  (SELECT count(*) FROM public.stock_counts)::TEXT,
  (SELECT count(*) FROM public.stock_counts) >= 3);

-- Tanpa login: keenam RPC AUTH1.
SELECT set_config('request.jwt.claims', '', true);
SELECT pg_temp.catat_rpc(66, 'Tanpa login start -> AUTH1', '{ok:false, AUTH1}',
  public.stock_count_start('STORE', NULL, gen_random_uuid()), 'AUTH1');
SELECT pg_temp.catat_rpc(67, 'Tanpa login save -> AUTH1', '{ok:false, AUTH1}',
  public.stock_count_save(gen_random_uuid(), '[]'::JSONB), 'AUTH1');
SELECT pg_temp.catat_rpc(68, 'Tanpa login approve -> AUTH1', '{ok:false, AUTH1}',
  public.stock_count_approve(gen_random_uuid(), gen_random_uuid()), 'AUTH1');
SELECT pg_temp.catat_rpc(69, 'Tanpa login cancel -> AUTH1', '{ok:false, AUTH1}',
  public.stock_count_cancel(gen_random_uuid(), 'alasan cukup'), 'AUTH1');
SELECT pg_temp.catat_rpc(70, 'Tanpa login list -> AUTH1', '{ok:false, AUTH1}',
  public.stock_count_list(NULL, 'ALL', 50, 0), 'AUTH1');
SELECT pg_temp.catat_rpc(71, 'Tanpa login get -> AUTH1', '{ok:false, AUTH1}',
  public.stock_count_get(gen_random_uuid()), 'AUTH1');

-- Semua tabel beku setelah final (sebagai postgres; trigger harus menolak).
RESET ROLE;
DO $frozen1$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.stock_counts SET note = 'x'
    WHERE id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(72, 'UPDATE stock_counts APPROVED ditolak', 'beku', v_blocked, v_blocked);
END;
$frozen1$;
DO $frozen2$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    DELETE FROM public.stock_count_items
    WHERE count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(73, 'DELETE stock_count_items ditolak', 'beku', v_blocked, v_blocked);
END;
$frozen2$;
DO $frozen3$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.stock_count_items SET physical_qty = 99
    WHERE count_id = (SELECT count_id FROM _oc_docs WHERE label = 'opn1');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(74, 'UPDATE stock_count_items APPROVED ditolak', 'beku', v_blocked, v_blocked);
END;
$frozen3$;
DO $frozen4$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    INSERT INTO public.stock_count_items (count_id, batch_id, product_id, system_qty)
    VALUES ((SELECT count_id FROM _oc_docs WHERE label = 'opn1'),
      (SELECT value::UUID FROM _oc_values WHERE key = 'b_ok1'),
      (SELECT value::UUID FROM _oc_values WHERE key = 'p_kecap'), 1);
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(75, 'INSERT item ke opname APPROVED ditolak', 'beku', v_blocked, v_blocked);
END;
$frozen4$;
DO $frozen5$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.stock_counts SET status = 'APPROVED', decided_by = (SELECT user_id FROM _oc_fixture WHERE role_code = 'ADMIN')
    WHERE id = (SELECT count_id FROM _oc_docs WHERE label = 'opnS');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(76, 'UPDATE stock_counts CANCELLED ditolak', 'beku', v_blocked, v_blocked);
END;
$frozen5$;

-- Lokasi tanpa stok: kosongkan saldo Toko di dalam transaksi uji ini saja
-- (transaksi di-ROLLBACK di akhir sehingga perubahan tidak permanen).
SELECT set_config('app.stock_apply', 'on', true);
UPDATE public.inventory_batch_balances
SET quantity = 0
WHERE location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE');
SELECT set_config('app.stock_apply', 'off', true);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _oc_fixture WHERE role_code = 'ADMIN'))::TEXT, true);
SELECT pg_temp.catat_rpc(77, 'Start di lokasi tanpa stok -> MD02', '{ok:false, MD02}',
  public.stock_count_start('STORE', 'kosong', gen_random_uuid()), 'MD02');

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
