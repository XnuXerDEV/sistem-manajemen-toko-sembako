-- ============================================================================
-- supabase/verify/stock_foundation_verify.sql
-- Tahap 5a: verifikasi fondasi persediaan (tabel, FIFO, RPC stok awal,
-- status batch, ringkasan, daftar batch, dan kartu stok).
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- Hasil akhir: satu tabel pemeriksaan | hasil_diharapkan | hasil_aktual | lulus.
-- Jumlah baris hasil: 101 pemeriksaan bernomor + 1 RINGKASAN = 102 baris.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut INTEGER PRIMARY KEY,
  pemeriksaan TEXT NOT NULL,
  hasil_diharapkan TEXT NOT NULL,
  hasil_aktual TEXT,
  lulus BOOLEAN
) ON COMMIT DROP;
CREATE TEMP TABLE _sf_fixture (
  role_code TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _sf_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _sf_fixture TO authenticated;
GRANT INSERT, SELECT ON _sf_values TO authenticated;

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
CREATE OR REPLACE FUNCTION pg_temp.sf_item(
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
GRANT EXECUTE ON FUNCTION pg_temp.sf_item(UUID, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT) TO authenticated;

-- Empat tabel stok ada dengan RLS ENABLE dan FORCE.
SELECT pg_temp.catat(1, 'Empat tabel stok ada dengan RLS ENABLE+FORCE',
  '4 tabel; rls=true; force=true', q.aktual, q.ok)
FROM (
  SELECT string_agg(c.relname || '=' || c.relrowsecurity || '/' || c.relforcerowsecurity, ', ' ORDER BY c.relname) AS aktual,
    count(*) = 4 AND bool_and(c.relrowsecurity AND c.relforcerowsecurity) AS ok
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relname IN ('stock_locations', 'inventory_batches',
      'inventory_batch_balances', 'stock_movements')
) q;

-- Kolom wajib tersedia.
SELECT pg_temp.catat(2, 'Kolom wajib tabel stok tersedia',
  'stock_locations 4; inventory_batches 11; balances 4; movements 12',
  q.aktual, q.ok)
FROM (
  SELECT format('locations=%s batches=%s balances=%s movements=%s',
    (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
      AND table_name='stock_locations' AND column_name IN ('id','code','name','is_active')),
    (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
      AND table_name='inventory_batches' AND column_name IN ('id','batch_code','product_id','source','unit_cost','quantity_received','received_at','expires_at','status','notes','created_by')),
    (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
      AND table_name='inventory_batch_balances' AND column_name IN ('batch_id','location_id','quantity','updated_at')),
    (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
      AND table_name='stock_movements' AND column_name IN ('id','movement_at','product_id','batch_id','location_id','movement_type','quantity_delta','balance_after','reference_type','reference_id','reason','actor_user_id'))
  ) AS aktual,
  (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
    AND table_name='stock_locations' AND column_name IN ('id','code','name','is_active')) = 4
  AND (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
    AND table_name='inventory_batches' AND column_name IN ('id','batch_code','product_id','source','unit_cost','quantity_received','received_at','expires_at','status','notes','created_by')) = 11
  AND (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
    AND table_name='inventory_batch_balances' AND column_name IN ('batch_id','location_id','quantity','updated_at')) = 4
  AND (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
    AND table_name='stock_movements' AND column_name IN ('id','movement_at','product_id','batch_id','location_id','movement_type','quantity_delta','balance_after','reference_type','reference_id','reason','actor_user_id')) = 12 AS ok
) q;

-- Seed lokasi Gudang dan Toko.
SELECT pg_temp.catat(3, 'Seed lokasi WAREHOUSE/Gudang dan STORE/Toko',
  'STORE=Toko dan WAREHOUSE=Gudang ada',
  q.aktual, q.ok)
FROM (
  SELECT COALESCE(string_agg(code || '=' || name, ', ' ORDER BY code), 'tidak ada') AS aktual,
    count(*) FILTER (WHERE code='WAREHOUSE' AND name='Gudang') = 1
    AND count(*) FILTER (WHERE code='STORE' AND name='Toko') = 1 AS ok
  FROM public.stock_locations
  WHERE code IN ('WAREHOUSE', 'STORE')
) q;

-- Sequence kode batch ada dan tidak dapat dipakai role klien.
SELECT pg_temp.catat(4, 'Sequence kode batch terkunci',
  'sequence ada; authenticated/anon tanpa USAGE',
  q.aktual, q.ok)
FROM (
  SELECT format('exists=%s auth=%s anon=%s', to_regclass('public.inventory_batch_code_seq') IS NOT NULL,
    has_sequence_privilege('authenticated', 'public.inventory_batch_code_seq', 'USAGE'),
    has_sequence_privilege('anon', 'public.inventory_batch_code_seq', 'USAGE')) AS aktual,
    to_regclass('public.inventory_batch_code_seq') IS NOT NULL
    AND NOT has_sequence_privilege('authenticated', 'public.inventory_batch_code_seq', 'USAGE')
    AND NOT has_sequence_privilege('anon', 'public.inventory_batch_code_seq', 'USAGE') AS ok
) q;

-- CHECK kunci: saldo nonnegatif, delta tidak nol, balance_after nonnegatif.
SELECT pg_temp.catat(5, 'CHECK saldo, delta, dan balance_after',
  'balances quantity>=0; delta<>0; balance_after>=0',
  q.aktual, q.ok)
FROM (
  SELECT format('saldo=%s delta=%s sesudah=%s',
    EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'inventory_batch_balances_quantity_check'),
    EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'stock_movements_quantity_delta_check'),
    EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'stock_movements_balance_after_check')) AS aktual,
    EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'inventory_batch_balances_quantity_check'
      AND pg_get_constraintdef(oid) ~ 'quantity >= \(?0')
    AND EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'stock_movements_quantity_delta_check'
      AND pg_get_constraintdef(oid) ~ 'quantity_delta <> \(?0')
    AND EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'stock_movements_balance_after_check'
      AND pg_get_constraintdef(oid) ~ 'balance_after >= \(?0') AS ok
) q;

-- Primary key saldo per batch per lokasi.
SELECT pg_temp.catat(6, 'Primary key saldo batch+lokasi',
  '(batch_id, location_id)',
  q.aktual, q.ok)
FROM (
  SELECT pg_get_constraintdef(oid) AS aktual,
    pg_get_constraintdef(oid) ILIKE '%(batch_id, location_id)%' AS ok
  FROM pg_constraint
  WHERE conrelid = 'public.inventory_batch_balances'::regclass AND contype = 'p'
) q;

-- Trigger penjaga terpasang.
SELECT pg_temp.catat(7, 'Trigger batch, saldo, dan append-only terpasang',
  '4 trigger utama ada', q.aktual, q.ok)
FROM (
  SELECT string_agg(tgname, ', ' ORDER BY tgname) AS aktual,
    count(*) = 4 AS ok
  FROM pg_trigger
  WHERE NOT tgisinternal
    AND tgname IN ('trg_inventory_batches_guard', 'trg_inventory_batch_balances_guard',
      'trg_stock_movements_append_only', 'trg_stock_movements_no_truncate')
) q;

-- Indeks sesuai kebutuhan FIFO, kartu stok, dan referensi.
SELECT pg_temp.catat(8, 'Indeks FIFO, kartu stok, dan referensi ada',
  '7 indeks ada', q.aktual, q.ok)
FROM (
  SELECT string_agg(nama, ', ' ORDER BY nama) AS aktual,
    count(*) = 7 AS ok
  FROM (VALUES
    ('idx_inventory_batches_product_fifo'), ('idx_inventory_batches_status_expiry'),
    ('idx_inventory_batch_balances_location'), ('idx_stock_movements_product_time'),
    ('idx_stock_movements_batch_time'), ('idx_stock_movements_location_time'),
    ('idx_stock_movements_reference')
  ) v(nama)
  WHERE to_regclass('public.' || nama) IS NOT NULL
) q;

-- Signature RPC dan ACL fungsi internal.
SELECT pg_temp.catat(9, 'Signature RPC dan ACL fungsi internal',
  '5 RPC authenticated; 2 internal tanpa authenticated',
  q.aktual, q.ok)
FROM (
  SELECT format('rpc=%s internal=%s',
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public'
        AND p.proname IN ('stock_opening_record','stock_batch_set_status','stock_summary_list','stock_batch_list','stock_card_list')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')),
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public'
        AND p.proname IN ('fn_stock_fifo_plan','fn_stock_apply_movement')
        AND p.prosecdef
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE'))
  ) AS aktual,
  to_regprocedure('public.stock_opening_record(jsonb,uuid)') IS NOT NULL
  AND to_regprocedure('public.stock_batch_set_status(uuid,text,text)') IS NOT NULL
  AND to_regprocedure('public.stock_summary_list(text,text,integer,integer)') IS NOT NULL
  AND to_regprocedure('public.stock_batch_list(uuid,text,text,integer,integer)') IS NOT NULL
  AND to_regprocedure('public.stock_card_list(uuid,uuid,text,integer,integer)') IS NOT NULL
  AND to_regprocedure('public.fn_stock_fifo_plan(uuid,uuid,numeric)') IS NOT NULL
  AND to_regprocedure('public.fn_stock_apply_movement(uuid,uuid,text,numeric,text,text,text)') IS NOT NULL
  AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='public'
      AND p.proname IN ('stock_opening_record','stock_batch_set_status','stock_summary_list','stock_batch_list','stock_card_list')
      AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
      AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 5
  AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='public'
      AND p.proname IN ('fn_stock_fifo_plan','fn_stock_apply_movement')
      AND p.prosecdef
      AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')) = 2 AS ok
) q;

-- Policy SELECT hanya OWNER/ADMIN.
SELECT pg_temp.catat(10, 'Policy SELECT hanya OWNER/ADMIN',
  '4 policy SELECT dengan OWNER+ADMIN', q.aktual, q.ok)
FROM (
  SELECT string_agg(p.polname, ', ' ORDER BY p.polname) AS aktual,
    count(*) = 4 AND bool_and(p.polcmd = 'r'
      AND pg_get_expr(p.polqual, p.polrelid) ILIKE '%OWNER%'
      AND pg_get_expr(p.polqual, p.polrelid) ILIKE '%ADMIN%') AS ok
  FROM pg_policy p
  JOIN pg_class c ON c.oid = p.polrelid
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname='public'
    AND c.relname IN ('stock_locations','inventory_batches','inventory_batch_balances','stock_movements')
) q;

-- Tidak ada hak tulis langsung; SELECT authenticated ada.
SELECT pg_temp.catat(11, 'Tanpa hak tulis langsung ke tabel stok',
  'tidak ada INSERT/UPDATE/DELETE; SELECT authenticated ada',
  q.aktual, q.ok)
FROM (
  SELECT format('write=%s select=%s',
    (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema='public'
        AND g.table_name IN ('stock_locations','inventory_batches','inventory_batch_balances','stock_movements')
        AND g.grantee IN ('authenticated','anon','service_role')
        AND g.privilege_type IN ('INSERT','UPDATE','DELETE')),
    (SELECT bool_and(has_table_privilege('authenticated', 'public.' || t, 'SELECT'))
      FROM unnest(ARRAY['stock_locations','inventory_batches','inventory_batch_balances','stock_movements']) t)
  ) AS aktual,
  NOT EXISTS (SELECT 1 FROM information_schema.role_table_grants g
    WHERE g.table_schema='public'
      AND g.table_name IN ('stock_locations','inventory_batches','inventory_batch_balances','stock_movements')
      AND g.grantee IN ('authenticated','anon','service_role')
      AND g.privilege_type IN ('INSERT','UPDATE','DELETE'))
  AND (SELECT bool_and(has_table_privilege('authenticated', 'public.' || t, 'SELECT'))
    FROM unnest(ARRAY['stock_locations','inventory_batches','inventory_batch_balances','stock_movements']) t) AS ok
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
      VALUES (v_uid, 'sfv-' || lower(v_role) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Tahap 5a ' || v_role, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _sf_fixture VALUES (v_role, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

INSERT INTO _sf_values (key, value) VALUES
  ('prefix', 'sfv-' || replace(gen_random_uuid()::TEXT, '-', '')),
  ('key_main', gen_random_uuid()::TEXT),
  ('key_bad', gen_random_uuid()::TEXT);

-- Tiga role fixture aktif.
SELECT pg_temp.catat(12, 'Tiga role fixture aktif',
  'OWNER, ADMIN, CASHIER aktif', q.aktual, q.ok)
FROM (
  SELECT string_agg(role_code, ', ' ORDER BY role_code) AS aktual,
    count(*) = 3 AND bool_and(is_active) AS ok
  FROM public.profiles
  WHERE user_id IN (SELECT user_id FROM _sf_fixture)
) q;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _sf_fixture WHERE role_code='ADMIN'))::TEXT, true);

-- Baseline hitungan global SEBELUM produk fixture dibuat. Database pemilik sudah
-- berisi produk lain, sehingga counts harus dibandingkan sebagai selisih.
INSERT INTO _sf_values (key, value)
SELECT v.k, v.v
FROM (SELECT public.stock_summary_list(NULL, 'ALL', 1, 0) AS r) x
CROSS JOIN LATERAL (VALUES
  ('base_all', x.r #>> '{data,counts,all}'),
  ('base_low', x.r #>> '{data,counts,low}'),
  ('base_expiring', x.r #>> '{data,counts,expiring}'),
  ('base_out', x.r #>> '{data,counts,out}')
) v(k, v);

-- ADMIN membuat satuan kg (pecahan) dan pcs (bulat).
INSERT INTO _sf_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sf_values WHERE key='prefix') || '-kg', 'Kilogram V5', true, true, NULL) AS j) q;
INSERT INTO _sf_values (key, value)
SELECT 'u_pcs', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sf_values WHERE key='prefix') || '-pcs', 'Pcs V5', false, true, NULL) AS j) q;
SELECT pg_temp.catat(13, 'ADMIN membuat satuan kg dan pcs',
  'u_kg pecahan; u_pcs bulat',
  q.aktual, q.ok)
FROM (
  SELECT format('kg=%s pcs=%s', (SELECT value FROM _sf_values WHERE key='u_kg'), (SELECT value FROM _sf_values WHERE key='u_pcs')) AS aktual,
    (SELECT value FROM _sf_values WHERE key='u_kg') IS NOT NULL
    AND (SELECT value FROM _sf_values WHERE key='u_pcs') IS NOT NULL AS ok
) q;

-- ADMIN membuat kategori.
INSERT INTO _sf_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert((SELECT value FROM _sf_values WHERE key='prefix') || '-Cat', NULL, true, NULL) AS j) q;
SELECT pg_temp.catat(14, 'ADMIN membuat kategori fixture',
  'id kategori terisi', (SELECT value FROM _sf_values WHERE key='cat'),
  (SELECT value FROM _sf_values WHERE key='cat') IS NOT NULL);

-- Empat produk aktif dengan awalan unik per jalankan.
INSERT INTO _sf_values (key, value)
SELECT 'p_beras', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sf_values WHERE key='prefix') || ' Beras', (SELECT value::UUID FROM _sf_values WHERE key='cat'),
  (SELECT value::UUID FROM _sf_values WHERE key='u_kg'), (SELECT value::UUID FROM _sf_values WHERE key='u_kg'),
  (SELECT value::UUID FROM _sf_values WHERE key='u_kg'), 5, NULL) AS j) q;
INSERT INTO _sf_values (key, value)
SELECT 'p_kecap', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sf_values WHERE key='prefix') || ' Kecap', (SELECT value::UUID FROM _sf_values WHERE key='cat'),
  (SELECT value::UUID FROM _sf_values WHERE key='u_kg'), (SELECT value::UUID FROM _sf_values WHERE key='u_kg'),
  (SELECT value::UUID FROM _sf_values WHERE key='u_kg'), 2, NULL) AS j) q;
INSERT INTO _sf_values (key, value)
SELECT 'p_telur', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sf_values WHERE key='prefix') || ' Telur', (SELECT value::UUID FROM _sf_values WHERE key='cat'),
  (SELECT value::UUID FROM _sf_values WHERE key='u_pcs'), (SELECT value::UUID FROM _sf_values WHERE key='u_pcs'),
  (SELECT value::UUID FROM _sf_values WHERE key='u_pcs'), 10, NULL) AS j) q;
INSERT INTO _sf_values (key, value)
SELECT 'p_gula', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sf_values WHERE key='prefix') || ' Gula', (SELECT value::UUID FROM _sf_values WHERE key='cat'),
  (SELECT value::UUID FROM _sf_values WHERE key='u_kg'), (SELECT value::UUID FROM _sf_values WHERE key='u_kg'),
  (SELECT value::UUID FROM _sf_values WHERE key='u_kg'), 3, NULL) AS j) q;
SELECT pg_temp.catat(15, 'ADMIN membuat empat produk aktif', '4 id produk',
  q.aktual, q.ok)
FROM (
  SELECT format('beras=%s kecap=%s telur=%s gula=%s',
    (SELECT value FROM _sf_values WHERE key='p_beras'), (SELECT value FROM _sf_values WHERE key='p_kecap'),
    (SELECT value FROM _sf_values WHERE key='p_telur'), (SELECT value FROM _sf_values WHERE key='p_gula')) AS aktual,
    (SELECT count(*) FROM _sf_values WHERE key IN ('p_beras','p_kecap','p_telur','p_gula') AND value IS NOT NULL) = 4 AS ok
) q;

-- Produk nonaktif untuk uji validasi.
INSERT INTO _sf_values (key, value)
SELECT 'p_inactive', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sf_values WHERE key='prefix') || ' Nonaktif', (SELECT value::UUID FROM _sf_values WHERE key='cat'),
  (SELECT value::UUID FROM _sf_values WHERE key='u_kg'), (SELECT value::UUID FROM _sf_values WHERE key='u_kg'),
  (SELECT value::UUID FROM _sf_values WHERE key='u_kg'), 1, NULL) AS j) q;
SELECT public.master_product_set_active((SELECT value::UUID FROM _sf_values WHERE key='p_inactive'), false);
SELECT pg_temp.catat(16, 'Produk nonaktif fixture siap',
  'p_inactive aktif=false',
  (SELECT is_active FROM public.products WHERE id=(SELECT value::UUID FROM _sf_values WHERE key='p_inactive')) = false,
  (SELECT is_active FROM public.products WHERE id=(SELECT value::UUID FROM _sf_values WHERE key='p_inactive')) = false);

-- Alias unik per jalankan untuk uji pencarian.
SELECT pg_temp.catat_rpc(17, 'ADMIN menambah alias unik produk Beras', 'ok=true',
  public.master_alias_add((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
    (SELECT value FROM _sf_values WHERE key='prefix') || ' beras pulen'));

-- Lokasi nonaktif untuk uji validasi (dibuat setelah pemeriksaan seed).
RESET ROLE;
INSERT INTO public.stock_locations (code, name, is_active)
VALUES ('INACTIVEV5', 'Lokasi Nonaktif V5', false)
ON CONFLICT (code) DO UPDATE SET is_active = false;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _sf_fixture WHERE role_code='ADMIN'))::TEXT, true);

-- Payload stok awal dan eksekusi sukses.
DO $opening$
DECLARE
  v_today DATE := (now() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_payload JSONB;
  v_res JSONB;
BEGIN
  v_payload := jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '10', '10000',
      (((v_today - 10) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today + 30)::TEXT, 'f1'),
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '5', '11000',
      (((v_today - 8) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today + 5)::TEXT, 'f2'),
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'STORE', '4', '10500',
      (((v_today - 7) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today + 20)::TEXT, 'f3'),
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '3', '12000',
      (((v_today - 4) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today - 1)::TEXT, 'f4'),
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_kecap'), 'STORE', '3', '22000',
      (((v_today - 3) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today + 5)::TEXT, 'k1'),
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_telur'), 'WAREHOUSE', '3', '28500',
      (((v_today - 2) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, NULL, 't1')
  );
  INSERT INTO _sf_values (key, value) VALUES ('today', v_today::TEXT), ('payload_main', v_payload::TEXT);
  v_res := public.stock_opening_record(v_payload, (SELECT value::UUID FROM _sf_values WHERE key='key_main'));
  INSERT INTO _sf_values (key, value) VALUES ('opening_result', v_res::TEXT);
END;
$opening$;

INSERT INTO _sf_values (key, value)
SELECT 'b_' || notes, id::TEXT
FROM public.inventory_batches
WHERE notes IN ('f1', 'f2', 'f3', 'f4', 'k1', 't1');

-- Stok awal enam baris tersimpan dan hasilnya benar.
SELECT pg_temp.catat(18, 'Stok awal enam baris tersimpan',
  'batch=6; movement=6; nilai=384500; batch_count=6',
  q.aktual, q.ok)
FROM (
  SELECT format('batch=%s movement=%s nilai=%s count=%s',
    (SELECT count(*) FROM public.inventory_batches WHERE notes IN ('f1','f2','f3','f4','k1','t1')),
    (SELECT count(*) FROM public.stock_movements WHERE reference_id = (SELECT value FROM _sf_values WHERE key='key_main')),
    (SELECT COALESCE(SUM(round(quantity_received * unit_cost)), 0) FROM public.inventory_batches WHERE notes IN ('f1','f2','f3','f4','k1','t1')),
    (SELECT value::JSONB #>> '{data,batch_count}' FROM _sf_values WHERE key='opening_result')
  ) AS aktual,
  (SELECT count(*) FROM public.inventory_batches WHERE notes IN ('f1','f2','f3','f4','k1','t1')) = 6
  AND (SELECT count(*) FROM public.stock_movements WHERE reference_id = (SELECT value FROM _sf_values WHERE key='key_main')) = 6
  AND (SELECT COALESCE(SUM(round(quantity_received * unit_cost)), 0) FROM public.inventory_batches WHERE notes IN ('f1','f2','f3','f4','k1','t1')) = 384500
  AND (SELECT value::JSONB #>> '{data,batch_count}' FROM _sf_values WHERE key='opening_result') = '6' AS ok
) q;

-- Kode batch B- minimal empat digit dan unik.
SELECT pg_temp.catat(19, 'Kode batch B- minimal empat digit dan unik',
  '6 kode unik cocok ^B-[0-9]{4,}$',
  q.aktual, q.ok)
FROM (
  SELECT string_agg(batch_code, ', ' ORDER BY batch_code) AS aktual,
    count(*) = 6 AND count(DISTINCT batch_code) = 6
    AND bool_and(batch_code ~ '^B-[0-9]{4,}$') AS ok
  FROM public.inventory_batches
  WHERE notes IN ('f1','f2','f3','f4','k1','t1')
) q;

-- Saldo awal per lokasi.
SELECT pg_temp.catat(20, 'Saldo awal per batch dan lokasi',
  'f1=10 WH; f2=5 WH; f3=4 STORE; f4=3 WH; k1=3 STORE; t1=3 WH',
  q.aktual, q.ok)
FROM (
  SELECT string_agg(b.notes || '=' || bal.quantity || ' ' || l.code, ', ' ORDER BY b.notes) AS aktual,
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _sf_values WHERE key='b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code='WAREHOUSE')) = 10
    AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _sf_values WHERE key='b_f4')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code='WAREHOUSE')) = 3
    AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _sf_values WHERE key='b_f3')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code='STORE')) = 4
    AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _sf_values WHERE key='b_k1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code='STORE')) = 3 AS ok
  FROM public.inventory_batches b
  JOIN public.inventory_batch_balances bal ON bal.batch_id = b.id
  JOIN public.stock_locations l ON l.id = bal.location_id
  WHERE b.notes IN ('f1','f2','f3','f4','k1','t1')
) q;

-- Pergerakan OPENING mencatat delta dan balance_after.
SELECT pg_temp.catat(21, 'Pergerakan OPENING mencatat delta dan saldo',
  '6 OPENING; delta=saldo; balance_after=saldo',
  q.aktual, q.ok)
FROM (
  SELECT format('rows=%s cocok=%s',
    count(*),
    count(*) FILTER (WHERE quantity_delta = balance_after AND quantity_delta > 0)) AS aktual,
    count(*) = 6
    AND count(*) FILTER (WHERE quantity_delta = balance_after AND quantity_delta > 0) = 6
    AND bool_and(movement_type = 'OPENING') AS ok
  FROM public.stock_movements
  WHERE reference_type = 'stock_opening_record'
    AND reference_id = (SELECT value FROM _sf_values WHERE key='key_main')
) q;

-- Replay idempotensi tidak menggandakan batch/movement.
WITH r AS (
  SELECT public.stock_opening_record(
    (SELECT value::JSONB FROM _sf_values WHERE key='payload_main'),
    (SELECT value::UUID FROM _sf_values WHERE key='key_main')
  ) AS j
)
SELECT pg_temp.catat(22, 'Replay idempotensi tidak menggandakan data',
  'batch=6; movement=6; batch_id pertama sama',
  format('batch=%s movement=%s first_sama=%s',
    (SELECT count(*) FROM public.inventory_batches WHERE notes IN ('f1','f2','f3','f4','k1','t1')),
    (SELECT count(*) FROM public.stock_movements WHERE reference_id = (SELECT value FROM _sf_values WHERE key='key_main')),
    (r.j #>> '{data,items,0,batch_id}') = (SELECT value FROM _sf_values WHERE key='b_f1')),
  (SELECT count(*) FROM public.inventory_batches WHERE notes IN ('f1','f2','f3','f4','k1','t1')) = 6
  AND (SELECT count(*) FROM public.stock_movements WHERE reference_id = (SELECT value FROM _sf_values WHERE key='key_main')) = 6
  AND (r.j #>> '{data,items,0,batch_id}') = (SELECT value FROM _sf_values WHERE key='b_f1'))
FROM r;

-- Key sama dengan payload berbeda -> IDE01.
SELECT pg_temp.catat_rpc(23, 'Key sama payload beda -> IDE01', '{ok:false, IDE01}',
  public.stock_opening_record(
    jsonb_build_array(pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_gula'), 'WAREHOUSE', '1', '1000')),
    (SELECT value::UUID FROM _sf_values WHERE key='key_main')
  ), 'IDE01');
SELECT pg_temp.catat(24, 'Anomali idempotensi tidak menulis batch',
  'batch Gula=0',
  (SELECT count(*) FROM public.inventory_batches WHERE product_id = (SELECT value::UUID FROM _sf_values WHERE key='p_gula')) = 0,
  (SELECT count(*) FROM public.inventory_batches WHERE product_id = (SELECT value::UUID FROM _sf_values WHERE key='p_gula')) = 0);

-- Validasi ketat RPC stok awal.
SELECT pg_temp.catat_rpc(25, 'p_items NULL -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(NULL::JSONB, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(26, 'p_items bukan array -> MD02', '{ok:false, MD02}',
  public.stock_opening_record('{"x":1}'::JSONB, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(27, 'p_items kosong -> MD02', '{ok:false, MD02}',
  public.stock_opening_record('[]'::JSONB, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(28, 'p_items 101 baris -> MD02', '{ok:false, MD02}',
  public.stock_opening_record((
    SELECT jsonb_agg(pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '1', '1000', NULL, NULL, 'bulk'))
    FROM generate_series(1, 101)
  ), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(29, 'Elemen bukan objek -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(1), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(30, 'product_id bukan UUID -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(jsonb_build_object(
    'product_id', 'bukan-uuid', 'location_code', 'WAREHOUSE', 'quantity', '1', 'unit_cost', '1000'
  )), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(31, 'Produk tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item(gen_random_uuid(), 'WAREHOUSE', '1', '1000')
  ), gen_random_uuid()), 'MD03');
SELECT pg_temp.catat_rpc(32, 'Produk nonaktif -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_inactive'), 'WAREHOUSE', '1', '1000')
  ), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(33, 'Lokasi tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'NOWHERE', '1', '1000')
  ), gen_random_uuid()), 'MD03');
SELECT pg_temp.catat_rpc(34, 'Lokasi nonaktif -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'INACTIVEV5', '1', '1000')
  ), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(35, 'Kuantitas 0 -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '0', '1000')
  ), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(36, 'Kuantitas negatif -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '-1', '1000')
  ), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(37, 'Kuantitas 4 desimal -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '1.2345', '1000')
  ), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(38, 'Pecahan pada satuan bulat -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_telur'), 'WAREHOUSE', '1.5', '1000')
  ), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(39, 'unit_cost kosong -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '1', NULL)
  ), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(40, 'unit_cost negatif -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '1', '-5')
  ), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(41, 'unit_cost desimal -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '1', '1.5')
  ), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(42, 'received_at tidak valid -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '1', '1000', 'bukan-tanggal')
  ), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(43, 'expires_at tidak valid -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '1', '1000', NULL, '2026-13-40')
  ), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(44, 'Kedaluwarsa sebelum diterima -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '1', '1000',
      now()::TEXT, ((now() AT TIME ZONE 'Asia/Jakarta')::DATE - 1)::TEXT)
  ), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(45, 'Catatan 501 karakter -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '1', '1000', NULL, NULL, repeat('x', 501))
  ), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(46, 'Baris duplikat -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '7', '1000', NULL, NULL, 'dup'),
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '7', '1000', NULL, NULL, 'dup')
  ), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(47, 'idempotency_key NULL -> MD02', '{ok:false, MD02}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '1', '1000')
  ), NULL), 'MD02');

WITH r AS (
  SELECT public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_gula'), 'WAREHOUSE', '2', '1000'),
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_gula'), 'WAREHOUSE', '0', '1000')
  ), (SELECT value::UUID FROM _sf_values WHERE key='key_bad')) AS j
)
SELECT pg_temp.catat(48, 'Campuran valid+invalid bersifat atomik',
  'MD02; batch Gula=0; movement Gula=0',
  format('code=%s batch=%s movement=%s', r.j #>> '{error,code}',
    (SELECT count(*) FROM public.inventory_batches WHERE product_id=(SELECT value::UUID FROM _sf_values WHERE key='p_gula')),
    (SELECT count(*) FROM public.stock_movements WHERE product_id=(SELECT value::UUID FROM _sf_values WHERE key='p_gula'))),
  r.j #>> '{error,code}' = 'MD02'
  AND (SELECT count(*) FROM public.inventory_batches WHERE product_id=(SELECT value::UUID FROM _sf_values WHERE key='p_gula')) = 0
  AND (SELECT count(*) FROM public.stock_movements WHERE product_id=(SELECT value::UUID FROM _sf_values WHERE key='p_gula')) = 0)
FROM r;

-- Otorisasi RPC stok awal.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _sf_fixture WHERE role_code='OWNER'))::TEXT, true);
SELECT pg_temp.catat_rpc(49, 'OWNER stok awal ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '1', '1000')
  ), gen_random_uuid()), 'AUTH2');
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _sf_fixture WHERE role_code='CASHIER'))::TEXT, true);
SELECT pg_temp.catat_rpc(50, 'CASHIER stok awal ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '1', '1000')
  ), gen_random_uuid()), 'AUTH2');
SELECT set_config('request.jwt.claims', '', true);
SELECT pg_temp.catat_rpc(51, 'Tanpa login stok awal -> AUTH1', '{ok:false, AUTH1}',
  public.stock_opening_record(jsonb_build_array(
    pg_temp.sf_item((SELECT value::UUID FROM _sf_values WHERE key='p_beras'), 'WAREHOUSE', '1', '1000')
  ), gen_random_uuid()), 'AUTH1');

-- Rencana FIFO internal.
RESET ROLE;
SELECT pg_temp.catat(52, 'FIFO memakai urutan received_at lalu id',
  'f1=10 lalu f2=2; available=15',
  q.aktual, q.ok)
FROM (
  SELECT format('n=%s first=%s/%s second=%s/%s available=%s',
    jsonb_array_length(r #> '{data,items}'),
    r #>> '{data,items,0,batch_id}', r #>> '{data,items,0,quantity}',
    r #>> '{data,items,1,batch_id}', r #>> '{data,items,1,quantity}',
    r #>> '{data,available}') AS aktual,
    r->>'ok' = 'true'
    AND jsonb_array_length(r #> '{data,items}') = 2
    AND (r #>> '{data,items,0,batch_id}') = (SELECT value FROM _sf_values WHERE key='b_f1')
    AND (r #>> '{data,items,0,quantity}')::NUMERIC = 10
    AND (r #>> '{data,items,1,batch_id}') = (SELECT value FROM _sf_values WHERE key='b_f2')
    AND (r #>> '{data,items,1,quantity}')::NUMERIC = 2
    AND (r #>> '{data,available}')::NUMERIC = 15 AS ok
  FROM (SELECT public.fn_stock_fifo_plan(
    (SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
    (SELECT id FROM public.stock_locations WHERE code='WAREHOUSE'), 12) AS r) x
) q;
SELECT pg_temp.catat(53, 'FIFO kurang stok -> STK02 dengan jumlah tersedia',
  'available=15; requested=16',
  q.aktual, q.ok)
FROM (
  SELECT format('code=%s available=%s requested=%s', r #>> '{error,code}',
    r #>> '{error,available}', r #>> '{error,requested}') AS aktual,
    r #>> '{error,code}' = 'STK02'
    AND (r #>> '{error,available}')::NUMERIC = 15
    AND (r #>> '{error,requested}')::NUMERIC = 16 AS ok
  FROM (SELECT public.fn_stock_fifo_plan(
    (SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
    (SELECT id FROM public.stock_locations WHERE code='WAREHOUSE'), 16) AS r) x
) q;
SELECT pg_temp.catat(54, 'FIFO mengunci baris dengan FOR UPDATE',
  'prosrc memuat FOR UPDATE OF b, bal',
  (SELECT prosrc ILIKE '%FOR UPDATE OF b, bal%' FROM pg_proc
    WHERE oid = 'public.fn_stock_fifo_plan(uuid,uuid,numeric)'::regprocedure),
  (SELECT prosrc ILIKE '%FOR UPDATE OF b, bal%' FROM pg_proc
    WHERE oid = 'public.fn_stock_fifo_plan(uuid,uuid,numeric)'::regprocedure));
SELECT pg_temp.catat(55, 'FIFO permintaan kecil memakai batch tertua',
  'hanya f1; quantity=3',
  q.aktual, q.ok)
FROM (
  SELECT format('n=%s batch=%s qty=%s', jsonb_array_length(r #> '{data,items}'),
    r #>> '{data,items,0,batch_id}', r #>> '{data,items,0,quantity}') AS aktual,
    jsonb_array_length(r #> '{data,items}') = 1
    AND (r #>> '{data,items,0,batch_id}') = (SELECT value FROM _sf_values WHERE key='b_f1')
    AND (r #>> '{data,items,0,quantity}')::NUMERIC = 3 AS ok
  FROM (SELECT public.fn_stock_fifo_plan(
    (SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
    (SELECT id FROM public.stock_locations WHERE code='WAREHOUSE'), 3) AS r) x
) q;

-- Jalur tunggal perubahan saldo.
INSERT INTO _sf_values (key, value)
SELECT 'sale1', public.fn_stock_apply_movement(
  (SELECT value::UUID FROM _sf_values WHERE key='b_f1'),
  (SELECT id FROM public.stock_locations WHERE code='WAREHOUSE'),
  'SALE', -2, 'verify', 'x', 'uji jual')::TEXT;
SELECT pg_temp.catat(56, 'Apply movement SALE mengurangi saldo',
  'balance_after=8; movement SALE -2',
  q.aktual, q.ok)
FROM (
  SELECT format('balance=%s movement=%s',
    (SELECT value::JSONB #>> '{data,balance_after}' FROM _sf_values WHERE key='sale1'),
    (SELECT quantity_delta FROM public.stock_movements WHERE movement_type='SALE')) AS aktual,
    (SELECT value::JSONB ->> 'ok' FROM _sf_values WHERE key='sale1') = 'true'
    AND (SELECT value::JSONB #>> '{data,balance_after}' FROM _sf_values WHERE key='sale1')::NUMERIC = 8
    AND (SELECT balance_after FROM public.stock_movements WHERE movement_type='SALE') = 8
    AND (SELECT quantity_delta FROM public.stock_movements WHERE movement_type='SALE') = -2 AS ok
) q;
SELECT pg_temp.catat(57, 'Saldo tidak boleh negatif -> STK02',
  'available=8; tidak ada movement baru',
  q.aktual, q.ok)
FROM (
  SELECT format('code=%s available=%s', r #>> '{error,code}', r #>> '{error,available}') AS aktual,
    r #>> '{error,code}' = 'STK02' AND (r #>> '{error,available}')::NUMERIC = 8
    AND (SELECT count(*) FROM public.stock_movements WHERE movement_type='SALE') = 1 AS ok
  FROM (SELECT public.fn_stock_apply_movement(
    (SELECT value::UUID FROM _sf_values WHERE key='b_f1'),
    (SELECT id FROM public.stock_locations WHERE code='WAREHOUSE'),
    'SALE', -100, 'verify', 'x', 'uji kurang') AS r) x
) q;
SELECT pg_temp.catat(58, 'Delta nol ditolak MD02', 'MD02',
  r #>> '{error,code}', r #>> '{error,code}' = 'MD02')
FROM (SELECT public.fn_stock_apply_movement(
    (SELECT value::UUID FROM _sf_values WHERE key='b_f1'),
    (SELECT id FROM public.stock_locations WHERE code='WAREHOUSE'), 'SALE', 0) AS r) x;
SELECT pg_temp.catat(59, 'Batch apply tidak ditemukan -> MD03', 'MD03',
  r #>> '{error,code}', r #>> '{error,code}' = 'MD03')
FROM (SELECT public.fn_stock_apply_movement(gen_random_uuid(),
    (SELECT id FROM public.stock_locations WHERE code='WAREHOUSE'), 'SALE', -1) AS r) x;
SELECT pg_temp.catat(60, 'Jenis movement tidak valid -> MD02', 'MD02',
  r #>> '{error,code}', r #>> '{error,code}' = 'MD02')
FROM (SELECT public.fn_stock_apply_movement(
    (SELECT value::UUID FROM _sf_values WHERE key='b_f1'),
    (SELECT id FROM public.stock_locations WHERE code='WAREHOUSE'), 'NGAWUR', 1) AS r) x;

-- Penjaga saldo dan append-only.
DO $guard$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.inventory_batch_balances SET quantity = 1
    WHERE batch_id = (SELECT value::UUID FROM _sf_values WHERE key='b_f1');
  EXCEPTION WHEN insufficient_privilege THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(61, 'Update saldo langsung ditolak', '42501', v_blocked, v_blocked);
END;
$guard$;
DO $guard2$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.stock_movements SET reason = 'x' WHERE movement_type = 'SALE';
  EXCEPTION WHEN insufficient_privilege THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(62, 'Update stock_movements ditolak', 'append-only', v_blocked, v_blocked);
END;
$guard2$;
DO $guard3$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    TRUNCATE public.stock_movements CASCADE;
  EXCEPTION WHEN insufficient_privilege THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(63, 'TRUNCATE stock_movements ditolak', 'append-only', v_blocked, v_blocked);
END;
$guard3$;

-- RPC status batch.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _sf_fixture WHERE role_code='ADMIN'))::TEXT, true);

SELECT pg_temp.catat_rpc(64, 'ADMIN mengarantina batch dengan alasan', 'ok=true',
  public.stock_batch_set_status((SELECT value::UUID FROM _sf_values WHERE key='b_f2'),
    'QUARANTINE', 'rusak fisik'));
SELECT pg_temp.catat_rpc(65, 'Status batch tidak valid -> MD02', '{ok:false, MD02}',
  public.stock_batch_set_status((SELECT value::UUID FROM _sf_values WHERE key='b_f2'),
    'BROKEN', 'rusak fisik'), 'MD02');
SELECT pg_temp.catat_rpc(66, 'Alasan status kurang dari 3 karakter -> MD02', '{ok:false, MD02}',
  public.stock_batch_set_status((SELECT value::UUID FROM _sf_values WHERE key='b_f2'),
    'AVAILABLE', 'ab'), 'MD02');
SELECT pg_temp.catat_rpc(67, 'Batch status tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.stock_batch_set_status(gen_random_uuid(), 'QUARANTINE', 'rusak fisik'), 'MD03');
SELECT pg_temp.catat_rpc(68, 'Status sama ditolak MD02', '{ok:false, MD02}',
  public.stock_batch_set_status((SELECT value::UUID FROM _sf_values WHERE key='b_f2'),
    'QUARANTINE', 'rusak fisik'), 'MD02');

-- Daftar batch (ADMIN).
SELECT pg_temp.catat(69, 'Daftar batch terurut FIFO dengan fifo_rank',
  '4 batch; f1,f2,f3,f4; rank f1=1 f3=2',
  q.aktual, q.ok)
FROM (
  SELECT format('n=%s urut=%s rank1=%s rank3=%s',
    jsonb_array_length(r #> '{data,items}'),
    r #>> '{data,items,0,batch_id}' = (SELECT value FROM _sf_values WHERE key='b_f1')
    AND r #>> '{data,items,1,batch_id}' = (SELECT value FROM _sf_values WHERE key='b_f2')
    AND r #>> '{data,items,2,batch_id}' = (SELECT value FROM _sf_values WHERE key='b_f3')
    AND r #>> '{data,items,3,batch_id}' = (SELECT value FROM _sf_values WHERE key='b_f4'),
    r #>> '{data,items,0,fifo_rank}', r #>> '{data,items,2,fifo_rank}') AS aktual,
    r->>'ok' = 'true' AND r #>> '{data,total}' = '4'
    AND jsonb_array_length(r #> '{data,items}') = 4
    AND r #>> '{data,items,0,batch_id}' = (SELECT value FROM _sf_values WHERE key='b_f1')
    AND r #>> '{data,items,1,batch_id}' = (SELECT value FROM _sf_values WHERE key='b_f2')
    AND r #>> '{data,items,2,batch_id}' = (SELECT value FROM _sf_values WHERE key='b_f3')
    AND r #>> '{data,items,3,batch_id}' = (SELECT value FROM _sf_values WHERE key='b_f4')
    AND r #>> '{data,items,0,fifo_rank}' = '1'
    AND r #>> '{data,items,2,fifo_rank}' = '2' AS ok
  FROM (SELECT public.stock_batch_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
    'ALL', 'ALL', 50, 0) AS r) x
) q;
SELECT pg_temp.catat(70, 'Batch kedaluwarsa tidak layak jual',
  'f4 sellable=false; fifo_rank NULL',
  format('sellable=%s rank=%s', i #>> '{sellable}', i #>> '{fifo_rank}'),
  (i #>> '{sellable}')::BOOLEAN = false AND (i #>> '{fifo_rank}') IS NULL)
FROM (SELECT public.stock_batch_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
    'ALL', 'ALL', 50, 0) AS r) x,
  LATERAL (SELECT i FROM jsonb_array_elements(x.r #> '{data,items}') i
    WHERE i->>'batch_id' = (SELECT value FROM _sf_values WHERE key='b_f4')) q(i);
SELECT pg_temp.catat(71, 'Batch karantina tidak layak jual',
  'f2 sellable=false; fifo_rank NULL',
  format('sellable=%s rank=%s', i #>> '{sellable}', i #>> '{fifo_rank}'),
  (i #>> '{sellable}')::BOOLEAN = false AND (i #>> '{fifo_rank}') IS NULL)
FROM (SELECT public.stock_batch_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
    'ALL', 'ALL', 50, 0) AS r) x,
  LATERAL (SELECT i FROM jsonb_array_elements(x.r #> '{data,items}') i
    WHERE i->>'batch_id' = (SELECT value FROM _sf_values WHERE key='b_f2')) q(i);
SELECT pg_temp.catat(72, 'Filter lokasi WAREHOUSE hanya batch bergudang',
  'total=3; f3 tidak muncul',
  format('total=%s tanpa_f3=%s', r #>> '{data,total}',
    NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'batch_id' = (SELECT value FROM _sf_values WHERE key='b_f3'))),
  r #>> '{data,total}' = '3'
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
    WHERE i->>'batch_id' = (SELECT value FROM _sf_values WHERE key='b_f3')))
FROM (SELECT public.stock_batch_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
  'WAREHOUSE', 'ALL', 50, 0) AS r) x;
SELECT pg_temp.catat(73, 'Filter status QUARANTINE hanya batch karantina',
  'total=1; batch f2',
  format('total=%s id=%s', r #>> '{data,total}', r #>> '{data,items,0,batch_id}'),
  r #>> '{data,total}' = '1'
  AND r #>> '{data,items,0,batch_id}' = (SELECT value FROM _sf_values WHERE key='b_f2'))
FROM (SELECT public.stock_batch_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
  'ALL', 'QUARANTINE', 50, 0) AS r) x;
SELECT pg_temp.catat(74, 'Paginasi daftar batch konsisten',
  'items=2; total=4; offset=1',
  format('items=%s total=%s first=%s', jsonb_array_length(r #> '{data,items}'),
    r #>> '{data,total}', r #>> '{data,items,0,batch_id}'),
  jsonb_array_length(r #> '{data,items}') = 2
  AND r #>> '{data,total}' = '4'
  AND r #>> '{data,items,0,batch_id}' = (SELECT value FROM _sf_values WHERE key='b_f2'))
FROM (SELECT public.stock_batch_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
  'ALL', 'ALL', 2, 1) AS r) x;
SELECT pg_temp.catat(75, 'Filter daftar batch tidak valid -> MD02',
  'lokasi MD02; status MD02',
  format('lokasi=%s status=%s', loc #>> '{error,code}', st #>> '{error,code}'),
  loc #>> '{error,code}' = 'MD02' AND st #>> '{error,code}' = 'MD02')
FROM (SELECT public.stock_batch_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
    'NOWHERE', 'ALL', 50, 0) AS loc,
  public.stock_batch_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
    'ALL', 'BROKEN', 50, 0) AS st) x;
SELECT pg_temp.catat_rpc(76, 'Produk daftar batch tidak ada -> MD03', '{ok:false, MD03}',
  public.stock_batch_list(gen_random_uuid(), 'ALL', 'ALL', 50, 0), 'MD03');

-- Ringkasan persediaan (ADMIN). Database pemilik sudah berisi produk lain,
-- jadi semua pemeriksaan jumlah memakai awalan unik atau selisih baseline.
SELECT pg_temp.catat(77, 'Ringkasan ADMIN memuat empat produk fixture',
  'total=4; counts.all=4 saat difilter awalan',
  format('total=%s all=%s base_all=%s', r #>> '{data,total}',
    r #>> '{data,counts,all}', (SELECT value FROM _sf_values WHERE key='base_all')),
  r #>> '{data,total}' = '4'
  AND r #>> '{data,counts,all}' = '4')
FROM (SELECT public.stock_summary_list((SELECT value FROM _sf_values WHERE key='prefix'),
    'ALL', 50, 0) AS r) x;
SELECT pg_temp.catat(78, 'Ringkasan Beras menghitung gudang, toko, dan nilai FIFO',
  'WH=16; STORE=4; total=20; nilai=213000',
  format('WH=%s STORE=%s total=%s nilai=%s', i #>> '{warehouse_qty}', i #>> '{store_qty}',
    i #>> '{total_qty}', i #>> '{inventory_value}'),
  (i #>> '{warehouse_qty}')::NUMERIC = 16
  AND (i #>> '{store_qty}')::NUMERIC = 4
  AND (i #>> '{total_qty}')::NUMERIC = 20
  AND (i #>> '{inventory_value}')::BIGINT = 213000)
FROM (SELECT public.stock_summary_list((SELECT value FROM _sf_values WHERE key='prefix'),
    'ALL', 50, 0) AS r) x,
  LATERAL (SELECT i FROM jsonb_array_elements(x.r #> '{data,items}') i
    WHERE i->>'product_id' = (SELECT value FROM _sf_values WHERE key='p_beras')) q(i);
SELECT pg_temp.catat(79, 'Status ringkasan: Beras OK, Kecap EXPIRING, Telur LOW, Gula OUT',
  'OK/EXPIRING/LOW/OUT',
  string_agg(i->>'name' || '=' || (i->>'status'), ', ' ORDER BY i->>'name'),
  count(*) FILTER (WHERE
    (i->>'product_id' = (SELECT value FROM _sf_values WHERE key='p_beras') AND i->>'status' = 'OK')
    OR (i->>'product_id' = (SELECT value FROM _sf_values WHERE key='p_kecap') AND i->>'status' = 'EXPIRING')
    OR (i->>'product_id' = (SELECT value FROM _sf_values WHERE key='p_telur') AND i->>'status' = 'LOW')
    OR (i->>'product_id' = (SELECT value FROM _sf_values WHERE key='p_gula') AND i->>'status' = 'OUT')) = 4)
FROM (SELECT public.stock_summary_list((SELECT value FROM _sf_values WHERE key='prefix'),
    'ALL', 50, 0) AS r) x,
  LATERAL (SELECT i FROM jsonb_array_elements(x.r #> '{data,items}') i) q(i);
SELECT pg_temp.catat(80, 'Filter OUT hanya produk tanpa stok', 'total=1; Gula',
  format('total=%s nama=%s', r #>> '{data,total}', r #>> '{data,items,0,name}'),
  r #>> '{data,total}' = '1'
  AND r #>> '{data,items,0,name}' = (SELECT value FROM _sf_values WHERE key='prefix') || ' Gula')
FROM (SELECT public.stock_summary_list((SELECT value FROM _sf_values WHERE key='prefix'),
  'OUT', 50, 0) AS r) x;
SELECT pg_temp.catat(81, 'Filter LOW hanya stok menipis', 'total=1; Telur',
  format('total=%s nama=%s', r #>> '{data,total}', r #>> '{data,items,0,name}'),
  r #>> '{data,total}' = '1'
  AND r #>> '{data,items,0,name}' = (SELECT value FROM _sf_values WHERE key='prefix') || ' Telur')
FROM (SELECT public.stock_summary_list((SELECT value FROM _sf_values WHERE key='prefix'),
  'LOW', 50, 0) AS r) x;
SELECT pg_temp.catat(82, 'Filter EXPIRING hanya batch hampir kedaluwarsa', 'total=1; Kecap',
  format('total=%s nama=%s', r #>> '{data,total}', r #>> '{data,items,0,name}'),
  r #>> '{data,total}' = '1'
  AND r #>> '{data,items,0,name}' = (SELECT value FROM _sf_values WHERE key='prefix') || ' Kecap')
FROM (SELECT public.stock_summary_list((SELECT value FROM _sf_values WHERE key='prefix'),
  'EXPIRING', 50, 0) AS r) x;
SELECT pg_temp.catat(83, 'Counts ringkasan konsisten (selisih baseline)',
  'all=baseline+4; low=baseline+1; expiring=baseline+1; out=baseline+1',
  format('all=%s low=%s expiring=%s out=%s base=%s/%s/%s/%s',
    r #>> '{data,counts,all}', r #>> '{data,counts,low}',
    r #>> '{data,counts,expiring}', r #>> '{data,counts,out}',
    (SELECT value FROM _sf_values WHERE key='base_all'),
    (SELECT value FROM _sf_values WHERE key='base_low'),
    (SELECT value FROM _sf_values WHERE key='base_expiring'),
    (SELECT value FROM _sf_values WHERE key='base_out')),
  (r #>> '{data,counts,all}')::INT = (SELECT value::INT FROM _sf_values WHERE key='base_all') + 4
  AND (r #>> '{data,counts,low}')::INT = (SELECT value::INT FROM _sf_values WHERE key='base_low') + 1
  AND (r #>> '{data,counts,expiring}')::INT = (SELECT value::INT FROM _sf_values WHERE key='base_expiring') + 1
  AND (r #>> '{data,counts,out}')::INT = (SELECT value::INT FROM _sf_values WHERE key='base_out') + 1)
FROM (SELECT public.stock_summary_list(NULL, 'ALL', 50, 0) AS r) x;
SELECT pg_temp.catat(84, 'Pencarian ringkasan melalui alias', 'total=1; Beras',
  format('total=%s nama=%s', r #>> '{data,total}', r #>> '{data,items,0,name}'),
  r #>> '{data,total}' = '1'
  AND r #>> '{data,items,0,name}' = (SELECT value FROM _sf_values WHERE key='prefix') || ' Beras')
FROM (SELECT public.stock_summary_list(
    (SELECT value FROM _sf_values WHERE key='prefix') || ' beras pulen', 'ALL', 50, 0) AS r) x;
SELECT pg_temp.catat(85, 'Pencarian ringkasan melalui SKU', 'total=1; Beras',
  format('total=%s nama=%s', r #>> '{data,total}', r #>> '{data,items,0,name}'),
  r #>> '{data,total}' = '1'
  AND r #>> '{data,items,0,name}' = (SELECT value FROM _sf_values WHERE key='prefix') || ' Beras')
FROM (SELECT public.stock_summary_list(
    (SELECT sku FROM public.products WHERE id = (SELECT value::UUID FROM _sf_values WHERE key='p_beras')),
    'ALL', 50, 0) AS r) x;
SELECT pg_temp.catat(86, 'Paginasi ringkasan konsisten', 'items=1; total=4; offset=1',
  format('items=%s total=%s', jsonb_array_length(r #> '{data,items}'), r #>> '{data,total}'),
  jsonb_array_length(r #> '{data,items}') = 1 AND r #>> '{data,total}' = '4')
FROM (SELECT public.stock_summary_list((SELECT value FROM _sf_values WHERE key='prefix'),
  'ALL', 1, 1) AS r) x;
SELECT pg_temp.catat(87, 'Filter/limit ringkasan tidak valid -> MD02',
  'filter MD02; limit0 MD02; limit201 MD02',
  format('filter=%s l0=%s l201=%s', f #>> '{error,code}', l0 #>> '{error,code}', l201 #>> '{error,code}'),
  f #>> '{error,code}' = 'MD02' AND l0 #>> '{error,code}' = 'MD02'
  AND l201 #>> '{error,code}' = 'MD02')
FROM (SELECT public.stock_summary_list(NULL, 'BROKEN', 50, 0) AS f,
  public.stock_summary_list(NULL, 'ALL', 0, 0) AS l0,
  public.stock_summary_list(NULL, 'ALL', 201, 0) AS l201) x;

-- Kartu stok (ADMIN).
SELECT pg_temp.catat(88, 'Kartu stok terbaru di atas dan memuat SALE',
  'total=5; item0=SALE; balance=8',
  format('total=%s tipe0=%s saldo0=%s', r #>> '{data,total}',
    r #>> '{data,items,0,movement_type}', r #>> '{data,items,0,balance_after}'),
  r #>> '{data,total}' = '5'
  AND r #>> '{data,items,0,movement_type}' = 'SALE'
  AND (r #>> '{data,items,0,balance_after}')::NUMERIC = 8)
FROM (SELECT public.stock_card_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
  NULL, 'ALL', 50, 0) AS r) x;
SELECT pg_temp.catat(89, 'Kartu stok memakai zona Asia/Jakarta',
  'format DD-MM-YYYY HH24:MI dan cocok dengan movement_at',
  format('%s vs %s', r #>> '{data,items,0,movement_at_wib}',
    to_char((r #>> '{data,items,0,movement_at}')::TIMESTAMPTZ AT TIME ZONE 'Asia/Jakarta', 'DD-MM-YYYY HH24:MI')),
  (r #>> '{data,items,0,movement_at_wib}') ~ '^[0-9]{2}-[0-9]{2}-[0-9]{4} [0-9]{2}:[0-9]{2}$'
  AND r #>> '{data,items,0,movement_at_wib}' =
    to_char((r #>> '{data,items,0,movement_at}')::TIMESTAMPTZ AT TIME ZONE 'Asia/Jakarta', 'DD-MM-YYYY HH24:MI'))
FROM (SELECT public.stock_card_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
  NULL, 'ALL', 50, 0) AS r) x;
SELECT pg_temp.catat(90, 'Filter batch kartu stok', 'total=2 untuk f1',
  format('total=%s batch=%s', r #>> '{data,total}', r #>> '{data,items,0,batch_code}'),
  r #>> '{data,total}' = '2'
  AND r #>> '{data,items,0,batch_code}' = (SELECT batch_code FROM public.inventory_batches
    WHERE id = (SELECT value::UUID FROM _sf_values WHERE key='b_f1')))
FROM (SELECT public.stock_card_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
  (SELECT value::UUID FROM _sf_values WHERE key='b_f1'), 'ALL', 50, 0) AS r) x;
SELECT pg_temp.catat(91, 'Filter lokasi kartu stok', 'total=1 untuk STORE',
  format('total=%s lokasi=%s', r #>> '{data,total}', r #>> '{data,items,0,location_code}'),
  r #>> '{data,total}' = '1' AND r #>> '{data,items,0,location_code}' = 'STORE')
FROM (SELECT public.stock_card_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
  NULL, 'STORE', 50, 0) AS r) x;
SELECT pg_temp.catat(92, 'Paginasi kartu stok konsisten', 'items=2; total=5; offset=1',
  format('items=%s total=%s', jsonb_array_length(r #> '{data,items}'), r #>> '{data,total}'),
  jsonb_array_length(r #> '{data,items}') = 2 AND r #>> '{data,total}' = '5')
FROM (SELECT public.stock_card_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
  NULL, 'ALL', 2, 1) AS r) x;
SELECT pg_temp.catat(93, 'Kartu stok argumen tidak valid',
  'produk MD03; batch MD03; lokasi MD02',
  format('produk=%s batch=%s lokasi=%s', p #>> '{error,code}', b #>> '{error,code}', l #>> '{error,code}'),
  p #>> '{error,code}' = 'MD03' AND b #>> '{error,code}' = 'MD03'
  AND l #>> '{error,code}' = 'MD02')
FROM (SELECT
  public.stock_card_list(gen_random_uuid(), NULL, 'ALL', 50, 0) AS p,
  public.stock_card_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
    gen_random_uuid(), 'ALL', 50, 0) AS b,
  public.stock_card_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
    NULL, 'NOWHERE', 50, 0) AS l) x;

-- OWNER membaca nilai persediaan.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _sf_fixture WHERE role_code='OWNER'))::TEXT, true);
SELECT pg_temp.catat(94, 'OWNER melihat nilai persediaan Beras',
  'inventory_value=213000',
  format('nilai=%s', i #>> '{inventory_value}'),
  (i #>> '{inventory_value}')::BIGINT = 213000)
FROM (SELECT public.stock_summary_list((SELECT value FROM _sf_values WHERE key='prefix'),
    'ALL', 50, 0) AS r) x,
  LATERAL (SELECT i FROM jsonb_array_elements(x.r #> '{data,items}') i
    WHERE i->>'product_id' = (SELECT value FROM _sf_values WHERE key='p_beras')) q(i);

-- CASHIER hanya ringkasan tanpa nilai/HPP.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _sf_fixture WHERE role_code='CASHIER'))::TEXT, true);
SELECT pg_temp.catat_rpc(95, 'CASHIER daftar batch ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_batch_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
    'ALL', 'ALL', 50, 0), 'AUTH2');
SELECT pg_temp.catat(96, 'CASHIER ringkasan tanpa nilai/HPP',
  'ok=true; items=4; semua inventory_value NULL; tanpa unit_cost/hpp',
  format('ok=%s items=%s nilai_null=%s tanpa_hpp=%s', r->>'ok',
    jsonb_array_length(r #> '{data,items}'),
    (SELECT bool_and((i->>'inventory_value') IS NULL) FROM jsonb_array_elements(r #> '{data,items}') i),
    (SELECT bool_and(NOT (i ? 'unit_cost') AND NOT (i ? 'hpp') AND NOT (i ? 'reference_cost'))
      FROM jsonb_array_elements(r #> '{data,items}') i)),
  r->>'ok' = 'true'
  AND jsonb_array_length(r #> '{data,items}') = 4
  AND (SELECT bool_and((i->>'inventory_value') IS NULL) FROM jsonb_array_elements(r #> '{data,items}') i)
  AND (SELECT bool_and(NOT (i ? 'unit_cost') AND NOT (i ? 'hpp') AND NOT (i ? 'reference_cost'))
    FROM jsonb_array_elements(r #> '{data,items}') i))
FROM (SELECT public.stock_summary_list((SELECT value FROM _sf_values WHERE key='prefix'),
    'ALL', 50, 0) AS r) x;
SELECT pg_temp.catat_rpc(97, 'CASHIER kartu stok ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_card_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
    NULL, 'ALL', 50, 0), 'AUTH2');
SELECT pg_temp.catat(98, 'CASHIER tidak dapat SELECT langsung tabel stok',
  'lokasi/batch/saldo/movement = 0 baris',
  q.aktual, q.ok)
FROM (
  SELECT format('%s/%s/%s/%s',
    (SELECT count(*) FROM public.stock_locations),
    (SELECT count(*) FROM public.inventory_batches),
    (SELECT count(*) FROM public.inventory_batch_balances),
    (SELECT count(*) FROM public.stock_movements)) AS aktual,
    (SELECT count(*) FROM public.stock_locations) = 0
    AND (SELECT count(*) FROM public.inventory_batches) = 0
    AND (SELECT count(*) FROM public.inventory_batch_balances) = 0
    AND (SELECT count(*) FROM public.stock_movements) = 0 AS ok
) q;

-- 83, 97, 105. Tanpa login.
SELECT set_config('request.jwt.claims', '', true);
SELECT pg_temp.catat_rpc(99, 'Tanpa login daftar batch -> AUTH1', '{ok:false, AUTH1}',
  public.stock_batch_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
    'ALL', 'ALL', 50, 0), 'AUTH1');
SELECT pg_temp.catat_rpc(100, 'Tanpa login ringkasan -> AUTH1', '{ok:false, AUTH1}',
  public.stock_summary_list(NULL, 'ALL', 50, 0), 'AUTH1');
SELECT pg_temp.catat_rpc(101, 'Tanpa login kartu stok -> AUTH1', '{ok:false, AUTH1}',
  public.stock_card_list((SELECT value::UUID FROM _sf_values WHERE key='p_beras'),
    NULL, 'ALL', 50, 0), 'AUTH1');

-- @@APPEND@@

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
