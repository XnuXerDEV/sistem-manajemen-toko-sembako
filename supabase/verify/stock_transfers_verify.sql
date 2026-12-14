-- ============================================================================
-- supabase/verify/stock_transfers_verify.sql
-- Tahap 5b (LANGKAH A + B): struktur tabel, penomoran dokumen, RPC
-- stock_transfer_preview/create/list/get, dan RPC permintaan kasir
-- stock_transfer_request_create/list/reject.
-- Persetujuan tetap lewat p_request_id pada stock_transfer_create.
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- Tahan terhadap data lain: nama produk fixture berawalan unik per jalankan
-- (stv-<uuid>), total daftar dibandingkan sebagai selisih baseline, dan
-- nomor dokumen dibandingkan sebagai pola + selisih urutan, bukan angka mutlak.
-- Hasil akhir: satu tabel pemeriksaan | hasil_diharapkan | hasil_aktual | lulus.
-- Jumlah baris hasil: 119 pemeriksaan bernomor + 1 RINGKASAN = 120 baris.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut INTEGER PRIMARY KEY,
  pemeriksaan TEXT NOT NULL,
  hasil_diharapkan TEXT NOT NULL,
  hasil_aktual TEXT,
  lulus BOOLEAN
) ON COMMIT DROP;
CREATE TEMP TABLE _st_fixture (
  role_code TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _st_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;
CREATE TEMP TABLE _st_docs (
  label TEXT PRIMARY KEY,
  transfer_id UUID NOT NULL,
  doc_number TEXT NOT NULL
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _st_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE ON _st_values TO authenticated;
GRANT INSERT, SELECT ON _st_docs TO authenticated;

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
CREATE OR REPLACE FUNCTION pg_temp.st_item(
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
GRANT EXECUTE ON FUNCTION pg_temp.st_item(UUID, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT) TO authenticated;

-- Enam tabel pemindahan ada dengan RLS ENABLE dan FORCE.
SELECT pg_temp.catat(1, 'Enam tabel pemindahan ada dengan RLS ENABLE+FORCE',
  '6 tabel; rls=true; force=true', q.aktual, q.ok)
FROM (
  SELECT string_agg(c.relname || '=' || c.relrowsecurity || '/' || c.relforcerowsecurity, ', ' ORDER BY c.relname) AS aktual,
    count(*) = 6 AND bool_and(c.relrowsecurity AND c.relforcerowsecurity) AS ok
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relname IN ('stock_document_counters', 'stock_transfers', 'stock_transfer_items',
      'stock_transfer_allocations', 'stock_transfer_requests', 'stock_transfer_request_items')
) q;

-- Kolom wajib tersedia.
SELECT pg_temp.catat(2, 'Kolom wajib tabel pemindahan tersedia',
  'counters 3; transfers 9; items 4; allocations 5; requests 10; req_items 4',
  q.aktual, q.ok)
FROM (
  SELECT format('counters=%s transfers=%s items=%s allocations=%s requests=%s req_items=%s',
    (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
      AND table_name='stock_document_counters' AND column_name IN ('prefix','period','last_value')),
    (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
      AND table_name='stock_transfers' AND column_name IN ('id','doc_number','direction','from_location_id','to_location_id','request_id','note','created_at','created_by')),
    (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
      AND table_name='stock_transfer_items' AND column_name IN ('id','transfer_id','product_id','quantity')),
    (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
      AND table_name='stock_transfer_allocations' AND column_name IN ('id','transfer_item_id','batch_id','quantity','unit_cost')),
    (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
      AND table_name='stock_transfer_requests' AND column_name IN ('id','request_number','requested_by','note','status','decided_by','decided_at','decision_reason','transfer_id','created_at')),
    (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
      AND table_name='stock_transfer_request_items' AND column_name IN ('id','request_id','product_id','quantity'))
  ) AS aktual,
  (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
    AND table_name='stock_document_counters' AND column_name IN ('prefix','period','last_value')) = 3
  AND (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
    AND table_name='stock_transfers' AND column_name IN ('id','doc_number','direction','from_location_id','to_location_id','request_id','note','created_at','created_by')) = 9
  AND (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
    AND table_name='stock_transfer_items' AND column_name IN ('id','transfer_id','product_id','quantity')) = 4
  AND (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
    AND table_name='stock_transfer_allocations' AND column_name IN ('id','transfer_item_id','batch_id','quantity','unit_cost')) = 5
  AND (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
    AND table_name='stock_transfer_requests' AND column_name IN ('id','request_number','requested_by','note','status','decided_by','decided_at','decision_reason','transfer_id','created_at')) = 10
  AND (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
    AND table_name='stock_transfer_request_items' AND column_name IN ('id','request_id','product_id','quantity')) = 4 AS ok
) q;

-- Counter internal: authenticated/anon/service_role tanpa SELECT/INSERT/UPDATE/DELETE
-- dan tanpa policy sama sekali.
SELECT pg_temp.catat(3, 'stock_document_counters tanpa akses role klien',
  'tanpa privilege authenticated; tanpa policy',
  q.aktual, q.ok)
FROM (
  SELECT format('auth_sel=%s auth_ins=%s anon_sel=%s svc_sel=%s policies=%s',
    has_table_privilege('authenticated', 'public.stock_document_counters', 'SELECT'),
    has_table_privilege('authenticated', 'public.stock_document_counters', 'INSERT'),
    has_table_privilege('anon', 'public.stock_document_counters', 'SELECT'),
    has_table_privilege('service_role', 'public.stock_document_counters', 'SELECT'),
    (SELECT count(*) FROM pg_policy WHERE polrelid = 'public.stock_document_counters'::regclass)
  ) AS aktual,
  NOT has_table_privilege('authenticated', 'public.stock_document_counters', 'SELECT')
  AND NOT has_table_privilege('authenticated', 'public.stock_document_counters', 'INSERT')
  AND NOT has_table_privilege('authenticated', 'public.stock_document_counters', 'UPDATE')
  AND NOT has_table_privilege('authenticated', 'public.stock_document_counters', 'DELETE')
  AND NOT has_table_privilege('anon', 'public.stock_document_counters', 'SELECT')
  AND NOT has_table_privilege('service_role', 'public.stock_document_counters', 'SELECT')
  AND (SELECT count(*) FROM pg_policy WHERE polrelid = 'public.stock_document_counters'::regclass) = 0 AS ok
) q;

-- Policy SELECT hanya OWNER/ADMIN pada lima tabel dokumen/permintaan.
SELECT pg_temp.catat(4, 'Policy SELECT hanya OWNER/ADMIN pada lima tabel',
  '5 policy SELECT dengan OWNER+ADMIN',
  q.aktual, q.ok)
FROM (
  SELECT string_agg(p.polname, ', ' ORDER BY p.polname) AS aktual,
    count(*) = 5 AND bool_and(p.polcmd = 'r'
      AND pg_get_expr(p.polqual, p.polrelid) ILIKE '%OWNER%'
      AND pg_get_expr(p.polqual, p.polrelid) ILIKE '%ADMIN%') AS ok
  FROM pg_policy p
  JOIN pg_class c ON c.oid = p.polrelid
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relname IN ('stock_transfers', 'stock_transfer_items', 'stock_transfer_allocations',
      'stock_transfer_requests', 'stock_transfer_request_items')
) q;

-- Tanpa hak tulis langsung ke keenam tabel; SELECT authenticated ada pada lima tabel dokumen.
SELECT pg_temp.catat(5, 'Tanpa hak tulis langsung; SELECT dokumen untuk authenticated',
  'tulis=0; select lima tabel dokumen=true',
  q.aktual, q.ok)
FROM (
  SELECT format('write=%s select=%s',
    (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('stock_document_counters', 'stock_transfers', 'stock_transfer_items',
          'stock_transfer_allocations', 'stock_transfer_requests', 'stock_transfer_request_items')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE')),
    (SELECT bool_and(has_table_privilege('authenticated', 'public.' || t, 'SELECT'))
      FROM unnest(ARRAY['stock_transfers', 'stock_transfer_items', 'stock_transfer_allocations',
        'stock_transfer_requests', 'stock_transfer_request_items']) t)
  ) AS aktual,
  NOT EXISTS (SELECT 1 FROM information_schema.role_table_grants g
    WHERE g.table_schema = 'public'
      AND g.table_name IN ('stock_document_counters', 'stock_transfers', 'stock_transfer_items',
        'stock_transfer_allocations', 'stock_transfer_requests', 'stock_transfer_request_items')
      AND g.grantee IN ('authenticated', 'anon', 'service_role')
      AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE'))
  AND (SELECT bool_and(has_table_privilege('authenticated', 'public.' || t, 'SELECT'))
    FROM unnest(ARRAY['stock_transfers', 'stock_transfer_items', 'stock_transfer_allocations',
      'stock_transfer_requests', 'stock_transfer_request_items']) t) AS ok
) q;

-- Trigger penjaga append-only dan status permintaan terpasang.
SELECT pg_temp.catat(6, 'Trigger append-only dan guard permintaan terpasang',
  '5 trigger ada', q.aktual, q.ok)
FROM (
  SELECT string_agg(tgname, ', ' ORDER BY tgname) AS aktual,
    count(*) = 5 AS ok
  FROM pg_trigger
  WHERE NOT tgisinternal
    AND tgname IN ('trg_stock_transfers_append_only', 'trg_stock_transfer_items_append_only',
      'trg_stock_transfer_allocations_append_only', 'trg_stock_transfer_request_items_append_only',
      'trg_stock_transfer_requests_guard')
) q;

-- CHECK kunci: lokasi berbeda, urutan arah, kuantitas positif, konsistensi status permintaan.
SELECT pg_temp.catat(7, 'CHECK kunci tabel pemindahan',
  'locations_diff; arah; qty item>0; qty alokasi>0; status permintaan',
  q.aktual, q.ok)
FROM (
  SELECT format('diff=%s arah=%s item=%s alok=%s status=%s',
    EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_stock_transfers_locations_diff'),
    EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.stock_transfers'::regclass
      AND contype = 'c' AND pg_get_constraintdef(oid) ~ 'WAREHOUSE_TO_STORE'),
    EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.stock_transfer_items'::regclass
      AND contype = 'c' AND pg_get_constraintdef(oid) ~ 'quantity > \(?0'),
    EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.stock_transfer_allocations'::regclass
      AND contype = 'c' AND pg_get_constraintdef(oid) ~ 'quantity > \(?0'),
    EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_request_status_consistency')
  ) AS aktual,
  EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_stock_transfers_locations_diff')
  AND EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.stock_transfers'::regclass
    AND contype = 'c' AND pg_get_constraintdef(oid) ~ 'WAREHOUSE_TO_STORE')
  AND EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.stock_transfer_items'::regclass
    AND contype = 'c' AND pg_get_constraintdef(oid) ~ 'quantity > \(?0')
  AND EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.stock_transfer_allocations'::regclass
    AND contype = 'c' AND pg_get_constraintdef(oid) ~ 'quantity > \(?0')
  AND EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_request_status_consistency') AS ok
) q;

-- Indeks utama ada.
SELECT pg_temp.catat(8, 'Indeks utama tabel pemindahan ada',
  '7 indeks ada', q.aktual, q.ok)
FROM (
  SELECT string_agg(nama, ', ' ORDER BY nama) AS aktual,
    count(*) = 7 AS ok
  FROM (VALUES
    ('idx_stock_transfers_direction'), ('idx_stock_transfers_created_at'),
    ('idx_stock_transfer_allocations_item'), ('idx_stock_transfer_allocations_batch'),
    ('idx_stock_transfer_requests_status'), ('idx_stock_transfer_requests_created'),
    ('stock_transfer_items_transfer_id_product_id_key')
  ) v(nama)
  WHERE to_regclass('public.' || nama) IS NOT NULL
) q;

-- Signature dan ACL empat RPC publik LANGKAH A serta fungsi internal tanpa GRANT klien.
SELECT pg_temp.catat(9, 'Signature/ACL empat RPC dan fungsi internal',
  '4 RPC authenticated; 3 internal tanpa authenticated',
  q.aktual, q.ok)
FROM (
  SELECT format('rpc=%s internal=%s',
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('stock_transfer_preview', 'stock_transfer_create', 'stock_transfer_list', 'stock_transfer_get')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')),
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('fn_stock_next_doc_number', 'fn_stock_fifo_plan_preview', 'fn_stock_format_quantity')
        AND p.prosecdef
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE'))
  ) AS aktual,
  to_regprocedure('public.stock_transfer_preview(text,jsonb)') IS NOT NULL
  AND to_regprocedure('public.stock_transfer_create(text,jsonb,text,uuid,uuid)') IS NOT NULL
  AND to_regprocedure('public.stock_transfer_list(integer,integer)') IS NOT NULL
  AND to_regprocedure('public.stock_transfer_get(uuid)') IS NOT NULL
  AND to_regprocedure('public.fn_stock_next_doc_number(text)') IS NOT NULL
  AND to_regprocedure('public.fn_stock_fifo_plan_preview(uuid,uuid,numeric)') IS NOT NULL
  AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN ('stock_transfer_preview', 'stock_transfer_create', 'stock_transfer_list', 'stock_transfer_get')
      AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
      AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 4
  AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN ('fn_stock_next_doc_number', 'fn_stock_fifo_plan_preview', 'fn_stock_format_quantity')
      AND p.prosecdef
      AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')) = 3 AS ok
) q;

-- Seed lokasi Gudang/Toko tetap ada (tidak menuntut jumlah total lokasi).
SELECT pg_temp.catat(10, 'Seed lokasi WAREHOUSE/Gudang dan STORE/Toko ada',
  'keduanya ada', q.aktual, q.ok)
FROM (
  SELECT COALESCE(string_agg(code || '=' || name, ', ' ORDER BY code), 'tidak ada') AS aktual,
    count(*) FILTER (WHERE code = 'WAREHOUSE' AND name = 'Gudang') = 1
    AND count(*) FILTER (WHERE code = 'STORE' AND name = 'Toko') = 1 AS ok
  FROM public.stock_locations
  WHERE code IN ('WAREHOUSE', 'STORE')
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
      VALUES (v_uid, 'stv-' || lower(v_role) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Tahap 5b ' || v_role, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _st_fixture VALUES (v_role, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

INSERT INTO _st_values (key, value) VALUES
  ('prefix', 'stv-' || replace(gen_random_uuid()::TEXT, '-', '')),
  ('key_c1', gen_random_uuid()::TEXT),
  ('key_c2', gen_random_uuid()::TEXT),
  ('key_c3', gen_random_uuid()::TEXT),
  ('key_vakum', gen_random_uuid()::TEXT),
  ('key_req_ok', gen_random_uuid()::TEXT),
  ('key_bad', gen_random_uuid()::TEXT),
  ('period', to_char(clock_timestamp() AT TIME ZONE 'Asia/Jakarta', 'YYYYMM'));

-- Tiga role fixture aktif.
SELECT pg_temp.catat(11, 'Tiga role fixture aktif',
  'OWNER, ADMIN, CASHIER aktif', q.aktual, q.ok)
FROM (
  SELECT string_agg(role_code, ', ' ORDER BY role_code) AS aktual,
    count(*) = 3 AND bool_and(is_active) AS ok
  FROM public.profiles
  WHERE user_id IN (SELECT user_id FROM _st_fixture)
) q;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _st_fixture WHERE role_code = 'ADMIN'))::TEXT, true);

-- Baseline total pemindahan global SEBELUM fixture dibuat (tahan data lama).
INSERT INTO _st_values (key, value)
SELECT 'base_total', r #>> '{data,total}'
FROM (SELECT public.stock_transfer_list(1, 0) AS r) x;

INSERT INTO _st_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _st_values WHERE key = 'prefix') || '-kg', 'Kilogram V5b', true, true, NULL) AS j) q;
INSERT INTO _st_values (key, value)
SELECT 'u_pcs', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _st_values WHERE key = 'prefix') || '-pcs', 'Pcs V5b', false, true, NULL) AS j) q;
INSERT INTO _st_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert((SELECT value FROM _st_values WHERE key = 'prefix') || '-Cat', NULL, true, NULL) AS j) q;

SELECT pg_temp.catat(12, 'ADMIN membuat satuan dan kategori fixture',
  'u_kg, u_pcs, cat terisi',
  format('kg=%s pcs=%s cat=%s',
    (SELECT value FROM _st_values WHERE key = 'u_kg'),
    (SELECT value FROM _st_values WHERE key = 'u_pcs'),
    (SELECT value FROM _st_values WHERE key = 'cat')),
  (SELECT count(*) FROM _st_values WHERE key IN ('u_kg', 'u_pcs', 'cat') AND value IS NOT NULL) = 3);

INSERT INTO _st_values (key, value)
SELECT 'p_beras', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _st_values WHERE key = 'prefix') || ' Beras', (SELECT value::UUID FROM _st_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _st_values WHERE key = 'u_kg'), (SELECT value::UUID FROM _st_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _st_values WHERE key = 'u_kg'), 5, NULL) AS j) q;
INSERT INTO _st_values (key, value)
SELECT 'p_kecap', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _st_values WHERE key = 'prefix') || ' Kecap', (SELECT value::UUID FROM _st_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _st_values WHERE key = 'u_kg'), (SELECT value::UUID FROM _st_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _st_values WHERE key = 'u_kg'), 2, NULL) AS j) q;
INSERT INTO _st_values (key, value)
SELECT 'p_telur', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _st_values WHERE key = 'prefix') || ' Telur', (SELECT value::UUID FROM _st_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _st_values WHERE key = 'u_pcs'), (SELECT value::UUID FROM _st_values WHERE key = 'u_pcs'),
  (SELECT value::UUID FROM _st_values WHERE key = 'u_pcs'), 10, NULL) AS j) q;
INSERT INTO _st_values (key, value)
SELECT 'p_vakum', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _st_values WHERE key = 'prefix') || ' Vakum', (SELECT value::UUID FROM _st_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _st_values WHERE key = 'u_kg'), (SELECT value::UUID FROM _st_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _st_values WHERE key = 'u_kg'), 1, NULL) AS j) q;

SELECT pg_temp.catat(13, 'ADMIN membuat empat produk fixture berawalan unik',
  '4 id produk',
  format('beras=%s kecap=%s telur=%s vakum=%s',
    (SELECT value FROM _st_values WHERE key = 'p_beras'), (SELECT value FROM _st_values WHERE key = 'p_kecap'),
    (SELECT value FROM _st_values WHERE key = 'p_telur'), (SELECT value FROM _st_values WHERE key = 'p_vakum')),
  (SELECT count(*) FROM _st_values WHERE key IN ('p_beras', 'p_kecap', 'p_telur', 'p_vakum') AND value IS NOT NULL) = 4);

-- Stok awal fixture lewat RPC 5a.
DO $opening$
DECLARE
  v_today DATE := (now() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_payload JSONB;
  v_res JSONB;
BEGIN
  v_payload := jsonb_build_array(
    pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'WAREHOUSE', '10', '10000',
      (((v_today - 10) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today + 30)::TEXT, 'f1'),
    pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'WAREHOUSE', '5', '11000',
      (((v_today - 8) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today + 5)::TEXT, 'f2'),
    pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'STORE', '4', '10500',
      (((v_today - 7) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today + 20)::TEXT, 'f3'),
    pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'WAREHOUSE', '3', '12000',
      (((v_today - 4) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today - 1)::TEXT, 'f4'),
    pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'WAREHOUSE', '4', '13000',
      (((v_today - 3) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today + 40)::TEXT, 'f5'),
    pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_kecap'), 'STORE', '1', '22000',
      (((v_today - 3) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, (v_today + 5)::TEXT, 'k1'),
    pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_telur'), 'WAREHOUSE', '3', '28500',
      (((v_today - 2) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, NULL, 't1'),
    pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_vakum'), 'WAREHOUSE', '2', '5000',
      (((v_today - 2) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT, NULL, 'v1')
  );
  INSERT INTO _st_values (key, value) VALUES ('today', v_today::TEXT), ('opening_result', '');
  v_res := public.stock_opening_record(v_payload, gen_random_uuid());
  UPDATE _st_values SET value = v_res::TEXT WHERE key = 'opening_result';
END;
$opening$;

INSERT INTO _st_values (key, value)
SELECT 'b_' || notes, id::TEXT
FROM public.inventory_batches
WHERE notes IN ('f1', 'f2', 'f3', 'f4', 'f5', 'k1', 't1', 'v1');

SELECT pg_temp.catat(14, 'Stok awal fixture tersimpan (delapan batch)',
  'ok=true; batch=8',
  format('ok=%s batch=%s',
    (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'opening_result'),
    (SELECT count(*) FROM public.inventory_batches WHERE notes IN ('f1','f2','f3','f4','f5','k1','t1','v1'))),
  (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'opening_result') = 'true'
  AND (SELECT count(*) FROM public.inventory_batches WHERE notes IN ('f1','f2','f3','f4','f5','k1','t1','v1')) = 8);

-- Karantina batch f5 dan nonaktifkan produk Vakum (setelah stok awal).
SELECT public.stock_batch_set_status((SELECT value::UUID FROM _st_values WHERE key = 'b_f5'), 'QUARANTINE', 'uji karantina') AS karantina;
SELECT public.master_product_set_active((SELECT value::UUID FROM _st_values WHERE key = 'p_vakum'), false) AS nonaktifkan;

-- Nilai persediaan fixture sebelum pemindahan (harus tetap sesudah pemindahan).
INSERT INTO _st_values (key, value)
SELECT 'value_before', COALESCE(SUM(bal.quantity * b.unit_cost), 0)::TEXT
FROM public.inventory_batch_balances bal
JOIN public.inventory_batches b ON b.id = bal.batch_id
WHERE b.product_id IN (
  (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'),
  (SELECT value::UUID FROM _st_values WHERE key = 'p_kecap'),
  (SELECT value::UUID FROM _st_values WHERE key = 'p_telur'),
  (SELECT value::UUID FROM _st_values WHERE key = 'p_vakum')
);

-- Preview: tersedia layak jual Beras di Gudang = f1(10)+f2(5)=15;
-- f4 kedaluwarsa dan f5 karantina tidak ikut.
SELECT pg_temp.catat(15, 'Preview Beras memakai FIFO dan melewati kedaluwarsa/karantina',
  'available=15; alokasi f1=10 f2=2',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s avail=%s n=%s q0=%s q1=%s cost0=%s',
    r->>'ok', r #>> '{data,items,0,available}', jsonb_array_length(r #> '{data,items,0,allocations}'),
    r #>> '{data,items,0,allocations,0,quantity}', r #>> '{data,items,0,allocations,1,quantity}',
    r #>> '{data,items,0,allocations,0,unit_cost}') AS aktual,
    r->>'ok' = 'true'
    AND (r #>> '{data,items,0,available}')::NUMERIC = 15
    AND jsonb_array_length(r #> '{data,items,0,allocations}') = 2
    AND (r #>> '{data,items,0,allocations,0,batch_id}') = (SELECT value FROM _st_values WHERE key = 'b_f1')
    AND (r #>> '{data,items,0,allocations,0,quantity}')::NUMERIC = 10
    AND (r #>> '{data,items,0,allocations,1,batch_id}') = (SELECT value FROM _st_values WHERE key = 'b_f2')
    AND (r #>> '{data,items,0,allocations,1,quantity}')::NUMERIC = 2
    AND (r #>> '{data,items,0,allocations,0,unit_cost}')::BIGINT = 10000 AS ok
  FROM (SELECT public.stock_transfer_preview('WAREHOUSE_TO_STORE',
    jsonb_build_array(pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'WAREHOUSE', '12', '0'))) AS r) x
) q;

-- Preview: stok kurang memberi galat per produk STK02, bukan menolak seluruh panggilan.
SELECT pg_temp.catat(16, 'Preview stok kurang -> galat per produk STK02',
  'ok=true; error.code=STK02; available=15',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s code=%s avail=%s msg=%s', r->>'ok',
    r #>> '{data,items,0,error,code}', r #>> '{data,items,0,error,available}',
    r #>> '{data,items,0,error,message}') AS aktual,
    r->>'ok' = 'true'
    AND r #>> '{data,items,0,error,code}' = 'STK02'
    AND (r #>> '{data,items,0,error,available}')::NUMERIC = 15 AS ok
  FROM (SELECT public.stock_transfer_preview('WAREHOUSE_TO_STORE',
    jsonb_build_array(pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'WAREHOUSE', '16', '0'))) AS r) x
) q;

-- Preview tidak mengubah stok dan tidak membuat dokumen.
SELECT pg_temp.catat(17, 'Preview tidak mengubah saldo atau dokumen',
  'saldo f1 WH=10; total pemindahan=baseline',
  q.aktual, q.ok)
FROM (
  SELECT format('f1=%s total=%s base=%s',
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')),
    (SELECT count(*) FROM public.stock_transfers),
    (SELECT value FROM _st_values WHERE key = 'base_total')) AS aktual,
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 10
    AND (SELECT count(*) FROM public.stock_transfers)::TEXT = (SELECT value FROM _st_values WHERE key = 'base_total') AS ok
) q;

SELECT pg_temp.catat_rpc(18, 'Preview arah tidak dikenal -> MD02', '{ok:false, MD02}',
  public.stock_transfer_preview('SIDEWAYS',
    jsonb_build_array(pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'WAREHOUSE', '1', '0'))), 'MD02');
SELECT pg_temp.catat_rpc(19, 'Preview kuantitas 0 -> MD02', '{ok:false, MD02}',
  public.stock_transfer_preview('WAREHOUSE_TO_STORE',
    jsonb_build_array(pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'WAREHOUSE', '0', '0'))), 'MD02');
SELECT pg_temp.catat_rpc(20, 'Preview kuantitas 4 desimal -> MD02', '{ok:false, MD02}',
  public.stock_transfer_preview('WAREHOUSE_TO_STORE',
    jsonb_build_array(pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'WAREHOUSE', '1.2345', '0'))), 'MD02');
SELECT pg_temp.catat_rpc(21, 'Preview pecahan pada satuan bulat -> MD02', '{ok:false, MD02}',
  public.stock_transfer_preview('WAREHOUSE_TO_STORE',
    jsonb_build_array(pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_telur'), 'WAREHOUSE', '1.5', '0'))), 'MD02');
SELECT pg_temp.catat_rpc(22, 'Preview produk dobel -> MD02', '{ok:false, MD02}',
  public.stock_transfer_preview('WAREHOUSE_TO_STORE', jsonb_build_array(
    pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'WAREHOUSE', '1', '0'),
    pg_temp.st_item((SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'WAREHOUSE', '1', '0'))), 'MD02');
SELECT pg_temp.catat_rpc(23, 'Preview produk tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.stock_transfer_preview('WAREHOUSE_TO_STORE',
    jsonb_build_array(pg_temp.st_item(gen_random_uuid(), 'WAREHOUSE', '1', '0'))), 'MD03');

-- Pemindahan sukses Gudang->Toko: Beras 12 (f1 10 + f2 2).
INSERT INTO _st_values (key, value)
SELECT 'create1_result', r::TEXT
FROM (SELECT public.stock_transfer_create('WAREHOUSE_TO_STORE',
  jsonb_build_array(jsonb_build_object(
    'product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 12)),
  'Pindah ke toko',
  NULL,
  (SELECT value::UUID FROM _st_values WHERE key = 'key_c1')) AS r) x;
INSERT INTO _st_docs (label, transfer_id, doc_number)
SELECT 'c1', (value::JSONB #>> '{data,transfer_id}')::UUID, value::JSONB #>> '{data,doc_number}'
FROM _st_values WHERE key = 'create1_result';

SELECT pg_temp.catat(24, 'Pemindahan Gudang->Toko sukses dengan nomor TRF berperiode Jakarta',
  'ok=true; doc=TRF-<period>-NNN',
  format('ok=%s doc=%s period=%s',
    (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'create1_result'),
    (SELECT doc_number FROM _st_docs WHERE label = 'c1'),
    (SELECT value FROM _st_values WHERE key = 'period')),
  (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'create1_result') = 'true'
  AND (SELECT doc_number FROM _st_docs WHERE label = 'c1')
      ~ ('^TRF-' || (SELECT value FROM _st_values WHERE key = 'period') || '-[0-9]{3,}$'));

SELECT pg_temp.catat(25, 'Saldo asal turun dan tujuan naik per batch yang sama',
  'f1 WH=0 STORE=10; f2 WH=3 STORE=2',
  q.aktual, q.ok)
FROM (
  SELECT format('f1WH=%s f1ST=%s f2WH=%s f2ST=%s',
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE')),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f2')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f2')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE'))) AS aktual,
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 0
    AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE')) = 10
    AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f2')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 3
    AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f2')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE')) = 2 AS ok
) q;

SELECT pg_temp.catat(26, 'Alokasi batch tersimpan dengan HPP salinan dan batch tidak berubah',
  'f1=10@10000; f2=2@11000; unit_cost batch tetap',
  q.aktual, q.ok)
FROM (
  SELECT string_agg(a.batch_id::TEXT || '=' || a.quantity || '@' || a.unit_cost, ', ' ORDER BY b.received_at, b.id) AS aktual,
    count(*) = 2
    AND bool_and(
      (a.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1') AND a.quantity = 10 AND a.unit_cost = 10000)
      OR (a.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f2') AND a.quantity = 2 AND a.unit_cost = 11000))
    AND (SELECT unit_cost FROM public.inventory_batches WHERE id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')) = 10000
    AND (SELECT unit_cost FROM public.inventory_batches WHERE id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f2')) = 11000 AS ok
  FROM public.stock_transfer_allocations a
  JOIN public.stock_transfer_items ti ON ti.id = a.transfer_item_id
  JOIN public.inventory_batches b ON b.id = a.batch_id
  WHERE ti.transfer_id = (SELECT transfer_id FROM _st_docs WHERE label = 'c1')
) q;

SELECT pg_temp.catat(27, 'Movement TRANSFER_OUT/IN per batch dengan reference ke dokumen',
  'OUT=2 IN=2; reference STOCK_TRANSFER/<id>; reason=catatan',
  q.aktual, q.ok)
FROM (
  SELECT format('out=%s in=%s ref_ok=%s reason_ok=%s',
    count(*) FILTER (WHERE m.movement_type = 'TRANSFER_OUT'),
    count(*) FILTER (WHERE m.movement_type = 'TRANSFER_IN'),
    bool_and(m.reference_type = 'STOCK_TRANSFER'
      AND m.reference_id = (SELECT transfer_id::TEXT FROM _st_docs WHERE label = 'c1')),
    bool_and(m.reason = 'Pindah ke toko')) AS aktual,
    count(*) FILTER (WHERE m.movement_type = 'TRANSFER_OUT') = 2
    AND count(*) FILTER (WHERE m.movement_type = 'TRANSFER_IN') = 2
    AND bool_and(m.reference_type = 'STOCK_TRANSFER'
      AND m.reference_id = (SELECT transfer_id::TEXT FROM _st_docs WHERE label = 'c1'))
    AND bool_and(m.reason = 'Pindah ke toko') AS ok
  FROM public.stock_movements m
  WHERE m.reference_type = 'STOCK_TRANSFER'
    AND m.reference_id = (SELECT transfer_id::TEXT FROM _st_docs WHERE label = 'c1')
) q;

SELECT pg_temp.catat(28, 'Kartu stok menampilkan pasangan TRANSFER_OUT/IN dokumen',
  'kartu f1 memuat OUT dan IN untuk dokumen c1',
  q.aktual, q.ok)
FROM (
  SELECT format('total=%s types=%s',
    r #>> '{data,total}',
    (SELECT string_agg(DISTINCT i->>'movement_type', ',')
      FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'reference_type' = 'STOCK_TRANSFER'
        AND i->>'reference_id' = (SELECT transfer_id::TEXT FROM _st_docs WHERE label = 'c1'))) AS aktual,
    r->>'ok' = 'true'
    AND EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'movement_type' = 'TRANSFER_OUT' AND i->>'reference_id' = (SELECT transfer_id::TEXT FROM _st_docs WHERE label = 'c1'))
    AND EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'movement_type' = 'TRANSFER_IN' AND i->>'reference_id' = (SELECT transfer_id::TEXT FROM _st_docs WHERE label = 'c1')) AS ok
  FROM (SELECT public.stock_card_list((SELECT value::UUID FROM _st_values WHERE key = 'p_beras'),
    (SELECT value::UUID FROM _st_values WHERE key = 'b_f1'), 'ALL', 50, 0) AS r) x
) q;

-- Pemindahan kedua: nomor dokumen berurutan (selisih suffix = 1).
INSERT INTO _st_values (key, value)
SELECT 'create2_result', r::TEXT
FROM (SELECT public.stock_transfer_create('WAREHOUSE_TO_STORE',
  jsonb_build_array(jsonb_build_object(
    'product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_telur'), 'quantity', 2)),
  NULL, NULL,
  (SELECT value::UUID FROM _st_values WHERE key = 'key_c2')) AS r) x;
INSERT INTO _st_docs (label, transfer_id, doc_number)
SELECT 'c2', (value::JSONB #>> '{data,transfer_id}')::UUID, value::JSONB #>> '{data,doc_number}'
FROM _st_values WHERE key = 'create2_result';

SELECT pg_temp.catat(29, 'Nomor dokumen kedua berurutan satu setelah pertama',
  'suffix(c2) = suffix(c1) + 1; periode sama',
  format('c1=%s c2=%s',
    (SELECT doc_number FROM _st_docs WHERE label = 'c1'),
    (SELECT doc_number FROM _st_docs WHERE label = 'c2')),
  (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'create2_result') = 'true'
  AND split_part((SELECT doc_number FROM _st_docs WHERE label = 'c2'), '-', 3)::INT
    = split_part((SELECT doc_number FROM _st_docs WHERE label = 'c1'), '-', 3)::INT + 1
  AND split_part((SELECT doc_number FROM _st_docs WHERE label = 'c2'), '-', 2)
    = (SELECT value FROM _st_values WHERE key = 'period'));

-- Replay idempotensi: hasil lama, tanpa dokumen/saldo baru.
WITH r AS (
  SELECT public.stock_transfer_create('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 12)),
    'Pindah ke toko', NULL,
    (SELECT value::UUID FROM _st_values WHERE key = 'key_c1')) AS j
)
SELECT pg_temp.catat(30, 'Replay idempotensi mengembalikan dokumen yang sama',
  'doc sama; saldo f1 STORE tetap 10',
  format('doc=%s same=%s f1ST=%s',
    r.j #>> '{data,doc_number}',
    (r.j #>> '{data,doc_number}') = (SELECT doc_number FROM _st_docs WHERE label = 'c1'),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE'))),
  (r.j #>> '{data,doc_number}') = (SELECT doc_number FROM _st_docs WHERE label = 'c1')
  AND (r.j #>> '{data,transfer_id}') = (SELECT transfer_id::TEXT FROM _st_docs WHERE label = 'c1')
  AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE')) = 10)
FROM r;

SELECT pg_temp.catat_rpc(31, 'Key sama payload beda -> IDE01', '{ok:false, IDE01}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 11)),
    'Pindah ke toko', NULL,
    (SELECT value::UUID FROM _st_values WHERE key = 'key_c1')), 'IDE01');

-- Atomik: campuran produk cukup + kurang -> STK02, tanpa perubahan apa pun.
WITH r AS (
  SELECT public.stock_transfer_create('WAREHOUSE_TO_STORE', jsonb_build_array(
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1),
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_kecap'), 'quantity', 1)
  ), NULL, NULL, (SELECT value::UUID FROM _st_values WHERE key = 'key_bad')) AS j
)
SELECT pg_temp.catat(32, 'Campuran cukup+kurang atomik -> STK02 tanpa perubahan',
  'STK02; tersedia Kecap WH=0; saldo Beras f2 WH tetap 3; dokumen baru=0',
  format('code=%s avail=%s prod=%s f2WH=%s docs=%s',
    r.j #>> '{error,code}', r.j #>> '{error,available}', r.j #>> '{error,product_id}',
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f2')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')),
    (SELECT count(*) FROM public.stock_transfers) - (SELECT value::INT FROM _st_values WHERE key = 'base_total')),
  r.j #>> '{error,code}' = 'STK02'
  AND (r.j #>> '{error,available}')::NUMERIC = 0
  AND r.j #>> '{error,product_id}' = (SELECT value FROM _st_values WHERE key = 'p_kecap')
  AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f2')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 3
  AND (SELECT count(*) FROM public.stock_transfers) - (SELECT value::INT FROM _st_values WHERE key = 'base_total') = 2)
FROM r;

-- Validasi create.
SELECT pg_temp.catat_rpc(33, 'Create produk dobel -> MD02', '{ok:false, MD02}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE', jsonb_build_array(
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1),
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)
  ), NULL, NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(34, 'Create kuantitas 0 -> MD02', '{ok:false, MD02}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 0)),
    NULL, NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(35, 'Create kuantitas 4 desimal -> MD02', '{ok:false, MD02}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1.2345)),
    NULL, NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(36, 'Create pecahan pada satuan bulat -> MD02', '{ok:false, MD02}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_telur'), 'quantity', 1.5)),
    NULL, NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(37, 'Create produk tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', gen_random_uuid(), 'quantity', 1)),
    NULL, NULL, gen_random_uuid()), 'MD03');
SELECT pg_temp.catat_rpc(38, 'Create arah tidak dikenal -> MD02', '{ok:false, MD02}',
  public.stock_transfer_create('SIDEWAYS',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)),
    NULL, NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(39, 'Create items kosong -> MD02', '{ok:false, MD02}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE', '[]'::JSONB, NULL, NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(40, 'Create catatan 501 karakter -> MD02', '{ok:false, MD02}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)),
    repeat('x', 501), NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(41, 'Create idempotency_key NULL -> MD02', '{ok:false, MD02}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)),
    NULL, NULL, NULL), 'MD02');

-- Toko->Gudang: Beras 3 dari Toko (batch f1 tertua di Toko).
INSERT INTO _st_values (key, value)
SELECT 'create3_result', r::TEXT
FROM (SELECT public.stock_transfer_create('STORE_TO_WAREHOUSE',
  jsonb_build_array(jsonb_build_object(
    'product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 3)),
  'Balik ke gudang', NULL,
  (SELECT value::UUID FROM _st_values WHERE key = 'key_c3')) AS r) x;
INSERT INTO _st_docs (label, transfer_id, doc_number)
SELECT 'c3', (value::JSONB #>> '{data,transfer_id}')::UUID, value::JSONB #>> '{data,doc_number}'
FROM _st_values WHERE key = 'create3_result';

SELECT pg_temp.catat(42, 'Pemindahan Toko->Gudang sukses',
  'ok=true; f1 STORE=7 WH=3; arah STORE_TO_WAREHOUSE',
  format('ok=%s arah=%s f1ST=%s f1WH=%s',
    (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'create3_result'),
    (SELECT value::JSONB #>> '{data,direction}' FROM _st_values WHERE key = 'create3_result'),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE')),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE'))),
  (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'create3_result') = 'true'
  AND (SELECT value::JSONB #>> '{data,direction}' FROM _st_values WHERE key = 'create3_result') = 'STORE_TO_WAREHOUSE'
  AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE')) = 7
  AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 3);

-- Produk nonaktif boleh dipindah.
INSERT INTO _st_values (key, value)
SELECT 'vakum_result', r::TEXT
FROM (SELECT public.stock_transfer_create('WAREHOUSE_TO_STORE',
  jsonb_build_array(jsonb_build_object(
    'product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_vakum'), 'quantity', 1)),
  NULL, NULL,
  (SELECT value::UUID FROM _st_values WHERE key = 'key_vakum')) AS r) x;
INSERT INTO _st_docs (label, transfer_id, doc_number)
SELECT 'vakum', (value::JSONB #>> '{data,transfer_id}')::UUID, value::JSONB #>> '{data,doc_number}'
FROM _st_values WHERE key = 'vakum_result';

SELECT pg_temp.catat(43, 'Produk nonaktif boleh dipindah',
  'ok=true; v1 WH=1 STORE=1',
  format('ok=%s vWH=%s vST=%s',
    (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'vakum_result'),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_v1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_v1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE'))),
  (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'vakum_result') = 'true'
  AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_v1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 1
  AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_v1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE')) = 1);

-- Fixture permintaan PENDING dibuat langsung (RPC permintaan adalah LANGKAH B).
RESET ROLE;
WITH ins AS (
  INSERT INTO public.stock_transfer_requests (request_number, requested_by, note, status)
  VALUES ((SELECT value FROM _st_values WHERE key = 'prefix') || '-REQ1',
    (SELECT user_id FROM _st_fixture WHERE role_code = 'CASHIER'), 'Minta dari kasir', 'PENDING')
  RETURNING id
)
INSERT INTO _st_values (key, value)
SELECT 'req1', id::TEXT FROM ins;
INSERT INTO _st_values (key, value) VALUES
  ('req_number', (SELECT value FROM _st_values WHERE key = 'prefix') || '-REQ1');
INSERT INTO public.stock_transfer_request_items (request_id, product_id, quantity)
VALUES ((SELECT value::UUID FROM _st_values WHERE key = 'req1'),
  (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 1);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _st_fixture WHERE role_code = 'ADMIN'))::TEXT, true);

SELECT pg_temp.catat_rpc(44, 'Create terkait permintaan arah selain WAREHOUSE_TO_STORE -> MD02', '{ok:false, MD02}',
  public.stock_transfer_create('STORE_TO_WAREHOUSE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)),
    NULL, (SELECT value::UUID FROM _st_values WHERE key = 'req1'), gen_random_uuid()), 'MD02');

INSERT INTO _st_values (key, value)
SELECT 'req_ok_result', r::TEXT
FROM (SELECT public.stock_transfer_create('WAREHOUSE_TO_STORE',
  jsonb_build_array(jsonb_build_object(
    'product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)),
  NULL, (SELECT value::UUID FROM _st_values WHERE key = 'req1'),
  (SELECT value::UUID FROM _st_values WHERE key = 'key_req_ok')) AS r) x;
INSERT INTO _st_docs (label, transfer_id, doc_number)
SELECT 'req_ok', (value::JSONB #>> '{data,transfer_id}')::UUID, value::JSONB #>> '{data,doc_number}'
FROM _st_values WHERE key = 'req_ok_result';

SELECT pg_temp.catat(45, 'Create dengan p_request_id menyetujui permintaan',
  'ok=true; permintaan APPROVED; transfer_id terisi',
  format('ok=%s status=%s decided_by=%s transfer=%s',
    (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'req_ok_result'),
    (SELECT status FROM public.stock_transfer_requests WHERE id = (SELECT value::UUID FROM _st_values WHERE key = 'req1')),
    (SELECT decided_by FROM public.stock_transfer_requests WHERE id = (SELECT value::UUID FROM _st_values WHERE key = 'req1')),
    (SELECT transfer_id FROM public.stock_transfer_requests WHERE id = (SELECT value::UUID FROM _st_values WHERE key = 'req1'))),
  (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'req_ok_result') = 'true'
  AND (SELECT status FROM public.stock_transfer_requests WHERE id = (SELECT value::UUID FROM _st_values WHERE key = 'req1')) = 'APPROVED'
  AND (SELECT decided_by FROM public.stock_transfer_requests WHERE id = (SELECT value::UUID FROM _st_values WHERE key = 'req1'))
      = (SELECT user_id FROM _st_fixture WHERE role_code = 'ADMIN')
  AND (SELECT decided_at FROM public.stock_transfer_requests WHERE id = (SELECT value::UUID FROM _st_values WHERE key = 'req1')) IS NOT NULL
  AND (SELECT transfer_id FROM public.stock_transfer_requests WHERE id = (SELECT value::UUID FROM _st_values WHERE key = 'req1'))
      = (SELECT transfer_id FROM _st_docs WHERE label = 'req_ok')
  AND (SELECT request_id FROM public.stock_transfers WHERE id = (SELECT transfer_id FROM _st_docs WHERE label = 'req_ok'))
      = (SELECT value::UUID FROM _st_values WHERE key = 'req1'));

SELECT pg_temp.catat_rpc(46, 'Permintaan yang sama tidak bisa dipakai dua kali -> MD02', '{ok:false, MD02}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)),
    NULL, (SELECT value::UUID FROM _st_values WHERE key = 'req1'), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(47, 'Permintaan tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)),
    NULL, gen_random_uuid(), gen_random_uuid()), 'MD03');

-- Daftar: total dibandingkan sebagai selisih baseline (tahan data lama).
SELECT pg_temp.catat(48, 'Daftar total = baseline + lima dokumen fixture',
  'total-base=5; dokumen c1 ditemukan dengan pelaksana',
  q.aktual, q.ok)
FROM (
  SELECT format('total=%s base=%s delta=%s c1_name=%s c1_items=%s',
    r #>> '{data,total}', (SELECT value FROM _st_values WHERE key = 'base_total'),
    (r #>> '{data,total}')::INT - (SELECT value::INT FROM _st_values WHERE key = 'base_total'),
    i #>> '{created_by_name}', i #>> '{item_count}') AS aktual,
    (r #>> '{data,total}')::INT - (SELECT value::INT FROM _st_values WHERE key = 'base_total') = 5
    AND i #>> '{created_by_name}' = (SELECT full_name FROM public.profiles
      WHERE user_id = (SELECT user_id FROM _st_fixture WHERE role_code = 'ADMIN'))
    AND (i #>> '{item_count}')::INT = 1 AS ok
  FROM (SELECT public.stock_transfer_list(50, 0) AS r) x,
  LATERAL (SELECT e FROM jsonb_array_elements(x.r #> '{data,items}') e
    WHERE e->>'doc_number' = (SELECT doc_number FROM _st_docs WHERE label = 'c1') LIMIT 1) q(i)
) q;

SELECT pg_temp.catat(49, 'Daftar memuat request_number pada dokumen persetujuan',
  'request_number fixture ditemukan',
  format('req_no=%s', i #>> '{request_number}'),
  i #>> '{request_number}' = (SELECT value FROM _st_values WHERE key = 'req_number'))
FROM (SELECT public.stock_transfer_list(50, 0) AS r) x,
  LATERAL (SELECT e FROM jsonb_array_elements(x.r #> '{data,items}') e
    WHERE e->>'doc_number' = (SELECT doc_number FROM _st_docs WHERE label = 'req_ok') LIMIT 1) q(i);

SELECT pg_temp.catat(50, 'Paginasi daftar konsisten',
  'items=2; total=baseline+5; offset=2 items=2',
  format('p1=%s total=%s p2=%s',
    jsonb_array_length(a #> '{data,items}'), a #>> '{data,total}',
    jsonb_array_length(b #> '{data,items}')),
  jsonb_array_length(a #> '{data,items}') = 2
  AND (a #>> '{data,total}')::INT - (SELECT value::INT FROM _st_values WHERE key = 'base_total') = 5
  AND jsonb_array_length(b #> '{data,items}') = 2)
FROM (SELECT public.stock_transfer_list(2, 0) AS a, public.stock_transfer_list(2, 2) AS b) x;

SELECT pg_temp.catat_rpc(51, 'Daftar limit 0 -> MD02', '{ok:false, MD02}',
  public.stock_transfer_list(0, 0), 'MD02');
SELECT pg_temp.catat_rpc(52, 'Daftar offset negatif -> MD02', '{ok:false, MD02}',
  public.stock_transfer_list(50, -1), 'MD02');

-- Detail dokumen.
SELECT pg_temp.catat(53, 'Detail dokumen c1 lengkap dengan alokasi batch',
  'arah/lokasi/item/alokasi f1 benar',
  q.aktual, q.ok)
FROM (
  SELECT format('doc=%s dir=%s from=%s to=%s alloc0=%s/%s',
    r #>> '{data,doc_number}', r #>> '{data,direction}',
    r #>> '{data,from_location_code}', r #>> '{data,to_location_code}',
    r #>> '{data,items,0,allocations,0,batch_code}', r #>> '{data,items,0,allocations,0,unit_cost}') AS aktual,
    r->>'ok' = 'true'
    AND r #>> '{data,doc_number}' = (SELECT doc_number FROM _st_docs WHERE label = 'c1')
    AND r #>> '{data,direction}' = 'WAREHOUSE_TO_STORE'
    AND r #>> '{data,from_location_code}' = 'WAREHOUSE'
    AND r #>> '{data,to_location_code}' = 'STORE'
    AND (r #>> '{data,items,0,quantity}')::NUMERIC = 12
    AND EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items,0,allocations}') a
      WHERE a->>'batch_id' = (SELECT value FROM _st_values WHERE key = 'b_f1')
        AND (a->>'quantity')::NUMERIC = 10 AND (a->>'unit_cost')::BIGINT = 10000) AS ok
  FROM (SELECT public.stock_transfer_get((SELECT transfer_id FROM _st_docs WHERE label = 'c1')) AS r) x
) q;

SELECT pg_temp.catat_rpc(54, 'Detail pemindahan tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.stock_transfer_get(gen_random_uuid()), 'MD03');
SELECT pg_temp.catat_rpc(55, 'Detail transfer_id NULL -> MD02', '{ok:false, MD02}',
  public.stock_transfer_get(NULL::UUID), 'MD02');

-- Nilai persediaan fixture tetap (pemindahan bukan pembelian baru).
SELECT pg_temp.catat(56, 'Nilai persediaan fixture tidak berubah oleh pemindahan',
  'nilai sesudah = nilai sebelum',
  format('before=%s after=%s',
    (SELECT value FROM _st_values WHERE key = 'value_before'),
    (SELECT COALESCE(SUM(bal.quantity * b.unit_cost), 0)
      FROM public.inventory_batch_balances bal
      JOIN public.inventory_batches b ON b.id = bal.batch_id
      WHERE b.product_id IN (
        (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'),
        (SELECT value::UUID FROM _st_values WHERE key = 'p_kecap'),
        (SELECT value::UUID FROM _st_values WHERE key = 'p_telur'),
        (SELECT value::UUID FROM _st_values WHERE key = 'p_vakum')))),
  (SELECT COALESCE(SUM(bal.quantity * b.unit_cost), 0)
    FROM public.inventory_batch_balances bal
    JOIN public.inventory_batches b ON b.id = bal.batch_id
    WHERE b.product_id IN (
      (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _st_values WHERE key = 'p_kecap'),
      (SELECT value::UUID FROM _st_values WHERE key = 'p_telur'),
      (SELECT value::UUID FROM _st_values WHERE key = 'p_vakum')))
  = (SELECT value::NUMERIC FROM _st_values WHERE key = 'value_before'));

-- Semua nomor dokumen fixture unik dan berformat TRF-<period>-NNN.
SELECT pg_temp.catat(57, 'Semua nomor dokumen fixture unik berformat TRF',
  '5 unik; semua cocok ^TRF-<period>-[0-9]{3,}$',
  format('n=%s unik=%s cocok=%s', count(*), count(DISTINCT doc_number),
    count(*) FILTER (WHERE doc_number ~ ('^TRF-' || (SELECT value FROM _st_values WHERE key = 'period') || '-[0-9]{3,}$'))),
  count(*) = 5 AND count(DISTINCT doc_number) = 5
  AND count(*) FILTER (WHERE doc_number ~ ('^TRF-' || (SELECT value FROM _st_values WHERE key = 'period') || '-[0-9]{3,}$')) = 5)
FROM _st_docs;

-- Otorisasi: CASHIER.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _st_fixture WHERE role_code = 'CASHIER'))::TEXT, true);
SELECT pg_temp.catat_rpc(58, 'CASHIER preview ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_transfer_preview('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1))), 'AUTH2');
SELECT pg_temp.catat_rpc(59, 'CASHIER create ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)),
    NULL, NULL, gen_random_uuid()), 'AUTH2');
SELECT pg_temp.catat_rpc(60, 'CASHIER daftar ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_transfer_list(50, 0), 'AUTH2');
SELECT pg_temp.catat_rpc(61, 'CASHIER detail ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_transfer_get((SELECT transfer_id FROM _st_docs WHERE label = 'c1')), 'AUTH2');

-- Kasir tidak dapat SELECT langsung tabel dokumen apa pun.
SELECT pg_temp.catat(62, 'CASHIER SELECT langsung tabel dokumen = 0 baris',
  'kelima tabel dokumen 0 baris',
  q.aktual, q.ok)
FROM (
  SELECT format('%s/%s/%s/%s/%s',
    (SELECT count(*) FROM public.stock_transfers),
    (SELECT count(*) FROM public.stock_transfer_items),
    (SELECT count(*) FROM public.stock_transfer_allocations),
    (SELECT count(*) FROM public.stock_transfer_requests),
    (SELECT count(*) FROM public.stock_transfer_request_items)) AS aktual,
    (SELECT count(*) FROM public.stock_transfers) = 0
    AND (SELECT count(*) FROM public.stock_transfer_items) = 0
    AND (SELECT count(*) FROM public.stock_transfer_allocations) = 0
    AND (SELECT count(*) FROM public.stock_transfer_requests) = 0
    AND (SELECT count(*) FROM public.stock_transfer_request_items) = 0 AS ok
) q;

DO $counter_direct$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    PERFORM count(*) FROM public.stock_document_counters;
  EXCEPTION WHEN insufficient_privilege THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(63, 'CASHIER SELECT langsung counters ditolak privilege', '42501', v_blocked, v_blocked);
END;
$counter_direct$;

-- Otorisasi: OWNER hanya baca (list/get boleh; preview/create tidak).
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _st_fixture WHERE role_code = 'OWNER'))::TEXT, true);
SELECT pg_temp.catat_rpc(64, 'OWNER preview ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_transfer_preview('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1))), 'AUTH2');
SELECT pg_temp.catat_rpc(65, 'OWNER create ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)),
    NULL, NULL, gen_random_uuid()), 'AUTH2');
SELECT pg_temp.catat(66, 'OWNER daftar boleh',
  'ok=true',
  (SELECT public.stock_transfer_list(1, 0) ->> 'ok'),
  (SELECT public.stock_transfer_list(1, 0) ->> 'ok') = 'true');
SELECT pg_temp.catat(67, 'OWNER detail boleh',
  'ok=true',
  (SELECT public.stock_transfer_get((SELECT transfer_id FROM _st_docs WHERE label = 'c1')) ->> 'ok'),
  (SELECT public.stock_transfer_get((SELECT transfer_id FROM _st_docs WHERE label = 'c1')) ->> 'ok') = 'true');

-- Tanpa login: keempat RPC AUTH1.
SELECT set_config('request.jwt.claims', '', true);
SELECT pg_temp.catat_rpc(68, 'Tanpa login preview -> AUTH1', '{ok:false, AUTH1}',
  public.stock_transfer_preview('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1))), 'AUTH1');
SELECT pg_temp.catat_rpc(69, 'Tanpa login create -> AUTH1', '{ok:false, AUTH1}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)),
    NULL, NULL, gen_random_uuid()), 'AUTH1');
SELECT pg_temp.catat_rpc(70, 'Tanpa login daftar -> AUTH1', '{ok:false, AUTH1}',
  public.stock_transfer_list(50, 0), 'AUTH1');
SELECT pg_temp.catat_rpc(71, 'Tanpa login detail -> AUTH1', '{ok:false, AUTH1}',
  public.stock_transfer_get((SELECT transfer_id FROM _st_docs WHERE label = 'c1')), 'AUTH1');

-- Append-only (sebagai postgres; trigger harus menolak).
RESET ROLE;
DO $guard1$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.stock_transfers SET note = 'x'
    WHERE id = (SELECT transfer_id FROM _st_docs WHERE label = 'c1');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(72, 'UPDATE stock_transfers ditolak', 'append-only', v_blocked, v_blocked);
END;
$guard1$;
DO $guard2$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    DELETE FROM public.stock_transfer_allocations
    WHERE transfer_item_id IN (
      SELECT id FROM public.stock_transfer_items
      WHERE transfer_id = (SELECT transfer_id FROM _st_docs WHERE label = 'c1'));
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(73, 'DELETE stock_transfer_allocations ditolak', 'append-only', v_blocked, v_blocked);
END;
$guard2$;
DO $guard3$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.stock_transfer_items SET quantity = 99
    WHERE transfer_id = (SELECT transfer_id FROM _st_docs WHERE label = 'c1');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(74, 'UPDATE stock_transfer_items ditolak', 'append-only', v_blocked, v_blocked);
END;
$guard3$;
DO $guard4$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.stock_transfer_requests SET status = 'REJECTED', decision_reason = 'ubah pikiran'
    WHERE id = (SELECT value::UUID FROM _st_values WHERE key = 'req1');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(75, 'Status final permintaan tidak dapat diubah', 'guard', v_blocked, v_blocked);
END;
$guard4$;
DO $guard5$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    DELETE FROM public.stock_transfer_request_items
    WHERE request_id = (SELECT value::UUID FROM _st_values WHERE key = 'req1');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(76, 'DELETE stock_transfer_request_items ditolak', 'append-only', v_blocked, v_blocked);
END;
$guard5$;

-- ===========================================================================
-- LANGKAH B: RPC permintaan kasir.
-- Baseline counts direkam sebelum permintaan B dibuat; semua perbandingan
-- sesudahnya adalah selisih terhadap baseline (tahan data lama).
-- ===========================================================================

INSERT INTO _st_values (key, value) VALUES
  ('kb1', gen_random_uuid()::TEXT),
  ('kb2', gen_random_uuid()::TEXT),
  ('kc2', gen_random_uuid()::TEXT),
  ('kb3', gen_random_uuid()::TEXT),
  ('kb4', gen_random_uuid()::TEXT);

-- Kasir kedua untuk uji visibilitas daftar (dibuat langsung sebagai postgres).
DO $cashier2$
DECLARE
  v_uid UUID := gen_random_uuid();
  v_role_id UUID;
BEGIN
  SELECT id INTO v_role_id FROM public.roles WHERE code = 'CASHIER';
  INSERT INTO auth.users (id, email, created_at, updated_at)
  VALUES (v_uid, 'stv-cashier2-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
  INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
  VALUES (v_uid, v_role_id, 'CASHIER', 'Tahap 5b CASHIER2', true);
  INSERT INTO _st_values (key, value) VALUES ('cashier2', v_uid::TEXT);
END;
$cashier2$;

-- Signature/ACL tiga RPC LANGKAH B.
SELECT pg_temp.catat(77, 'Signature/ACL tiga RPC permintaan LANGKAH B',
  '3 RPC authenticated; tanpa anon/service_role',
  q.aktual, q.ok)
FROM (
  SELECT format('rpc=%s', count(*)) AS aktual,
    count(*) = 3 AS ok
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND p.proname IN ('stock_transfer_request_create', 'stock_transfer_request_list', 'stock_transfer_request_reject')
    AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
    AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
    AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
    AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')
) q
CROSS JOIN (SELECT 1 AS dummy) d
WHERE EXISTS (SELECT 1 FROM pg_proc p2 JOIN pg_namespace n2 ON n2.oid = p2.pronamespace
  WHERE n2.nspname = 'public' AND p2.proname = 'stock_transfer_request_create');

-- Baseline counts ADMIN dan CASHIER1 sebelum permintaan B dibuat.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _st_fixture WHERE role_code = 'ADMIN'))::TEXT, true);
INSERT INTO _st_values (key, value)
SELECT v.k, v.v
FROM (SELECT public.stock_transfer_request_list('ALL', 1, 0) AS r) x
CROSS JOIN LATERAL (VALUES
  ('base_admin_all', x.r #>> '{data,counts,all}'),
  ('base_admin_pending', x.r #>> '{data,counts,pending}'),
  ('base_admin_approved', x.r #>> '{data,counts,approved}'),
  ('base_admin_rejected', x.r #>> '{data,counts,rejected}')
) v(k, v);

SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _st_fixture WHERE role_code = 'CASHIER'))::TEXT, true);
INSERT INTO _st_values (key, value)
SELECT v.k, v.v
FROM (SELECT public.stock_transfer_request_list('ALL', 1, 0) AS r) x
CROSS JOIN LATERAL (VALUES
  ('base_c1_all', x.r #>> '{data,counts,all}'),
  ('base_c1_pending', x.r #>> '{data,counts,pending}'),
  ('base_c1_approved', x.r #>> '{data,counts,approved}'),
  ('base_c1_rejected', x.r #>> '{data,counts,rejected}')
) v(k, v);

-- Kasir1 membuat permintaan pertama.
INSERT INTO _st_values (key, value)
SELECT 'b1_result', r::TEXT
FROM (SELECT public.stock_transfer_request_create(jsonb_build_array(
  jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 2),
  jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_telur'), 'quantity', 1)
), 'Minta ke toko', (SELECT value::UUID FROM _st_values WHERE key = 'kb1')) AS r) x;

SELECT pg_temp.catat(78, 'Kasir membuat permintaan PENDING bernomor REQ',
  'ok=true; REQ-<period>-NNN; status PENDING; 2 item',
  format('ok=%s nomor=%s status=%s items=%s',
    (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'b1_result'),
    (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result'),
    (SELECT value::JSONB #>> '{data,status}' FROM _st_values WHERE key = 'b1_result'),
    (SELECT value::JSONB #>> '{data,item_count}' FROM _st_values WHERE key = 'b1_result')),
  (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'b1_result') = 'true'
  AND (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result')
      ~ ('^REQ-' || (SELECT value FROM _st_values WHERE key = 'period') || '-[0-9]{3,}$')
  AND (SELECT value::JSONB #>> '{data,status}' FROM _st_values WHERE key = 'b1_result') = 'PENDING'
  AND (SELECT value::JSONB #>> '{data,item_count}' FROM _st_values WHERE key = 'b1_result') = '2');

-- Kasir1 membuat permintaan kedua: nomor REQ berurutan.
INSERT INTO _st_values (key, value)
SELECT 'b2_result', r::TEXT
FROM (SELECT public.stock_transfer_request_create(jsonb_build_array(
  jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_kecap'), 'quantity', 1)
), NULL, (SELECT value::UUID FROM _st_values WHERE key = 'kb2')) AS r) x;

SELECT pg_temp.catat(79, 'Nomor REQ kedua berurutan satu setelah pertama',
  'suffix(b2) = suffix(b1) + 1',
  format('b1=%s b2=%s',
    (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result'),
    (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b2_result')),
  (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'b2_result') = 'true'
  AND split_part((SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b2_result'), '-', 3)::INT
    = split_part((SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result'), '-', 3)::INT + 1);

-- Pembuatan permintaan tidak mengubah stok.
SELECT pg_temp.catat(80, 'Pembuatan permintaan tidak mengubah stok',
  'saldo f1 WH tetap 2; dokumen transfer tetap baseline+5',
  format('f1WH=%s delta_doc=%s',
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')),
    (SELECT count(*) FROM public.stock_transfers) - (SELECT value::INT FROM _st_values WHERE key = 'base_total')),
  (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 2
  AND (SELECT count(*) FROM public.stock_transfers) - (SELECT value::INT FROM _st_values WHERE key = 'base_total') = 5);

-- Replay idempotensi pembuatan permintaan.
WITH r AS (
  SELECT public.stock_transfer_request_create(jsonb_build_array(
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 2),
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_telur'), 'quantity', 1)
  ), 'Minta ke toko', (SELECT value::UUID FROM _st_values WHERE key = 'kb1')) AS j
)
SELECT pg_temp.catat(81, 'Replay pembuatan permintaan mengembalikan hasil sama',
  'request_id dan request_number sama',
  format('same_id=%s same_no=%s',
    (r.j #>> '{data,request_id}') = (SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b1_result'),
    (r.j #>> '{data,request_number}') = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result')),
  (r.j #>> '{data,request_id}') = (SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b1_result')
  AND (r.j #>> '{data,request_number}') = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result'))
FROM r;

SELECT pg_temp.catat_rpc(82, 'Key sama payload beda pada pembuatan permintaan -> IDE01', '{ok:false, IDE01}',
  public.stock_transfer_request_create(jsonb_build_array(
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 3)
  ), 'Minta ke toko', (SELECT value::UUID FROM _st_values WHERE key = 'kb1')), 'IDE01');

-- ADMIN dan OWNER tidak boleh membuat permintaan.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _st_fixture WHERE role_code = 'ADMIN'))::TEXT, true);
SELECT pg_temp.catat_rpc(83, 'ADMIN membuat permintaan ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_transfer_request_create(jsonb_build_array(
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)
  ), NULL, gen_random_uuid()), 'AUTH2');
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _st_fixture WHERE role_code = 'OWNER'))::TEXT, true);
SELECT pg_temp.catat_rpc(84, 'OWNER membuat permintaan ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_transfer_request_create(jsonb_build_array(
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)
  ), NULL, gen_random_uuid()), 'AUTH2');

-- Item buruk ditolak (sebagai CASHIER1).
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _st_fixture WHERE role_code = 'CASHIER'))::TEXT, true);
SELECT pg_temp.catat_rpc(85, 'Permintaan items kosong -> MD02', '{ok:false, MD02}',
  public.stock_transfer_request_create('[]'::JSONB, NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(86, 'Permintaan >50 item -> MD02', '{ok:false, MD02}',
  public.stock_transfer_request_create((
    SELECT jsonb_agg(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1))
    FROM generate_series(1, 51)
  ), NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(87, 'Permintaan produk ganda -> MD02', '{ok:false, MD02}',
  public.stock_transfer_request_create(jsonb_build_array(
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1),
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)
  ), NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(88, 'Permintaan kuantitas 0 -> MD02', '{ok:false, MD02}',
  public.stock_transfer_request_create(jsonb_build_array(
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 0)
  ), NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(89, 'Permintaan kuantitas 4 desimal -> MD02', '{ok:false, MD02}',
  public.stock_transfer_request_create(jsonb_build_array(
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1.2345)
  ), NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(90, 'Permintaan pecahan pada satuan bulat -> MD02', '{ok:false, MD02}',
  public.stock_transfer_request_create(jsonb_build_array(
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_telur'), 'quantity', 1.5)
  ), NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(91, 'Permintaan produk nonaktif -> MD02', '{ok:false, MD02}',
  public.stock_transfer_request_create(jsonb_build_array(
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_vakum'), 'quantity', 1)
  ), NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(92, 'Permintaan produk tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.stock_transfer_request_create(jsonb_build_array(
    jsonb_build_object('product_id', gen_random_uuid(), 'quantity', 1)
  ), NULL, gen_random_uuid()), 'MD03');
SELECT pg_temp.catat_rpc(93, 'Permintaan catatan 501 karakter -> MD02', '{ok:false, MD02}',
  public.stock_transfer_request_create(jsonb_build_array(
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)
  ), repeat('x', 501), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(94, 'Permintaan idempotency_key NULL -> MD02', '{ok:false, MD02}',
  public.stock_transfer_request_create(jsonb_build_array(
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)
  ), NULL, NULL), 'MD02');

-- Daftar sebagai CASHIER1: hanya miliknya; counts sebagai selisih baseline.
SELECT pg_temp.catat(95, 'Daftar kasir hanya miliknya dengan counts selisih baseline',
  'memuat b1,b2,req1 LANGKAH A; counts all+2 pending+2',
  format('ada_b1=%s ada_b2=%s ada_reqA=%s counts=%s/%s/%s/%s',
    EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b2_result')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value FROM _st_values WHERE key = 'req_number')),
    r #>> '{data,counts,all}', r #>> '{data,counts,pending}',
    r #>> '{data,counts,approved}', r #>> '{data,counts,rejected}'),
  EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result'))
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b2_result'))
  AND (r #>> '{data,counts,all}')::INT - (SELECT value::INT FROM _st_values WHERE key = 'base_c1_all') = 2
  AND (r #>> '{data,counts,pending}')::INT - (SELECT value::INT FROM _st_values WHERE key = 'base_c1_pending') = 2
  AND (r #>> '{data,counts,approved}')::INT = (SELECT value::INT FROM _st_values WHERE key = 'base_c1_approved')
  AND (r #>> '{data,counts,rejected}')::INT = (SELECT value::INT FROM _st_values WHERE key = 'base_c1_rejected'))
FROM (SELECT public.stock_transfer_request_list('ALL', 200, 0) AS r) x;

-- Item daftar memuat nama produk dan kode satuan.
SELECT pg_temp.catat(96, 'Item daftar memuat nama produk dan kode satuan',
  'item Beras pada b1 berunit_code terisi',
  format('nama=%s unit=%s',
    (SELECT i #>> '{items,0,product_name}' FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result')),
    (SELECT i #>> '{items,0,unit_code}' FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result'))),
  EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
    WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result')
      AND i #>> '{items,0,unit_code}' IS NOT NULL AND i #>> '{items,0,product_name}' IS NOT NULL))
FROM (SELECT public.stock_transfer_request_list('ALL', 200, 0) AS r) x;

-- Kasir2 membuat permintaan sendiri lalu hanya melihat miliknya.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT value::UUID FROM _st_values WHERE key = 'cashier2'))::TEXT, true);
INSERT INTO _st_values (key, value)
SELECT 'c2_result', r::TEXT
FROM (SELECT public.stock_transfer_request_create(jsonb_build_array(
  jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)
), 'Milik kasir dua', (SELECT value::UUID FROM _st_values WHERE key = 'kc2')) AS r) x;

SELECT pg_temp.catat(97, 'Kasir kedua hanya melihat permintaannya sendiri',
  'ada miliknya; tidak ada b1/b2 kasir pertama',
  format('ok=%s ada_sendiri=%s ada_b1=%s',
    (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'c2_result'),
    EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'c2_result')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result'))),
  (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'c2_result') = 'true'
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'c2_result'))
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result')))
FROM (SELECT public.stock_transfer_request_list('ALL', 200, 0) AS r) x;

SET LOCAL ROLE authenticated;
SELECT pg_temp.catat(98, 'Kasir kedua SELECT langsung tabel permintaan/transfer = 0',
  'kedua tabel 0 baris untuk kasir kedua',
  format('%s/%s',
    (SELECT count(*) FROM public.stock_transfer_requests),
    (SELECT count(*) FROM public.stock_transfers)),
  (SELECT count(*) FROM public.stock_transfer_requests) = 0
  AND (SELECT count(*) FROM public.stock_transfers) = 0);

-- ADMIN melihat semua dan filter status berfungsi.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _st_fixture WHERE role_code = 'ADMIN'))::TEXT, true);

SELECT pg_temp.catat(99, 'ADMIN melihat semua permintaan fixture',
  'b1, b2, kasir2, dan req1 LANGKAH A terlihat',
  format('b1=%s b2=%s c2=%s reqA=%s',
    EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b2_result')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'c2_result')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value FROM _st_values WHERE key = 'req_number'))),
  EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result'))
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'c2_result')))
FROM (SELECT public.stock_transfer_request_list('ALL', 200, 0) AS r) x;

SELECT pg_temp.catat(100, 'Filter PENDING hanya permintaan pending fixture',
  'b1 terlihat; req1 APPROVED tidak terlihat pada filter PENDING',
  format('b1=%s reqA=%s',
    EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value FROM _st_values WHERE key = 'req_number'))),
  EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result'))
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value FROM _st_values WHERE key = 'req_number')))
FROM (SELECT public.stock_transfer_request_list('PENDING', 200, 0) AS r) x;

SELECT pg_temp.catat(101, 'Filter APPROVED hanya permintaan approved fixture',
  'req1 terlihat; b1 tidak terlihat pada filter APPROVED',
  format('reqA=%s b1=%s',
    EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value FROM _st_values WHERE key = 'req_number')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result'))),
  EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value FROM _st_values WHERE key = 'req_number'))
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'request_number' = (SELECT value::JSONB #>> '{data,request_number}' FROM _st_values WHERE key = 'b1_result')))
FROM (SELECT public.stock_transfer_request_list('APPROVED', 200, 0) AS r) x;

SELECT pg_temp.catat_rpc(102, 'Daftar status tidak dikenal -> MD02', '{ok:false, MD02}',
  public.stock_transfer_request_list('BROKEN', 50, 0), 'MD02');

-- Penolakan: hanya ADMIN, alasan cukup, satu kali.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _st_fixture WHERE role_code = 'CASHIER'))::TEXT, true);
SELECT pg_temp.catat_rpc(103, 'Kasir menolak permintaan ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_transfer_request_reject(
    (SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b2_result')::UUID,
    'alasan kasir'), 'AUTH2');
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _st_fixture WHERE role_code = 'OWNER'))::TEXT, true);
SELECT pg_temp.catat_rpc(104, 'OWNER menolak permintaan ditolak AUTH2', '{ok:false, AUTH2}',
  public.stock_transfer_request_reject(
    (SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b2_result')::UUID,
    'alasan owner'), 'AUTH2');

SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _st_fixture WHERE role_code = 'ADMIN'))::TEXT, true);
SELECT pg_temp.catat_rpc(105, 'Tolak dengan alasan pendek -> MD02', '{ok:false, MD02}',
  public.stock_transfer_request_reject(
    (SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b2_result')::UUID,
    'ab'), 'MD02');
SELECT pg_temp.catat_rpc(106, 'Tolak permintaan tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.stock_transfer_request_reject(gen_random_uuid(), 'alasan cukup panjang'), 'MD03');

SELECT public.stock_transfer_request_reject(
  (SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b2_result')::UUID,
  'stok gudang kosong') AS tolak_b2;

SELECT pg_temp.catat(107, 'ADMIN menolak permintaan menjadi REJECTED',
  'status REJECTED; decided_by admin; alasan tersimpan; stok tidak berubah',
  format('status=%s by=%s reason=%s f1WH=%s',
    (SELECT status FROM public.stock_transfer_requests
      WHERE id = ((SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b2_result')::UUID)),
    (SELECT decided_by FROM public.stock_transfer_requests
      WHERE id = ((SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b2_result')::UUID)),
    (SELECT decision_reason FROM public.stock_transfer_requests
      WHERE id = ((SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b2_result')::UUID)),
    (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE'))),
  (SELECT status FROM public.stock_transfer_requests
      WHERE id = ((SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b2_result')::UUID)) = 'REJECTED'
  AND (SELECT decided_by FROM public.stock_transfer_requests
      WHERE id = ((SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b2_result')::UUID))
      = (SELECT user_id FROM _st_fixture WHERE role_code = 'ADMIN')
  AND (SELECT decided_at FROM public.stock_transfer_requests
      WHERE id = ((SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b2_result')::UUID)) IS NOT NULL
  AND (SELECT decision_reason FROM public.stock_transfer_requests
      WHERE id = ((SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b2_result')::UUID)) = 'stok gudang kosong'
  AND (SELECT bal.quantity FROM public.inventory_batch_balances bal
      WHERE bal.batch_id = (SELECT value::UUID FROM _st_values WHERE key = 'b_f1')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 2);

SELECT pg_temp.catat_rpc(108, 'Menolak dua kali -> MD02', '{ok:false, MD02}',
  public.stock_transfer_request_reject(
    (SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b2_result')::UUID,
    'alasan cukup panjang'), 'MD02');

-- Alur setujui lewat stock_transfer_create(p_request_id).
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _st_fixture WHERE role_code = 'CASHIER'))::TEXT, true);
INSERT INTO _st_values (key, value)
SELECT 'b3_result', r::TEXT
FROM (SELECT public.stock_transfer_request_create(jsonb_build_array(
  jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)
), NULL, (SELECT value::UUID FROM _st_values WHERE key = 'kb3')) AS r) x;
INSERT INTO _st_values (key, value)
SELECT 'b4_result', r::TEXT
FROM (SELECT public.stock_transfer_request_create(jsonb_build_array(
  jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)
), NULL, (SELECT value::UUID FROM _st_values WHERE key = 'kb4')) AS r) x;

SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _st_fixture WHERE role_code = 'ADMIN'))::TEXT, true);
INSERT INTO _st_values (key, value)
SELECT 'b_approve_result', r::TEXT
FROM (SELECT public.stock_transfer_create('WAREHOUSE_TO_STORE',
  jsonb_build_array(jsonb_build_object(
    'product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)),
  NULL,
  (SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b3_result')::UUID,
  gen_random_uuid()) AS r) x;
INSERT INTO _st_docs (label, transfer_id, doc_number)
SELECT 'b_approve', (value::JSONB #>> '{data,transfer_id}')::UUID, value::JSONB #>> '{data,doc_number}'
FROM _st_values WHERE key = 'b_approve_result';

SELECT pg_temp.catat(109, 'Persetujuan lewat p_request_id: APPROVED + transfer_id',
  'ok=true; status APPROVED; transfer_id = dokumen baru',
  format('ok=%s status=%s transfer=%s doc=%s',
    (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'b_approve_result'),
    (SELECT status FROM public.stock_transfer_requests
      WHERE id = ((SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b3_result')::UUID)),
    (SELECT transfer_id FROM public.stock_transfer_requests
      WHERE id = ((SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b3_result')::UUID)),
    (SELECT doc_number FROM _st_docs WHERE label = 'b_approve')),
  (SELECT value::JSONB ->> 'ok' FROM _st_values WHERE key = 'b_approve_result') = 'true'
  AND (SELECT status FROM public.stock_transfer_requests
      WHERE id = ((SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b3_result')::UUID)) = 'APPROVED'
  AND (SELECT transfer_id FROM public.stock_transfer_requests
      WHERE id = ((SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b3_result')::UUID))
      = (SELECT transfer_id FROM _st_docs WHERE label = 'b_approve'));

SELECT pg_temp.catat_rpc(110, 'Permintaan disetujui tidak bisa dipakai ulang -> MD02', '{ok:false, MD02}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)),
    NULL,
    (SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b3_result')::UUID,
    gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(111, 'Permintaan REJECTED tidak bisa disetujui -> MD02', '{ok:false, MD02}',
  public.stock_transfer_create('WAREHOUSE_TO_STORE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)),
    NULL,
    (SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b2_result')::UUID,
    gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(112, 'Arah STORE_TO_WAREHOUSE dengan request_id -> MD02', '{ok:false, MD02}',
  public.stock_transfer_create('STORE_TO_WAREHOUSE',
    jsonb_build_array(jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)),
    NULL,
    (SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b4_result')::UUID,
    gen_random_uuid()), 'MD02');

SELECT pg_temp.catat(113, 'Percobaan arah salah tidak mengubah status permintaan b4',
  'b4 tetap PENDING',
  (SELECT status FROM public.stock_transfer_requests
    WHERE id = ((SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b4_result')::UUID)),
  (SELECT status FROM public.stock_transfer_requests
    WHERE id = ((SELECT value::JSONB #>> '{data,request_id}' FROM _st_values WHERE key = 'b4_result')::UUID)) = 'PENDING');

-- Kartu stok memuat pasangan transfer dari alur persetujuan.
SELECT pg_temp.catat(114, 'Kartu stok memuat TRANSFER_OUT/IN dokumen persetujuan',
  'OUT dan IN dengan reference STOCK_TRANSFER/<doc>',
  format('out=%s in=%s',
    (SELECT count(*) FROM public.stock_movements
      WHERE movement_type = 'TRANSFER_OUT' AND reference_type = 'STOCK_TRANSFER'
        AND reference_id = (SELECT transfer_id::TEXT FROM _st_docs WHERE label = 'b_approve')),
    (SELECT count(*) FROM public.stock_movements
      WHERE movement_type = 'TRANSFER_IN' AND reference_type = 'STOCK_TRANSFER'
        AND reference_id = (SELECT transfer_id::TEXT FROM _st_docs WHERE label = 'b_approve'))),
  (SELECT count(*) FROM public.stock_movements
      WHERE movement_type = 'TRANSFER_OUT' AND reference_type = 'STOCK_TRANSFER'
        AND reference_id = (SELECT transfer_id::TEXT FROM _st_docs WHERE label = 'b_approve')) >= 1
  AND (SELECT count(*) FROM public.stock_movements
      WHERE movement_type = 'TRANSFER_IN' AND reference_type = 'STOCK_TRANSFER'
        AND reference_id = (SELECT transfer_id::TEXT FROM _st_docs WHERE label = 'b_approve')) >= 1
  AND EXISTS (SELECT 1 FROM public.stock_card_list(
      (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), NULL, 'ALL', 200, 0) r,
    jsonb_array_elements(r #> '{data,items}') i
    WHERE i->>'movement_type' = 'TRANSFER_OUT'
      AND i->>'reference_id' = (SELECT transfer_id::TEXT FROM _st_docs WHERE label = 'b_approve')));

-- Counts ADMIN akhir sebagai selisih baseline.
SELECT pg_temp.catat(115, 'Counts ADMIN akhir sebagai selisih baseline',
  'all+5 pending+3 approved+1 rejected+1',
  format('all=%s pending=%s approved=%s rejected=%s base=%s/%s/%s/%s',
    r #>> '{data,counts,all}', r #>> '{data,counts,pending}',
    r #>> '{data,counts,approved}', r #>> '{data,counts,rejected}',
    (SELECT value FROM _st_values WHERE key = 'base_admin_all'),
    (SELECT value FROM _st_values WHERE key = 'base_admin_pending'),
    (SELECT value FROM _st_values WHERE key = 'base_admin_approved'),
    (SELECT value FROM _st_values WHERE key = 'base_admin_rejected')),
  (r #>> '{data,counts,all}')::INT - (SELECT value::INT FROM _st_values WHERE key = 'base_admin_all') = 5
  AND (r #>> '{data,counts,pending}')::INT - (SELECT value::INT FROM _st_values WHERE key = 'base_admin_pending') = 3
  AND (r #>> '{data,counts,approved}')::INT - (SELECT value::INT FROM _st_values WHERE key = 'base_admin_approved') = 1
  AND (r #>> '{data,counts,rejected}')::INT - (SELECT value::INT FROM _st_values WHERE key = 'base_admin_rejected') = 1)
FROM (SELECT public.stock_transfer_request_list('ALL', 1, 0) AS r) x;

-- Tanpa login: ketiga RPC LANGKAH B AUTH1.
SELECT set_config('request.jwt.claims', '', true);
SELECT pg_temp.catat_rpc(116, 'Tanpa login request_create -> AUTH1', '{ok:false, AUTH1}',
  public.stock_transfer_request_create(jsonb_build_array(
    jsonb_build_object('product_id', (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'), 'quantity', 1)
  ), NULL, gen_random_uuid()), 'AUTH1');
SELECT pg_temp.catat_rpc(117, 'Tanpa login request_list -> AUTH1', '{ok:false, AUTH1}',
  public.stock_transfer_request_list('ALL', 50, 0), 'AUTH1');
SELECT pg_temp.catat_rpc(118, 'Tanpa login request_reject -> AUTH1', '{ok:false, AUTH1}',
  public.stock_transfer_request_reject(gen_random_uuid(), 'alasan cukup'), 'AUTH1');

-- Nilai persediaan fixture tetap sesudah seluruh alur B.
RESET ROLE;
SELECT pg_temp.catat(119, 'Nilai persediaan tetap sesudah alur LANGKAH B',
  'nilai akhir = value_before',
  format('before=%s after=%s',
    (SELECT value FROM _st_values WHERE key = 'value_before'),
    (SELECT COALESCE(SUM(bal.quantity * b.unit_cost), 0)
      FROM public.inventory_batch_balances bal
      JOIN public.inventory_batches b ON b.id = bal.batch_id
      WHERE b.product_id IN (
        (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'),
        (SELECT value::UUID FROM _st_values WHERE key = 'p_kecap'),
        (SELECT value::UUID FROM _st_values WHERE key = 'p_telur'),
        (SELECT value::UUID FROM _st_values WHERE key = 'p_vakum')))),
  (SELECT COALESCE(SUM(bal.quantity * b.unit_cost), 0)
    FROM public.inventory_batch_balances bal
    JOIN public.inventory_batches b ON b.id = bal.batch_id
    WHERE b.product_id IN (
      (SELECT value::UUID FROM _st_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _st_values WHERE key = 'p_kecap'),
      (SELECT value::UUID FROM _st_values WHERE key = 'p_telur'),
      (SELECT value::UUID FROM _st_values WHERE key = 'p_vakum')))
  = (SELECT value::NUMERIC FROM _st_values WHERE key = 'value_before'));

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
