-- ============================================================================
-- supabase/verify/purchase_return_read_manager_verify.sql
-- Tahap 8c-2 tahap 3: baca retur supplier untuk OWNER + ADMIN
-- (migration 20261229100000_purchase_return_read_manager.sql).
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- Pakai ulang profil OWNER/ADMIN/CASHIER yang ada (JANGAN membuat OWNER baru
-- bila sudah ada); profil hanya dibuat bila database masih kosong.
--
-- Cakupan:
--   (a) ACL & definisi purchase_return_get/list tidak berubah (SECURITY
--       DEFINER, search_path, authenticated saja)
--   (b) OWNER dan ADMIN berhasil purchase_return_get & purchase_return_list
--       dengan hasil data yang sama
--   (c) kunci keluaran get/list (root, item, allocations) persis tak berubah
--   (d) OWNER ditolak AUTH2 pada preview & create (buat retur tetap ADMIN)
--   (e) kasir ditolak AUTH2 pada get, list, preview, dan create
--   (f) pesan AUTH2 pembacaan tidak menyebut "mengubah persediaan"
--   (g) data lama utuh (baseline dihitung sebelum fixture; delta +1)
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
CREATE TEMP TABLE _prm_fixture (
  label TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _prm_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _prm_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE, DELETE ON _prm_values TO authenticated;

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
CREATE OR REPLACE FUNCTION pg_temp.set_claims(p_user UUID)
RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config(
    'request.jwt.claims',
    jsonb_build_object('sub', p_user)::TEXT,
    true
  );
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp.prm_line(
  p_product UUID, p_unit UUID, p_quantity TEXT, p_unit_price BIGINT
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product, 'unit_id', p_unit, 'quantity', p_quantity,
    'unit_price', p_unit_price, 'discount_amount', 0)
$$;
CREATE OR REPLACE FUNCTION pg_temp.prm_retitem(
  p_purchase_item UUID, p_quantity TEXT
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'purchase_item_id', p_purchase_item, 'quantity', p_quantity)
$$;

-- Utilitas hitung (SECURITY DEFINER agar tahan RLS data lama).
CREATE OR REPLACE FUNCTION pg_temp.prm_count(p_table TEXT)
RETURNS INTEGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_count INTEGER;
BEGIN
  IF p_table = 'purchases' THEN
    SELECT count(*)::INT INTO v_count FROM public.purchases;
  ELSIF p_table = 'purchase_items' THEN
    SELECT count(*)::INT INTO v_count FROM public.purchase_items;
  ELSIF p_table = 'purchase_returns' THEN
    SELECT count(*)::INT INTO v_count FROM public.purchase_returns;
  ELSIF p_table = 'purchase_return_items' THEN
    SELECT count(*)::INT INTO v_count FROM public.purchase_return_items;
  ELSIF p_table = 'purchase_return_allocations' THEN
    SELECT count(*)::INT INTO v_count FROM public.purchase_return_allocations;
  ELSIF p_table = 'inventory_batches' THEN
    SELECT count(*)::INT INTO v_count FROM public.inventory_batches;
  ELSE
    RAISE EXCEPTION 'tabel tidak dikenal: %', p_table;
  END IF;
  RETURN v_count;
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp.prm_keys(p_json JSONB)
RETURNS TEXT LANGUAGE sql IMMUTABLE AS $$
  SELECT COALESCE(string_agg(k, ',' ORDER BY k), '')
  FROM jsonb_object_keys(COALESCE(p_json, '{}'::JSONB)) AS k
$$;

CREATE OR REPLACE FUNCTION pg_temp.prm_rpc_error_message(p_hasil JSONB)
RETURNS TEXT LANGUAGE sql IMMUTABLE AS $$
  SELECT COALESCE(p_hasil->'error'->>'message', p_hasil->>'message', '')
$$;

CREATE OR REPLACE FUNCTION pg_temp.prm_rpc_error_code(p_hasil JSONB)
RETURNS TEXT LANGUAGE sql IMMUTABLE AS $$
  SELECT COALESCE(p_hasil->>'code', p_hasil->'error'->>'code', '')
$$;

GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.set_claims(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.prm_line(UUID, UUID, TEXT, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.prm_retitem(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.prm_count(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.prm_keys(JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.prm_rpc_error_message(JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.prm_rpc_error_code(JSONB) TO authenticated;

-- ---------------------------------------------------------------------------
-- 1. ACL & definisi tetap: get/list SECURITY DEFINER authenticated saja.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(
  1,
  'ACL: get/list SECURITY DEFINER, search_path tetap, authenticated saja; preview/create tetap ada',
  'get_list_ok=2; preview_create_ada=2',
  format('get_list_ok=%s; preview_create_ada=%s',
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('purchase_return_get', 'purchase_return_list')
        AND p.prosecdef
        AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')),
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND ((p.proname = 'purchase_return_preview'
              AND pg_get_function_identity_arguments(p.oid)
                = 'p_purchase_id uuid, p_items jsonb')
          OR (p.proname = 'purchase_return_create'
              AND pg_get_function_identity_arguments(p.oid)
                = 'p_purchase_id uuid, p_items jsonb, p_reason text, p_idempotency_key uuid')))),
  (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN ('purchase_return_get', 'purchase_return_list')
      AND p.prosecdef
      AND p.proconfig @> ARRAY['search_path=public, pg_temp']
      AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 2
  AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND ((p.proname = 'purchase_return_preview'
            AND pg_get_function_identity_arguments(p.oid)
              = 'p_purchase_id uuid, p_items jsonb')
        OR (p.proname = 'purchase_return_create'
            AND pg_get_function_identity_arguments(p.oid)
              = 'p_purchase_id uuid, p_items jsonb, p_reason text, p_idempotency_key uuid'))) = 2
);

-- ---------------------------------------------------------------------------
-- Fixture pengguna: pakai ulang profil OWNER/ADMIN/CASHIER yang ada.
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
      VALUES (v_uid, 'prm8c2-' || lower(v_label) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_label;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_label, 'Verifikasi 8c2 ' || v_label, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _prm_fixture VALUES (v_label, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

INSERT INTO _prm_values (key, value)
SELECT 'base_purchases', pg_temp.prm_count('purchases')::TEXT
UNION ALL SELECT 'base_purchase_items', pg_temp.prm_count('purchase_items')::TEXT
UNION ALL SELECT 'base_returns', pg_temp.prm_count('purchase_returns')::TEXT
UNION ALL SELECT 'base_return_items', pg_temp.prm_count('purchase_return_items')::TEXT
UNION ALL SELECT 'base_allocs', pg_temp.prm_count('purchase_return_allocations')::TEXT
UNION ALL SELECT 'base_batches', pg_temp.prm_count('inventory_batches')::TEXT
UNION ALL SELECT 'prefix', 'prm8c2-' || replace(gen_random_uuid()::TEXT, '-', '')
UNION ALL SELECT 'loc_store', (SELECT id::TEXT FROM public.stock_locations WHERE code = 'STORE');

-- Master unit/kategori/produk unik fixture (ADMIN).
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _prm_fixture WHERE label = 'ADMIN'));
INSERT INTO _prm_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _prm_values WHERE key = 'prefix') || '-kg', 'Kilogram Verifikasi', true, true, NULL) AS j) q;
INSERT INTO _prm_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert((SELECT value FROM _prm_values WHERE key = 'prefix') || '-Cat', NULL, true, NULL) AS j) q;

DO $prods$
DECLARE
  v_res JSONB;
  v_pid UUID;
  v_cat UUID := (SELECT value::UUID FROM _prm_values WHERE key = 'cat');
  v_unit UUID := (SELECT value::UUID FROM _prm_values WHERE key = 'u_kg');
  v_prefix TEXT := (SELECT value FROM _prm_values WHERE key = 'prefix');
BEGIN
  v_res := public.master_product_create(v_prefix || ' Beras Verifikasi', v_cat, v_unit, v_unit, v_unit, 0, NULL);
  v_pid := (v_res #>> '{data,id}')::UUID;
  INSERT INTO _prm_values (key, value) VALUES ('p_beras', v_pid::TEXT);
  PERFORM public.master_cost_set(v_pid, 4000, 'fixture verifikasi');
  PERFORM public.master_price_set(v_pid, 'NORMAL', v_unit, NULL, 10000, 'fixture verifikasi');
END;
$prods$;

RESET ROLE;

-- Supplier + batch stok awal (postgres) di Toko.
DO $supp$
DECLARE
  v_sid UUID;
BEGIN
  INSERT INTO public.suppliers (name, phone, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _prm_values WHERE key = 'prefix') || ' Supplier',
    '08123456789', true,
    (SELECT user_id FROM _prm_fixture WHERE label = 'ADMIN'),
    (SELECT user_id FROM _prm_fixture WHERE label = 'ADMIN'))
  RETURNING id INTO v_sid;
  INSERT INTO _prm_values (key, value) VALUES ('sup', v_sid::TEXT);
END;
$supp$;

DO $batch$
DECLARE
  v_bid UUID;
  v_store UUID := (SELECT value::UUID FROM _prm_values WHERE key = 'loc_store');
  v_admin UUID := (SELECT user_id FROM _prm_fixture WHERE label = 'ADMIN');
BEGIN
  PERFORM set_config('app.stock_apply', 'on', true);
  INSERT INTO public.inventory_batches (
    batch_code, product_id, source, unit_cost, quantity_received,
    received_at, expires_at, status, created_by, updated_by
  ) VALUES (
    (SELECT value FROM _prm_values WHERE key = 'prefix') || '-B',
    (SELECT value::UUID FROM _prm_values WHERE key = 'p_beras'),
    'OPENING', 4000, 10.000, clock_timestamp(), DATE '2030-01-15',
    'AVAILABLE', v_admin, v_admin
  ) RETURNING id INTO v_bid;
  INSERT INTO public.inventory_batch_balances (batch_id, location_id, quantity)
  VALUES (v_bid, v_store, 10.000);
  PERFORM set_config('app.stock_apply', 'off', true);
END;
$batch$;

-- Pembelian utang 5 kg x 10.000 = 50.000 lalu retur 2 kg oleh ADMIN.
SELECT pg_temp.set_claims((SELECT user_id FROM _prm_fixture WHERE label = 'ADMIN'));
INSERT INTO _prm_values (key, value)
SELECT 'purchase_res', public.purchase_create(
  (SELECT value::UUID FROM _prm_values WHERE key = 'sup'),
  NULL, NULL, 'STORE', NULL,
  jsonb_build_array(pg_temp.prm_line(
    (SELECT value::UUID FROM _prm_values WHERE key = 'p_beras'),
    (SELECT value::UUID FROM _prm_values WHERE key = 'u_kg'), '5', 10000)),
  0, 0, NULL, 'fixture baca retur supplier', gen_random_uuid())::TEXT;
INSERT INTO _prm_values (key, value)
SELECT 'pur', value::JSONB #>> '{data,purchase_id}'
FROM _prm_values WHERE key = 'purchase_res';

DO $pi$
DECLARE
  v_item UUID;
  v_batch UUID;
BEGIN
  SELECT id, batch_id INTO v_item, v_batch
  FROM public.purchase_items
  WHERE purchase_id = (SELECT value::UUID FROM _prm_values WHERE key = 'pur')
  LIMIT 1;
  INSERT INTO _prm_values (key, value) VALUES
    ('pur_item', v_item::TEXT), ('pur_batch', v_batch::TEXT);
END;
$pi$;

INSERT INTO _prm_values (key, value)
SELECT 'ret_create', public.purchase_return_create(
  (SELECT value::UUID FROM _prm_values WHERE key = 'pur'),
  jsonb_build_array(pg_temp.prm_retitem(
    (SELECT value::UUID FROM _prm_values WHERE key = 'pur_item'), '2')),
  'uji akses baca retur supplier', gen_random_uuid())::TEXT;
INSERT INTO _prm_values (key, value)
SELECT 'ret', value::JSONB #>> '{data,return_id}'
FROM _prm_values WHERE key = 'ret_create';

SELECT pg_temp.catat(
  2,
  'Fixture: ADMIN purchase_create + purchase_return_create sukses',
  'purchase_ok=true; return_ok=true; return_id_ada=true',
  format('purchase_ok=%s; return_ok=%s; return_id_ada=%s',
    (SELECT value::JSONB ->> 'ok' FROM _prm_values WHERE key = 'purchase_res' LIMIT 1),
    (SELECT value::JSONB ->> 'ok' FROM _prm_values WHERE key = 'ret_create' LIMIT 1),
    (SELECT value IS NOT NULL AND value <> '' FROM _prm_values WHERE key = 'ret')),
  (SELECT value::JSONB ->> 'ok' FROM _prm_values WHERE key = 'purchase_res' LIMIT 1) = 'true'
  AND (SELECT value::JSONB ->> 'ok' FROM _prm_values WHERE key = 'ret_create' LIMIT 1) = 'true'
  AND (SELECT value IS NOT NULL AND value <> '' FROM _prm_values WHERE key = 'ret')
);

-- ---------------------------------------------------------------------------
-- 3-8. OWNER & ADMIN baca: get + list berhasil dan hasilnya sama.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;

SELECT pg_temp.set_claims((SELECT user_id FROM _prm_fixture WHERE label = 'OWNER'));
INSERT INTO _prm_values (key, value)
SELECT 'owner_get', public.purchase_return_get((SELECT value::UUID FROM _prm_values WHERE key = 'ret'))::TEXT;
INSERT INTO _prm_values (key, value)
SELECT 'owner_list', public.purchase_return_list(
  (SELECT value::UUID FROM _prm_values WHERE key = 'pur'), NULL, NULL, 50, 0)::TEXT;

SELECT pg_temp.set_claims((SELECT user_id FROM _prm_fixture WHERE label = 'ADMIN'));
INSERT INTO _prm_values (key, value)
SELECT 'admin_get', public.purchase_return_get((SELECT value::UUID FROM _prm_values WHERE key = 'ret'))::TEXT;
INSERT INTO _prm_values (key, value)
SELECT 'admin_list', public.purchase_return_list(
  (SELECT value::UUID FROM _prm_values WHERE key = 'pur'), NULL, NULL, 50, 0)::TEXT;

SELECT pg_temp.catat_rpc(
  3, 'OWNER purchase_return_get berhasil',
  'owner ok; return_id cocok',
  (SELECT value::JSONB FROM _prm_values WHERE key = 'owner_get')
);
SELECT pg_temp.catat(
  3,
  'OWNER purchase_return_get mengembalikan retur fixture',
  'ok=true; return_id_cocok=true',
  format('ok=%s; return_id_cocok=%s',
    (SELECT value::JSONB ->> 'ok' FROM _prm_values WHERE key = 'owner_get'),
    (SELECT value::JSONB #>> '{data,return_id}' FROM _prm_values WHERE key = 'owner_get') = (SELECT value FROM _prm_values WHERE key = 'ret')),
  (SELECT value::JSONB ->> 'ok' FROM _prm_values WHERE key = 'owner_get') = 'true'
  AND (SELECT value::JSONB #>> '{data,return_id}' FROM _prm_values WHERE key = 'owner_get') = (SELECT value FROM _prm_values WHERE key = 'ret')
);

SELECT pg_temp.catat(
  4,
  'OWNER purchase_return_list berhasil dan memuat retur fixture',
  'ok=true; total=1; return_cocok=true',
  format('ok=%s; total=%s; return_cocok=%s',
    (SELECT value::JSONB ->> 'ok' FROM _prm_values WHERE key = 'owner_list'),
    (SELECT value::JSONB #>> '{data,total}' FROM _prm_values WHERE key = 'owner_list'),
    (SELECT value::JSONB #>> '{data,items,0,return_id}' FROM _prm_values WHERE key = 'owner_list') = (SELECT value FROM _prm_values WHERE key = 'ret')),
  (SELECT value::JSONB ->> 'ok' FROM _prm_values WHERE key = 'owner_list') = 'true'
  AND (SELECT (value::JSONB #>> '{data,total}')::INT FROM _prm_values WHERE key = 'owner_list') = 1
  AND (SELECT value::JSONB #>> '{data,items,0,return_id}' FROM _prm_values WHERE key = 'owner_list') = (SELECT value FROM _prm_values WHERE key = 'ret')
);

SELECT pg_temp.catat(
  5,
  'ADMIN purchase_return_get + purchase_return_list berhasil dan sama dengan OWNER',
  'get_ok=true; list_ok=true; get_sama=true; list_sama=true',
  format('get_ok=%s; list_ok=%s; get_sama=%s; list_sama=%s',
    (SELECT value::JSONB ->> 'ok' FROM _prm_values WHERE key = 'admin_get'),
    (SELECT value::JSONB ->> 'ok' FROM _prm_values WHERE key = 'admin_list'),
    (SELECT value::JSONB -> 'data' FROM _prm_values WHERE key = 'owner_get')
      = (SELECT value::JSONB -> 'data' FROM _prm_values WHERE key = 'admin_get'),
    (SELECT value::JSONB -> 'data' FROM _prm_values WHERE key = 'owner_list')
      = (SELECT value::JSONB -> 'data' FROM _prm_values WHERE key = 'admin_list')),
  (SELECT value::JSONB ->> 'ok' FROM _prm_values WHERE key = 'admin_get') = 'true'
  AND (SELECT value::JSONB ->> 'ok' FROM _prm_values WHERE key = 'admin_list') = 'true'
  AND (SELECT value::JSONB -> 'data' FROM _prm_values WHERE key = 'owner_get')
      = (SELECT value::JSONB -> 'data' FROM _prm_values WHERE key = 'admin_get')
  AND (SELECT value::JSONB -> 'data' FROM _prm_values WHERE key = 'owner_list')
      = (SELECT value::JSONB -> 'data' FROM _prm_values WHERE key = 'admin_list')
);

SELECT pg_temp.catat(
  6,
  'Kunci keluaran purchase_return_get tak berubah (root 13, item 7, allocations 5)',
  'allocations,doc_number,is_full_return,items,payable_reduction,purchase_id,reason,refund_received,return_id,return_number,returned_at,returned_by,total_value|base_quantity,batch_id,product_id,purchase_item_id,purchase_return_item_id,quantity,value|location_id,purchase_return_allocation_id,purchase_return_item_id,quantity,stock_movement_id',
  format('%s|%s|%s',
    pg_temp.prm_keys((SELECT value::JSONB #> '{data}' FROM _prm_values WHERE key = 'admin_get')),
    pg_temp.prm_keys((SELECT value::JSONB #> '{data,items,0}' FROM _prm_values WHERE key = 'admin_get')),
    pg_temp.prm_keys((SELECT value::JSONB #> '{data,allocations,0}' FROM _prm_values WHERE key = 'admin_get'))),
  pg_temp.prm_keys((SELECT value::JSONB #> '{data}' FROM _prm_values WHERE key = 'admin_get'))
    = 'allocations,doc_number,is_full_return,items,payable_reduction,purchase_id,reason,refund_received,return_id,return_number,returned_at,returned_by,total_value'
  AND pg_temp.prm_keys((SELECT value::JSONB #> '{data,items,0}' FROM _prm_values WHERE key = 'admin_get'))
    = 'base_quantity,batch_id,product_id,purchase_item_id,purchase_return_item_id,quantity,value'
  AND pg_temp.prm_keys((SELECT value::JSONB #> '{data,allocations,0}' FROM _prm_values WHERE key = 'admin_get'))
    = 'location_id,purchase_return_allocation_id,purchase_return_item_id,quantity,stock_movement_id'
);

SELECT pg_temp.catat(
  7,
  'Kunci keluaran purchase_return_list tak berubah (root 4, item 10) + is_full_return get boolean',
  'items,limit,offset,total|doc_number,payable_reduction,purchase_id,reason,refund_received,return_id,return_number,returned_at,returned_by,total_value|is_full_return=boolean',
  format('%s|%s|is_full_return=%s',
    pg_temp.prm_keys((SELECT value::JSONB #> '{data}' FROM _prm_values WHERE key = 'admin_list')),
    pg_temp.prm_keys((SELECT value::JSONB #> '{data,items,0}' FROM _prm_values WHERE key = 'admin_list')),
    jsonb_typeof((SELECT value::JSONB #> '{data,is_full_return}' FROM _prm_values WHERE key = 'admin_get'))),
  pg_temp.prm_keys((SELECT value::JSONB #> '{data}' FROM _prm_values WHERE key = 'admin_list'))
    = 'items,limit,offset,total'
  AND pg_temp.prm_keys((SELECT value::JSONB #> '{data,items,0}' FROM _prm_values WHERE key = 'admin_list'))
    = 'doc_number,payable_reduction,purchase_id,reason,refund_received,return_id,return_number,returned_at,returned_by,total_value'
  AND jsonb_typeof((SELECT value::JSONB #> '{data,is_full_return}' FROM _prm_values WHERE key = 'admin_get'))
    = 'boolean'
);

-- ---------------------------------------------------------------------------
-- 8-10. OWNER ditolak AUTH2 pada preview & create; ADMIN preview tetap jalan.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _prm_fixture WHERE label = 'OWNER'));
INSERT INTO _prm_values (key, value)
SELECT 'owner_preview', public.purchase_return_preview(
  (SELECT value::UUID FROM _prm_values WHERE key = 'pur'),
  jsonb_build_array(pg_temp.prm_retitem(
    (SELECT value::UUID FROM _prm_values WHERE key = 'pur_item'), '1')))::TEXT;
INSERT INTO _prm_values (key, value)
SELECT 'owner_create', public.purchase_return_create(
  (SELECT value::UUID FROM _prm_values WHERE key = 'pur'),
  jsonb_build_array(pg_temp.prm_retitem(
    (SELECT value::UUID FROM _prm_values WHERE key = 'pur_item'), '1')),
  'owner coba buat retur', gen_random_uuid())::TEXT;
INSERT INTO _prm_values (key, value)
SELECT 'ret_after_owner_create', pg_temp.prm_count('purchase_returns')::TEXT;

SELECT pg_temp.catat_rpc(
  8, 'OWNER purchase_return_preview ditolak AUTH2',
  '{ok:false, AUTH2}',
  (SELECT value::JSONB FROM _prm_values WHERE key = 'owner_preview'), 'AUTH2'
);
SELECT pg_temp.catat(
  8,
  'OWNER preview ditolak dengan pesan peran ADMIN (bukan pesan baca)',
  'Hanya ADMIN yang boleh mengubah persediaan.',
  pg_temp.prm_rpc_error_message((SELECT value::JSONB FROM _prm_values WHERE key = 'owner_preview')),
  pg_temp.prm_rpc_error_message((SELECT value::JSONB FROM _prm_values WHERE key = 'owner_preview'))
    = 'Hanya ADMIN yang boleh mengubah persediaan.'
);

SELECT pg_temp.catat_rpc(
  9, 'OWNER purchase_return_create ditolak AUTH2',
  '{ok:false, AUTH2}',
  (SELECT value::JSONB FROM _prm_values WHERE key = 'owner_create'), 'AUTH2'
);
SELECT pg_temp.catat(
  9,
  'OWNER create ditolak tanpa menambah baris retur',
  'jumlah_retur_tetap=true',
  format('jumlah_retur_tetap=%s',
    (SELECT value::INT FROM _prm_values WHERE key = 'ret_after_owner_create')
      = (SELECT value::INT FROM _prm_values WHERE key = 'base_returns') + 1),
  (SELECT value::INT FROM _prm_values WHERE key = 'ret_after_owner_create')
    = (SELECT value::INT FROM _prm_values WHERE key = 'base_returns') + 1
);

SELECT pg_temp.set_claims((SELECT user_id FROM _prm_fixture WHERE label = 'ADMIN'));
INSERT INTO _prm_values (key, value)
SELECT 'admin_preview', public.purchase_return_preview(
  (SELECT value::UUID FROM _prm_values WHERE key = 'pur'),
  jsonb_build_array(pg_temp.prm_retitem(
    (SELECT value::UUID FROM _prm_values WHERE key = 'pur_item'), '1')))::TEXT;
SELECT pg_temp.catat(
  10,
  'ADMIN purchase_return_preview tetap berhasil setelah migration',
  'ok=true; item=1',
  format('ok=%s; item=%s',
    (SELECT value::JSONB ->> 'ok' FROM _prm_values WHERE key = 'admin_preview'),
    (SELECT jsonb_array_length(value::JSONB #> '{data,items}') FROM _prm_values WHERE key = 'admin_preview')),
  (SELECT value::JSONB ->> 'ok' FROM _prm_values WHERE key = 'admin_preview') = 'true'
  AND (SELECT jsonb_array_length(value::JSONB #> '{data,items}') FROM _prm_values WHERE key = 'admin_preview') = 1
);

-- ---------------------------------------------------------------------------
-- 11-15. Kasir ditolak AUTH2 pada keempat RPC; bacaan memakai pesan baca.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_claims((SELECT user_id FROM _prm_fixture WHERE label = 'CASHIER'));
INSERT INTO _prm_values (key, value)
SELECT 'cashier_get', public.purchase_return_get((SELECT value::UUID FROM _prm_values WHERE key = 'ret'))::TEXT;
INSERT INTO _prm_values (key, value)
SELECT 'cashier_list', public.purchase_return_list(NULL, NULL, NULL, 50, 0)::TEXT;
INSERT INTO _prm_values (key, value)
SELECT 'cashier_preview', public.purchase_return_preview(
  (SELECT value::UUID FROM _prm_values WHERE key = 'pur'),
  jsonb_build_array(pg_temp.prm_retitem(
    (SELECT value::UUID FROM _prm_values WHERE key = 'pur_item'), '1')))::TEXT;
INSERT INTO _prm_values (key, value)
SELECT 'cashier_create', public.purchase_return_create(
  (SELECT value::UUID FROM _prm_values WHERE key = 'pur'),
  jsonb_build_array(pg_temp.prm_retitem(
    (SELECT value::UUID FROM _prm_values WHERE key = 'pur_item'), '1')),
  'kasir coba buat retur', gen_random_uuid())::TEXT;
INSERT INTO _prm_values (key, value)
SELECT 'ret_after_cashier', pg_temp.prm_count('purchase_returns')::TEXT;

SELECT pg_temp.catat_rpc(
  11, 'CASHIER purchase_return_get ditolak AUTH2',
  '{ok:false, AUTH2}',
  (SELECT value::JSONB FROM _prm_values WHERE key = 'cashier_get'), 'AUTH2'
);
SELECT pg_temp.catat(
  11,
  'Pesan AUTH2 pembacaan get adalah pesan baca, bukan "mengubah persediaan"',
  'Hanya OWNER atau ADMIN yang boleh membaca data persediaan ini.',
  pg_temp.prm_rpc_error_message((SELECT value::JSONB FROM _prm_values WHERE key = 'cashier_get')),
  pg_temp.prm_rpc_error_message((SELECT value::JSONB FROM _prm_values WHERE key = 'cashier_get'))
    = 'Hanya OWNER atau ADMIN yang boleh membaca data persediaan ini.'
  AND position('mengubah persediaan' IN pg_temp.prm_rpc_error_message((SELECT value::JSONB FROM _prm_values WHERE key = 'cashier_get'))) = 0
);

SELECT pg_temp.catat_rpc(
  12, 'CASHIER purchase_return_list ditolak AUTH2',
  '{ok:false, AUTH2}',
  (SELECT value::JSONB FROM _prm_values WHERE key = 'cashier_list'), 'AUTH2'
);
SELECT pg_temp.catat(
  12,
  'Pesan AUTH2 pembacaan list adalah pesan baca, bukan "mengubah persediaan"',
  'Hanya OWNER atau ADMIN yang boleh membaca data persediaan ini.',
  pg_temp.prm_rpc_error_message((SELECT value::JSONB FROM _prm_values WHERE key = 'cashier_list')),
  pg_temp.prm_rpc_error_message((SELECT value::JSONB FROM _prm_values WHERE key = 'cashier_list'))
    = 'Hanya OWNER atau ADMIN yang boleh membaca data persediaan ini.'
  AND position('mengubah persediaan' IN pg_temp.prm_rpc_error_message((SELECT value::JSONB FROM _prm_values WHERE key = 'cashier_list'))) = 0
);

SELECT pg_temp.catat_rpc(
  13, 'CASHIER purchase_return_preview ditolak AUTH2',
  '{ok:false, AUTH2}',
  (SELECT value::JSONB FROM _prm_values WHERE key = 'cashier_preview'), 'AUTH2'
);
SELECT pg_temp.catat(
  13,
  'CASHIER preview ditolak dengan pesan ADMIN (tulis)',
  'Hanya ADMIN yang boleh mengubah persediaan.',
  pg_temp.prm_rpc_error_message((SELECT value::JSONB FROM _prm_values WHERE key = 'cashier_preview')),
  pg_temp.prm_rpc_error_message((SELECT value::JSONB FROM _prm_values WHERE key = 'cashier_preview'))
    = 'Hanya ADMIN yang boleh mengubah persediaan.'
);

SELECT pg_temp.catat_rpc(
  14, 'CASHIER purchase_return_create ditolak AUTH2',
  '{ok:false, AUTH2}',
  (SELECT value::JSONB FROM _prm_values WHERE key = 'cashier_create'), 'AUTH2'
);
SELECT pg_temp.catat(
  14,
  'CASHIER create ditolak tanpa menambah baris retur',
  'jumlah_retur_tetap=true',
  format('jumlah_retur_tetap=%s',
    (SELECT value::INT FROM _prm_values WHERE key = 'ret_after_cashier')
      = (SELECT value::INT FROM _prm_values WHERE key = 'base_returns') + 1),
  (SELECT value::INT FROM _prm_values WHERE key = 'ret_after_cashier')
    = (SELECT value::INT FROM _prm_values WHERE key = 'base_returns') + 1
);

-- ---------------------------------------------------------------------------
-- 15. Baseline data lama utuh; delta fixture tepat +1 tiap tabel.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(
  15,
  'Data lama utuh: delta fixture purchases/items/returns/return_items/allocations = +1, batch >= +1',
  format('purchase=%s(+1) item=%s(+1) return=%s(+1) return_item=%s(+1) alloc=%s(+1) batch=%s(>=+1)',
    (SELECT value::INT FROM _prm_values WHERE key = 'base_purchases') + 1,
    (SELECT value::INT FROM _prm_values WHERE key = 'base_purchase_items') + 1,
    (SELECT value::INT FROM _prm_values WHERE key = 'base_returns') + 1,
    (SELECT value::INT FROM _prm_values WHERE key = 'base_return_items') + 1,
    (SELECT value::INT FROM _prm_values WHERE key = 'base_allocs') + 1,
    (SELECT value::INT FROM _prm_values WHERE key = 'base_batches') + 1),
  format('purchase=%s item=%s return=%s return_item=%s alloc=%s batch=%s',
    pg_temp.prm_count('purchases'),
    pg_temp.prm_count('purchase_items'),
    pg_temp.prm_count('purchase_returns'),
    pg_temp.prm_count('purchase_return_items'),
    pg_temp.prm_count('purchase_return_allocations'),
    pg_temp.prm_count('inventory_batches')),
  pg_temp.prm_count('purchases') = (SELECT value::INT FROM _prm_values WHERE key = 'base_purchases') + 1
  AND pg_temp.prm_count('purchase_items') = (SELECT value::INT FROM _prm_values WHERE key = 'base_purchase_items') + 1
  AND pg_temp.prm_count('purchase_returns') = (SELECT value::INT FROM _prm_values WHERE key = 'base_returns') + 1
  AND pg_temp.prm_count('purchase_return_items') = (SELECT value::INT FROM _prm_values WHERE key = 'base_return_items') + 1
  AND pg_temp.prm_count('purchase_return_allocations') = (SELECT value::INT FROM _prm_values WHERE key = 'base_allocs') + 1
  AND pg_temp.prm_count('inventory_batches') >= (SELECT value::INT FROM _prm_values WHERE key = 'base_batches') + 1
);

-- ---------------------------------------------------------------------------
-- RINGKASAN akhir (seluruhnya di dalam transaksi yang akan di-ROLLBACK).
-- ---------------------------------------------------------------------------
INSERT INTO pg_temp._verifikasi (urut, pemeriksaan, hasil_diharapkan, hasil_aktual, lulus)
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
