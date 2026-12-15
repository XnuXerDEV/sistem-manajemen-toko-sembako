-- ============================================================================
-- supabase/verify/purchases_verify.sql
-- Tahap 6a: verifikasi pembelian dari supplier (tabel, trigger, empat RPC).
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- Tahan terhadap data lain: nama produk/supplier fixture berawalan unik per
-- jalankan (pur-<uuid>), counts daftar dibandingkan sebagai selisih baseline,
-- nomor dokumen dibandingkan sebagai pola + selisih urutan, nilai persediaan
-- dihitung dari batch fixture saja.
-- Hasil akhir: satu tabel pemeriksaan | hasil_diharapkan | hasil_aktual | lulus.
-- Jumlah baris hasil: 80 pemeriksaan bernomor + 1 RINGKASAN = 81 baris.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut INTEGER PRIMARY KEY,
  pemeriksaan TEXT NOT NULL,
  hasil_diharapkan TEXT NOT NULL,
  hasil_aktual TEXT,
  lulus BOOLEAN
) ON COMMIT DROP;
CREATE TEMP TABLE _pu_fixture (
  role_code TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _pu_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;
CREATE TEMP TABLE _pu_docs (
  label TEXT PRIMARY KEY,
  purchase_id UUID NOT NULL,
  doc_number TEXT NOT NULL
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _pu_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE ON _pu_values TO authenticated;
GRANT INSERT, SELECT ON _pu_docs TO authenticated;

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
CREATE OR REPLACE FUNCTION pg_temp.pu_item(
  p_product UUID,
  p_unit UUID,
  p_quantity TEXT,
  p_unit_price TEXT,
  p_expires TEXT DEFAULT NULL
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product,
    'unit_id', p_unit,
    'quantity', p_quantity,
    'unit_price', p_unit_price,
    'expires_at', p_expires
  );
$$;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pu_item(UUID, UUID, TEXT, TEXT, TEXT) TO authenticated;
CREATE OR REPLACE FUNCTION pg_temp.pu_ref_cost(p_product UUID)
RETURNS BIGINT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT reference_cost FROM public.product_costs WHERE product_id = p_product
$$;
CREATE OR REPLACE FUNCTION pg_temp.pu_audit_count(p_doc TEXT)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.audit_logs WHERE reason = 'PEMBELIAN ' || p_doc
$$;
GRANT EXECUTE ON FUNCTION pg_temp.pu_ref_cost(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pu_audit_count(TEXT) TO authenticated;

-- Tiga tabel pembelian ada dengan RLS ENABLE dan FORCE.
SELECT pg_temp.catat(1, 'Tiga tabel pembelian ada dengan RLS ENABLE+FORCE',
  '3 tabel; rls=true; force=true', q.aktual, q.ok)
FROM (
  SELECT string_agg(c.relname || '=' || c.relrowsecurity || '/' || c.relforcerowsecurity, ', ' ORDER BY c.relname) AS aktual,
    count(*) = 3 AND bool_and(c.relrowsecurity AND c.relforcerowsecurity) AS ok
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relname IN ('purchases', 'purchase_items', 'supplier_payments')
) q;

-- Kolom wajib tersedia.
SELECT pg_temp.catat(2, 'Kolom wajib tabel pembelian tersedia',
  'purchases 15; purchase_items 15; supplier_payments 7', q.aktual, q.ok)
FROM (
  SELECT format('purchases=%s items=%s payments=%s',
    (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
      AND table_name = 'purchases' AND column_name IN ('id','doc_number','purchase_date','supplier_id','supplier_name','supplier_invoice','location_id','subtotal','discount','total','paid_total','payment_status','note','created_at','created_by')),
    (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
      AND table_name = 'purchase_items' AND column_name IN ('id','purchase_id','product_id','unit_id','quantity','factor_to_base','base_quantity','unit_price','line_total','discount_allocated','line_net','unit_cost','rounding_diff','expires_at','batch_id')),
    (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
      AND table_name = 'supplier_payments' AND column_name IN ('id','purchase_id','amount','method','paid_at','note','created_by'))
  ) AS aktual,
  (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
    AND table_name = 'purchases' AND column_name IN ('id','doc_number','purchase_date','supplier_id','supplier_name','supplier_invoice','location_id','subtotal','discount','total','paid_total','payment_status','note','created_at','created_by')) = 15
  AND (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
    AND table_name = 'purchase_items' AND column_name IN ('id','purchase_id','product_id','unit_id','quantity','factor_to_base','base_quantity','unit_price','line_total','discount_allocated','line_net','unit_cost','rounding_diff','expires_at','batch_id')) = 15
  AND (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
    AND table_name = 'supplier_payments' AND column_name IN ('id','purchase_id','amount','method','paid_at','note','created_by')) = 7 AS ok
) q;

-- CHECK kunci header: satu supplier, diskon, total, rentang bayar, konsistensi status.
SELECT pg_temp.catat(3, 'CHECK kunci purchases',
  'one_supplier; discount; total; paid_range; payment_status',
  q.aktual, q.ok)
FROM (
  SELECT format('one=%s discount=%s total=%s paid=%s status=%s',
    EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_purchases_one_supplier'),
    EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_purchases_discount'),
    EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_purchases_total'),
    EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_purchases_paid_range'),
    EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_purchases_payment_status')) AS aktual,
    EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_purchases_one_supplier')
    AND EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_purchases_discount')
    AND EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_purchases_total')
    AND EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_purchases_paid_range')
    AND EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_purchases_payment_status') AS ok
) q;

-- Policy SELECT hanya OWNER/ADMIN pada ketiga tabel.
SELECT pg_temp.catat(4, 'Policy SELECT hanya OWNER/ADMIN pada tiga tabel',
  '3 policy SELECT dengan OWNER+ADMIN', q.aktual, q.ok)
FROM (
  SELECT string_agg(p.polname, ', ' ORDER BY p.polname) AS aktual,
    count(*) = 3 AND bool_and(p.polcmd = 'r'
      AND pg_get_expr(p.polqual, p.polrelid) ILIKE '%OWNER%'
      AND pg_get_expr(p.polqual, p.polrelid) ILIKE '%ADMIN%') AS ok
  FROM pg_policy p
  JOIN pg_class c ON c.oid = p.polrelid
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relname IN ('purchases', 'purchase_items', 'supplier_payments')
) q;

-- Tanpa hak tulis langsung; SELECT authenticated ada (policy yang membatasi baris).
SELECT pg_temp.catat(5, 'Tanpa hak tulis langsung ke tabel pembelian',
  'write=0; select=true', q.aktual, q.ok)
FROM (
  SELECT format('write=%s select=%s',
    (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('purchases', 'purchase_items', 'supplier_payments')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE')),
    (SELECT bool_and(has_table_privilege('authenticated', 'public.' || t, 'SELECT'))
      FROM unnest(ARRAY['purchases', 'purchase_items', 'supplier_payments']) t)) AS aktual,
    NOT EXISTS (SELECT 1 FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('purchases', 'purchase_items', 'supplier_payments')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE'))
    AND (SELECT bool_and(has_table_privilege('authenticated', 'public.' || t, 'SELECT'))
      FROM unnest(ARRAY['purchases', 'purchase_items', 'supplier_payments']) t) AS ok
) q;

-- Trigger append-only dan guard pembayaran terpasang.
SELECT pg_temp.catat(6, 'Trigger guard pembelian terpasang',
  '3 trigger ada', q.aktual, q.ok)
FROM (
  SELECT string_agg(tgname, ', ' ORDER BY tgname) AS aktual,
    count(*) = 3 AS ok
  FROM pg_trigger
  WHERE NOT tgisinternal
    AND tgname IN ('trg_purchases_guard', 'trg_purchase_items_append_only', 'trg_supplier_payments_append_only')
) q;

-- Signature dan ACL empat RPC publik serta dua fungsi internal tanpa GRANT klien.
SELECT pg_temp.catat(7, 'Signature/ACL empat RPC pembelian dan fungsi internal',
  '4 RPC authenticated; 2 internal tanpa authenticated', q.aktual, q.ok)
FROM (
  SELECT format('rpc=%s internal=%s',
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('purchase_preview', 'purchase_create', 'purchase_list', 'purchase_get')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')),
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('fn_purchase_next_doc_number', 'fn_purchase_plan_items')
        AND p.prosecdef
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE'))
  ) AS aktual,
  to_regprocedure('public.purchase_preview(jsonb,bigint)') IS NOT NULL
  AND to_regprocedure('public.purchase_create(uuid,text,text,text,date,jsonb,bigint,bigint,text,text,uuid)') IS NOT NULL
  AND to_regprocedure('public.purchase_list(text,uuid,text,date,date,integer,integer)') IS NOT NULL
  AND to_regprocedure('public.purchase_get(uuid)') IS NOT NULL
  AND to_regprocedure('public.fn_purchase_next_doc_number()') IS NOT NULL
  AND to_regprocedure('public.fn_purchase_plan_items(jsonb,bigint)') IS NOT NULL
  AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN ('purchase_preview', 'purchase_create', 'purchase_list', 'purchase_get')
      AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
      AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 4
  AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN ('fn_purchase_next_doc_number', 'fn_purchase_plan_items')
      AND p.prosecdef
      AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')) = 2 AS ok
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
      VALUES (v_uid, 'pur-' || lower(v_role) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Tahap 6a ' || v_role, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _pu_fixture VALUES (v_role, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

INSERT INTO _pu_values (key, value) VALUES
  ('prefix', 'pur-' || replace(gen_random_uuid()::TEXT, '-', '')),
  ('k_tunai', gen_random_uuid()::TEXT),
  ('k_tempo', gen_random_uuid()::TEXT),
  ('k_partial', gen_random_uuid()::TEXT),
  ('k_sementara', gen_random_uuid()::TEXT),
  ('k_atomic', gen_random_uuid()::TEXT),
  ('period', to_char(clock_timestamp() AT TIME ZONE 'Asia/Jakarta', 'YYYYMM'));

SELECT pg_temp.catat(8, 'Tiga role fixture aktif',
  'OWNER, ADMIN, CASHIER aktif', q.aktual, q.ok)
FROM (
  SELECT string_agg(role_code, ', ' ORDER BY role_code) AS aktual,
    count(*) = 3 AND bool_and(is_active) AS ok
  FROM public.profiles
  WHERE user_id IN (SELECT user_id FROM _pu_fixture)
) q;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _pu_fixture WHERE role_code = 'ADMIN'))::TEXT, true);

-- Baseline counts SEBELUM pembelian fixture (tahan data lama).
INSERT INTO _pu_values (key, value)
SELECT v.k, v.v
FROM (SELECT public.purchase_list(NULL, NULL, 'ALL', NULL, NULL, 1, 0) AS r) x
CROSS JOIN LATERAL (VALUES
  ('base_all', x.r #>> '{data,counts,all}'),
  ('base_unpaid', x.r #>> '{data,counts,unpaid}'),
  ('base_partial', x.r #>> '{data,counts,partial}'),
  ('base_paid', x.r #>> '{data,counts,paid}'),
  ('base_total', x.r #>> '{data,total}')
) v(k, v);

INSERT INTO _pu_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _pu_values WHERE key = 'prefix') || '-kg', 'Kilogram 6a', true, true, NULL) AS j) q;
INSERT INTO _pu_values (key, value)
SELECT 'u_pcs', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _pu_values WHERE key = 'prefix') || '-pcs', 'Pcs 6a', false, true, NULL) AS j) q;
INSERT INTO _pu_values (key, value)
SELECT 'u_karung', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _pu_values WHERE key = 'prefix') || '-karung', 'Karung 6a', false, true, NULL) AS j) q;
INSERT INTO _pu_values (key, value)
SELECT 'u_ons', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _pu_values WHERE key = 'prefix') || '-ons', 'Ons Pecah 6a', true, true, NULL) AS j) q;
INSERT INTO _pu_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert((SELECT value FROM _pu_values WHERE key = 'prefix') || '-Cat', NULL, true, NULL) AS j) q;

INSERT INTO _pu_values (key, value)
SELECT 'p_beras', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _pu_values WHERE key = 'prefix') || ' Beras', (SELECT value::UUID FROM _pu_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), (SELECT value::UUID FROM _pu_values WHERE key = 'u_karung'),
  (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), 5, NULL) AS j) q;
INSERT INTO _pu_values (key, value)
SELECT 'p_telur', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _pu_values WHERE key = 'prefix') || ' Telur', (SELECT value::UUID FROM _pu_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _pu_values WHERE key = 'u_pcs'), (SELECT value::UUID FROM _pu_values WHERE key = 'u_pcs'),
  (SELECT value::UUID FROM _pu_values WHERE key = 'u_pcs'), 10, NULL) AS j) q;
INSERT INTO _pu_values (key, value)
SELECT 'p_kecap', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _pu_values WHERE key = 'prefix') || ' Kecap', (SELECT value::UUID FROM _pu_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), 2, NULL) AS j) q;
INSERT INTO _pu_values (key, value)
SELECT 'p_inactive', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _pu_values WHERE key = 'prefix') || ' Nonaktif', (SELECT value::UUID FROM _pu_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), 1, NULL) AS j) q;
SELECT public.master_product_set_active((SELECT value::UUID FROM _pu_values WHERE key = 'p_inactive'), false);

-- Supplier aktif dan nonaktif (fixture langsung; nama unik per jalankan).
RESET ROLE;
WITH ins AS (
  INSERT INTO public.suppliers (name, contact_person, phone, address, notes, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _pu_values WHERE key = 'prefix') || ' Supplier Aktif', 'Budi', '0812', 'Jakarta', NULL, true,
    (SELECT user_id FROM _pu_fixture WHERE role_code = 'ADMIN'),
    (SELECT user_id FROM _pu_fixture WHERE role_code = 'ADMIN'))
  RETURNING id
)
INSERT INTO _pu_values (key, value)
SELECT 'sup_active', id::TEXT FROM ins;
WITH ins2 AS (
  INSERT INTO public.suppliers (name, contact_person, phone, address, notes, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _pu_values WHERE key = 'prefix') || ' Supplier Nonaktif', NULL, NULL, NULL, NULL, false,
    (SELECT user_id FROM _pu_fixture WHERE role_code = 'ADMIN'),
    (SELECT user_id FROM _pu_fixture WHERE role_code = 'ADMIN'))
  RETURNING id
)
INSERT INTO _pu_values (key, value)
SELECT 'sup_inactive', id::TEXT FROM ins2;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _pu_fixture WHERE role_code = 'ADMIN'))::TEXT, true);

-- Baseline total khusus supplier fixture (untuk uji filter supplier).
INSERT INTO _pu_values (key, value)
SELECT 'base_sup_total', r #>> '{data,total}'
FROM (SELECT public.purchase_list(NULL, (SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), 'ALL', NULL, NULL, 1, 0) AS r) x;

-- Konversi: karung -> kg faktor 25; ons pecah -> kg faktor 0.3333 (uji >3 desimal).
SELECT public.master_conversion_set(
  (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
  (SELECT value::UUID FROM _pu_values WHERE key = 'u_karung'), '25', 'uji karung') AS conv_karung;
SELECT public.master_conversion_set(
  (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
  (SELECT value::UUID FROM _pu_values WHERE key = 'u_ons'), '0.3333', 'uji ons') AS conv_ons;

-- Modal acuan awal Beras 9000.
SELECT public.master_cost_set(
  (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'), 9000, 'modal awal uji') AS cost_awal;

-- Stok lama fixture lewat RPC 5a (FIFO: batch lama diterima lebih dulu).
DO $opening$
DECLARE
  v_today DATE := (now() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_payload JSONB;
  v_res JSONB;
BEGIN
  v_payload := jsonb_build_array(
    pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'), (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '5', '9000', NULL)
  );
  -- pu_item tidak cocok bentuk stok awal; bangun payload stok awal langsung.
  v_payload := jsonb_build_array(
    jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      'location_code', 'WAREHOUSE', 'quantity', '5', 'unit_cost', '9000',
      'received_at', (((v_today - 20) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT,
      'expires_at', (v_today + 60)::TEXT, 'notes', 'old1'
    ),
    jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      'location_code', 'STORE', 'quantity', '2', 'unit_cost', '9500',
      'received_at', (((v_today - 15) + time '08:00') AT TIME ZONE 'Asia/Jakarta')::TEXT,
      'expires_at', (v_today + 60)::TEXT, 'notes', 'old2'
    )
  );
  INSERT INTO _pu_values (key, value) VALUES ('opening_result', '');
  v_res := public.stock_opening_record(v_payload, gen_random_uuid());
  UPDATE _pu_values SET value = v_res::TEXT WHERE key = 'opening_result';
END;
$opening$;

INSERT INTO _pu_values (key, value)
SELECT 'b_' || notes, id::TEXT
FROM public.inventory_batches
WHERE notes IN ('old1', 'old2');

-- Nilai persediaan fixture sebelum pembelian apa pun.
INSERT INTO _pu_values (key, value)
SELECT 'value_before', COALESCE(SUM(bal.quantity * b.unit_cost), 0)::TEXT
FROM public.inventory_batch_balances bal
JOIN public.inventory_batches b ON b.id = bal.batch_id
WHERE b.product_id IN (
  (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
  (SELECT value::UUID FROM _pu_values WHERE key = 'p_kecap'),
  (SELECT value::UUID FROM _pu_values WHERE key = 'p_telur')
);

SELECT pg_temp.catat(9, 'Fixture satuan/produk/supplier/konversi/modal awal/stok lama siap',
  'semua id terisi; modal Beras 9000; stok lama tersimpan',
  format('beras=%s telur=%s kecap=%s sup=%s old1=%s cost=%s',
    (SELECT value IS NOT NULL FROM _pu_values WHERE key = 'p_beras'),
    (SELECT value IS NOT NULL FROM _pu_values WHERE key = 'p_telur'),
    (SELECT value IS NOT NULL FROM _pu_values WHERE key = 'p_kecap'),
    (SELECT value IS NOT NULL FROM _pu_values WHERE key = 'sup_active'),
    (SELECT value IS NOT NULL FROM _pu_values WHERE key = 'b_old1'),
    pg_temp.pu_ref_cost((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'))),
  (SELECT count(*) FROM _pu_values WHERE key IN ('u_kg','u_pcs','u_karung','u_ons','cat','p_beras','p_telur','p_kecap','p_inactive','sup_active','sup_inactive','b_old1','b_old2') AND value IS NOT NULL) = 13
  AND pg_temp.pu_ref_cost((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras')) = 9000
  AND (SELECT value::JSONB ->> 'ok' FROM _pu_values WHERE key = 'opening_result') = 'true');

-- Preview: subtotal 508500, diskon 8500 -> alokasi sisa terbesar Beras 8024,
-- Telur 476; unit_cost Beras 9440 (rounding -24), Telur 2802 (rounding +4).
WITH r AS (
  SELECT public.purchase_preview(jsonb_build_array(
    pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_karung'), '2', '240000'),
    pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_telur'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_pcs'), '10', '2850')
  ), 8500) AS j
)
SELECT pg_temp.catat(10, 'Preview menghitung konversi, alokasi diskon sisa terbesar, dan rounding',
  'subtotal=508500 total=500000; Beras alloc=8024 net=471976 cost=9440 round=-24; Telur alloc=476 cost=2802 round=4',
  format('sub=%s total=%s b_alloc=%s b_net=%s b_cost=%s b_round=%s b_base=%s t_alloc=%s t_cost=%s t_round=%s',
    r.j #>> '{data,subtotal}', r.j #>> '{data,total}',
    r.j #>> '{data,items,0,discount_allocated}', r.j #>> '{data,items,0,line_net}',
    r.j #>> '{data,items,0,unit_cost}', r.j #>> '{data,items,0,rounding_diff}',
    r.j #>> '{data,items,0,base_quantity}',
    r.j #>> '{data,items,1,discount_allocated}', r.j #>> '{data,items,1,unit_cost}',
    r.j #>> '{data,items,1,rounding_diff}'),
  r.j->>'ok' = 'true'
  AND (r.j #>> '{data,subtotal}')::BIGINT = 508500
  AND (r.j #>> '{data,total}')::BIGINT = 500000
  AND (r.j #>> '{data,items,0,base_quantity}')::NUMERIC = 50
  AND (r.j #>> '{data,items,0,discount_allocated}')::BIGINT = 8024
  AND (r.j #>> '{data,items,0,line_net}')::BIGINT = 471976
  AND (r.j #>> '{data,items,0,unit_cost}')::BIGINT = 9440
  AND (r.j #>> '{data,items,0,rounding_diff}')::BIGINT = -24
  AND (r.j #>> '{data,items,1,discount_allocated}')::BIGINT = 476
  AND (r.j #>> '{data,items,1,base_quantity}')::NUMERIC = 10
  AND (r.j #>> '{data,items,1,unit_cost}')::BIGINT = 2802
  AND (r.j #>> '{data,items,1,rounding_diff}')::BIGINT = 4)
FROM r;

WITH r AS (
  SELECT public.purchase_preview(jsonb_build_array(
    pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_karung'), '2', '240000'),
    pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_telur'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_pcs'), '10', '2850')
  ), 8500) AS j
)
SELECT pg_temp.catat(11, 'Preview memuat modal acuan lama dan persen perubahan; tidak menulis apa pun',
  'Beras ref=9000 change=4.89; Telur ref=null change=null; purchases=baseline; modal tetap 9000',
  format('ref=%s change=%s tref=%s tchange=%s docs=%s cost=%s',
    r.j #>> '{data,items,0,current_reference_cost}', r.j #>> '{data,items,0,cost_change_percent}',
    r.j #>> '{data,items,1,current_reference_cost}', r.j #>> '{data,items,1,cost_change_percent}',
    (SELECT count(*) FROM public.purchases),
    pg_temp.pu_ref_cost((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'))),
  (r.j #>> '{data,items,0,current_reference_cost}')::BIGINT = 9000
  AND (r.j #>> '{data,items,0,cost_change_percent}')::NUMERIC = 4.89
  AND r.j #>> '{data,items,1,current_reference_cost}' IS NULL
  AND r.j #>> '{data,items,1,cost_change_percent}' IS NULL
  AND (SELECT count(*) FROM public.purchases)::TEXT = (SELECT value FROM _pu_values WHERE key = 'base_total')
  AND pg_temp.pu_ref_cost((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras')) = 9000)
FROM r;

-- Pembelian tunai (supplier tetap, lunas penuh).
INSERT INTO _pu_values (key, value)
SELECT 'tunai_result', r::TEXT
FROM (SELECT public.purchase_create(
  (SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, 'INV-001',
  'WAREHOUSE', NULL,
  jsonb_build_array(
    pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_karung'), '2', '240000'),
    pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_telur'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_pcs'), '10', '2850')
  ),
  8500, 500000, 'CASH', 'nota tunai pertama',
  (SELECT value::UUID FROM _pu_values WHERE key = 'k_tunai')) AS r) x;
INSERT INTO _pu_docs (label, purchase_id, doc_number)
SELECT 'tunai', (value::JSONB #>> '{data,purchase_id}')::UUID, value::JSONB #>> '{data,doc_number}'
FROM _pu_values WHERE key = 'tunai_result';

SELECT pg_temp.catat(12, 'Pembelian tunai tersimpan PAID dengan nomor berperiode Jakarta',
  'ok=true; doc=PUR-<period>-NNN; PAID; paid=total=500000',
  format('ok=%s doc=%s status=%s paid=%s total=%s',
    (SELECT value::JSONB ->> 'ok' FROM _pu_values WHERE key = 'tunai_result'),
    (SELECT doc_number FROM _pu_docs WHERE label = 'tunai'),
    (SELECT value::JSONB #>> '{data,payment_status}' FROM _pu_values WHERE key = 'tunai_result'),
    (SELECT value::JSONB #>> '{data,paid_total}' FROM _pu_values WHERE key = 'tunai_result'),
    (SELECT value::JSONB #>> '{data,total}' FROM _pu_values WHERE key = 'tunai_result')),
  (SELECT value::JSONB ->> 'ok' FROM _pu_values WHERE key = 'tunai_result') = 'true'
  AND (SELECT doc_number FROM _pu_docs WHERE label = 'tunai')
      ~ ('^PUR-' || (SELECT value FROM _pu_values WHERE key = 'period') || '-[0-9]{3,}$')
  AND (SELECT value::JSONB #>> '{data,payment_status}' FROM _pu_values WHERE key = 'tunai_result') = 'PAID'
  AND (SELECT value::JSONB #>> '{data,paid_total}' FROM _pu_values WHERE key = 'tunai_result') = '500000'
  AND (SELECT value::JSONB #>> '{data,total}' FROM _pu_values WHERE key = 'tunai_result') = '500000');

SELECT pg_temp.catat(13, 'Stok pembelian bertambah di Gudang dengan batch PURCHASE dan movement ber-reference',
  'batch Beras baru saldo 50; Telur 10; movement PURCHASE ref=PURCHASE/<id>; source_ref=doc',
  q.aktual, q.ok)
FROM (
  SELECT format('beras_new=%s telur=%s moves=%s src=%s cost=%s',
    (SELECT bal.quantity FROM public.purchase_items i
      JOIN public.inventory_batch_balances bal ON bal.batch_id = i.batch_id
      WHERE i.purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')
        AND i.product_id = (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')),
    (SELECT bal.quantity FROM public.purchase_items i
      JOIN public.inventory_batch_balances bal ON bal.batch_id = i.batch_id
      WHERE i.purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')
        AND i.product_id = (SELECT value::UUID FROM _pu_values WHERE key = 'p_telur')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')),
    (SELECT count(*) FROM public.stock_movements m
      WHERE m.reference_type = 'PURCHASE'
        AND m.reference_id = (SELECT purchase_id::TEXT FROM _pu_docs WHERE label = 'tunai')
        AND m.movement_type = 'PURCHASE'),
    (SELECT b.source_ref FROM public.purchase_items i
      JOIN public.inventory_batches b ON b.id = i.batch_id
      WHERE i.purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai') LIMIT 1),
    (SELECT i.unit_cost FROM public.purchase_items i
      WHERE i.purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')
        AND i.product_id = (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'))) AS aktual,
    (SELECT bal.quantity FROM public.purchase_items i
      JOIN public.inventory_batch_balances bal ON bal.batch_id = i.batch_id
      WHERE i.purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')
        AND i.product_id = (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 50
    AND (SELECT bal.quantity FROM public.purchase_items i
      JOIN public.inventory_batch_balances bal ON bal.batch_id = i.batch_id
      WHERE i.purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')
        AND i.product_id = (SELECT value::UUID FROM _pu_values WHERE key = 'p_telur')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE')) = 10
    AND (SELECT count(*) FROM public.stock_movements m
      WHERE m.reference_type = 'PURCHASE'
        AND m.reference_id = (SELECT purchase_id::TEXT FROM _pu_docs WHERE label = 'tunai')
        AND m.movement_type = 'PURCHASE') = 2
    AND (SELECT b.source_ref FROM public.purchase_items i
      JOIN public.inventory_batches b ON b.id = i.batch_id
      WHERE i.purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai') LIMIT 1)
        = (SELECT doc_number FROM _pu_docs WHERE label = 'tunai')
    AND EXISTS (SELECT 1 FROM public.inventory_batches b
      JOIN public.purchase_items i ON i.batch_id = b.id
      WHERE i.purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')
        AND b.source = 'PURCHASE')
    AND (SELECT i.unit_cost FROM public.purchase_items i
      WHERE i.purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')
        AND i.product_id = (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras')) = 9440 AS ok
) q;

SELECT pg_temp.catat(14, 'Modal acuan diperbarui ke HPP terbaru dengan audit PEMBELIAN',
  'Beras=9440 Telur=2802; audit PEMBELIAN <doc> ada',
  format('beras=%s telur=%s audit=%s',
    pg_temp.pu_ref_cost((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras')),
    pg_temp.pu_ref_cost((SELECT value::UUID FROM _pu_values WHERE key = 'p_telur')),
    pg_temp.pu_audit_count((SELECT doc_number FROM _pu_docs WHERE label = 'tunai'))),
  pg_temp.pu_ref_cost((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras')) = 9440
  AND pg_temp.pu_ref_cost((SELECT value::UUID FROM _pu_values WHERE key = 'p_telur')) = 2802
  AND pg_temp.pu_audit_count((SELECT doc_number FROM _pu_docs WHERE label = 'tunai')) >= 2);

SELECT pg_temp.catat(15, 'Pembayaran awal tunai tercatat sebagai baris pertama',
  '1 pembayaran 500000 CASH untuk dokumen tunai',
  format('n=%s amt=%s method=%s',
    (SELECT count(*) FROM public.supplier_payments WHERE purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')),
    (SELECT amount FROM public.supplier_payments WHERE purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')),
    (SELECT method FROM public.supplier_payments WHERE purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai'))),
  (SELECT count(*) FROM public.supplier_payments WHERE purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')) = 1
  AND (SELECT amount FROM public.supplier_payments WHERE purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')) = 500000
  AND (SELECT method FROM public.supplier_payments WHERE purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')) = 'CASH');

SELECT pg_temp.catat(16, 'Nilai persediaan fixture bertambah tepat total dikurangi rounding_diff',
  'delta nilai tunai = 500020',
  format('delta=%s',
    (SELECT COALESCE(SUM(bal.quantity * b.unit_cost), 0)
      FROM public.inventory_batch_balances bal
      JOIN public.inventory_batches b ON b.id = bal.batch_id
      WHERE b.product_id IN (
        (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'p_kecap'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'p_telur')))
    - (SELECT value::NUMERIC FROM _pu_values WHERE key = 'value_before')),
  (SELECT COALESCE(SUM(bal.quantity * b.unit_cost), 0)
      FROM public.inventory_batch_balances bal
      JOIN public.inventory_batches b ON b.id = bal.batch_id
      WHERE b.product_id IN (
        (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'p_kecap'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'p_telur')))
    - (SELECT value::NUMERIC FROM _pu_values WHERE key = 'value_before') = 500020);

-- Replay idempotensi tunai.
WITH r AS (
  SELECT public.purchase_create(
    (SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, 'INV-001',
    'WAREHOUSE', NULL,
    jsonb_build_array(
      pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'u_karung'), '2', '240000'),
      pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_telur'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'u_pcs'), '10', '2850')
    ),
    8500, 500000, 'CASH', 'nota tunai pertama',
    (SELECT value::UUID FROM _pu_values WHERE key = 'k_tunai')) AS j
)
SELECT pg_temp.catat(17, 'Replay pembelian tunai mengembalikan dokumen sama',
  'doc sama; jumlah dokumen tetap baseline+1',
  format('doc=%s same=%s delta=%s',
    r.j #>> '{data,doc_number}',
    (r.j #>> '{data,doc_number}') = (SELECT doc_number FROM _pu_docs WHERE label = 'tunai'),
    (SELECT count(*) FROM public.purchases) - (SELECT value::INT FROM _pu_values WHERE key = 'base_total')),
  (r.j #>> '{data,doc_number}') = (SELECT doc_number FROM _pu_docs WHERE label = 'tunai')
  AND (r.j #>> '{data,purchase_id}') = (SELECT purchase_id::TEXT FROM _pu_docs WHERE label = 'tunai')
  AND (SELECT count(*) FROM public.purchases) - (SELECT value::INT FROM _pu_values WHERE key = 'base_total') = 1)
FROM r;

SELECT pg_temp.catat_rpc(18, 'Key sama payload beda pada pembelian -> IDE01', '{ok:false, IDE01}',
  public.purchase_create(
    (SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, 'INV-001',
    'WAREHOUSE', NULL,
    jsonb_build_array(
      pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'u_karung'), '2', '240000'),
      pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_telur'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'u_pcs'), '10', '2850')
    ),
    8500, 499999, 'CASH', 'nota tunai pertama',
    (SELECT value::UUID FROM _pu_values WHERE key = 'k_tunai')), 'IDE01');

-- Pembelian tempo (supplier tetap, bayar 0).
INSERT INTO _pu_values (key, value)
SELECT 'tempo_result', r::TEXT
FROM (SELECT public.purchase_create(
  (SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL,
  'WAREHOUSE', NULL,
  jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_kecap'),
    (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '3', '22000')),
  0, 0, NULL, NULL,
  (SELECT value::UUID FROM _pu_values WHERE key = 'k_tempo')) AS r) x;
INSERT INTO _pu_docs (label, purchase_id, doc_number)
SELECT 'tempo', (value::JSONB #>> '{data,purchase_id}')::UUID, value::JSONB #>> '{data,doc_number}'
FROM _pu_values WHERE key = 'tempo_result';

SELECT pg_temp.catat(19, 'Pembelian tempo UNPAID tanpa baris pembayaran; nomor berurutan',
  'UNPAID; paid=0 remaining=66000; suffix=+1 dari tunai; payments=0',
  format('status=%s paid=%s rem=%s seq=%s pays=%s',
    (SELECT value::JSONB #>> '{data,payment_status}' FROM _pu_values WHERE key = 'tempo_result'),
    (SELECT value::JSONB #>> '{data,paid_total}' FROM _pu_values WHERE key = 'tempo_result'),
    (SELECT value::JSONB #>> '{data,remaining}' FROM _pu_values WHERE key = 'tempo_result'),
    split_part((SELECT doc_number FROM _pu_docs WHERE label = 'tempo'), '-', 3)::INT
      - split_part((SELECT doc_number FROM _pu_docs WHERE label = 'tunai'), '-', 3)::INT,
    (SELECT count(*) FROM public.supplier_payments WHERE purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tempo'))),
  (SELECT value::JSONB #>> '{data,payment_status}' FROM _pu_values WHERE key = 'tempo_result') = 'UNPAID'
  AND (SELECT value::JSONB #>> '{data,paid_total}' FROM _pu_values WHERE key = 'tempo_result') = '0'
  AND (SELECT value::JSONB #>> '{data,remaining}' FROM _pu_values WHERE key = 'tempo_result') = '66000'
  AND split_part((SELECT doc_number FROM _pu_docs WHERE label = 'tempo'), '-', 3)::INT
      = split_part((SELECT doc_number FROM _pu_docs WHERE label = 'tunai'), '-', 3)::INT + 1
  AND (SELECT count(*) FROM public.supplier_payments WHERE purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tempo')) = 0);

-- Pembelian sebagian (supplier tetap): PARTIAL, modal Kecap terbaru menang.
INSERT INTO _pu_values (key, value)
SELECT 'partial_result', r::TEXT
FROM (SELECT public.purchase_create(
  (SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, 'INV-002',
  'STORE', NULL,
  jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_kecap'),
    (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '23000')),
  0, 10000, 'TRANSFER', NULL,
  (SELECT value::UUID FROM _pu_values WHERE key = 'k_partial')) AS r) x;
INSERT INTO _pu_docs (label, purchase_id, doc_number)
SELECT 'partial', (value::JSONB #>> '{data,purchase_id}')::UUID, value::JSONB #>> '{data,doc_number}'
FROM _pu_values WHERE key = 'partial_result';

SELECT pg_temp.catat(20, 'Pembelian sebagian PARTIAL di Toko; modal acuan terbaru menang',
  'PARTIAL paid=10000 remaining=13000; batch di Toko; ref Kecap=23000',
  format('status=%s paid=%s rem=%s seq=%s ref=%s balST=%s',
    (SELECT value::JSONB #>> '{data,payment_status}' FROM _pu_values WHERE key = 'partial_result'),
    (SELECT value::JSONB #>> '{data,paid_total}' FROM _pu_values WHERE key = 'partial_result'),
    (SELECT value::JSONB #>> '{data,remaining}' FROM _pu_values WHERE key = 'partial_result'),
    split_part((SELECT doc_number FROM _pu_docs WHERE label = 'partial'), '-', 3)::INT
      - split_part((SELECT doc_number FROM _pu_docs WHERE label = 'tempo'), '-', 3)::INT,
    pg_temp.pu_ref_cost((SELECT value::UUID FROM _pu_values WHERE key = 'p_kecap')),
    (SELECT bal.quantity FROM public.purchase_items i
      JOIN public.inventory_batch_balances bal ON bal.batch_id = i.batch_id
      WHERE i.purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'partial')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE'))),
  (SELECT value::JSONB #>> '{data,payment_status}' FROM _pu_values WHERE key = 'partial_result') = 'PARTIAL'
  AND (SELECT value::JSONB #>> '{data,paid_total}' FROM _pu_values WHERE key = 'partial_result') = '10000'
  AND (SELECT value::JSONB #>> '{data,remaining}' FROM _pu_values WHERE key = 'partial_result') = '13000'
  AND split_part((SELECT doc_number FROM _pu_docs WHERE label = 'partial'), '-', 3)::INT
      = split_part((SELECT doc_number FROM _pu_docs WHERE label = 'tempo'), '-', 3)::INT + 1
  AND pg_temp.pu_ref_cost((SELECT value::UUID FROM _pu_values WHERE key = 'p_kecap')) = 23000
  AND (SELECT bal.quantity FROM public.purchase_items i
      JOIN public.inventory_batch_balances bal ON bal.batch_id = i.batch_id
      WHERE i.purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'partial')
        AND bal.location_id = (SELECT id FROM public.stock_locations WHERE code = 'STORE')) = 1);

-- Supplier sementara wajib lunas penuh: tunai OK (di Toko), tempo ditolak.
INSERT INTO _pu_values (key, value)
SELECT 'sementara_result', r::TEXT
FROM (SELECT public.purchase_create(
  NULL, (SELECT value FROM _pu_values WHERE key = 'prefix') || ' Sumber Sementara', 'NT-01',
  'STORE', NULL,
  jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
    (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '2', '10000')),
  0, 20000, 'CASH', NULL,
  (SELECT value::UUID FROM _pu_values WHERE key = 'k_sementara')) AS r) x;
INSERT INTO _pu_docs (label, purchase_id, doc_number)
SELECT 'sementara', (value::JSONB #>> '{data,purchase_id}')::UUID, value::JSONB #>> '{data,doc_number}'
FROM _pu_values WHERE key = 'sementara_result';

SELECT pg_temp.catat(21, 'Supplier sementara lunas penuh tersimpan PAID tanpa supplier_id',
  'ok=true; PAID; supplier_id null; nama sementara tersimpan',
  format('ok=%s status=%s sup_id=%s sup_name=%s',
    (SELECT value::JSONB ->> 'ok' FROM _pu_values WHERE key = 'sementara_result'),
    (SELECT value::JSONB #>> '{data,payment_status}' FROM _pu_values WHERE key = 'sementara_result'),
    (SELECT supplier_id FROM public.purchases WHERE id = (SELECT purchase_id FROM _pu_docs WHERE label = 'sementara')),
    (SELECT supplier_name FROM public.purchases WHERE id = (SELECT purchase_id FROM _pu_docs WHERE label = 'sementara'))),
  (SELECT value::JSONB ->> 'ok' FROM _pu_values WHERE key = 'sementara_result') = 'true'
  AND (SELECT value::JSONB #>> '{data,payment_status}' FROM _pu_values WHERE key = 'sementara_result') = 'PAID'
  AND (SELECT supplier_id FROM public.purchases WHERE id = (SELECT purchase_id FROM _pu_docs WHERE label = 'sementara')) IS NULL
  AND (SELECT supplier_name FROM public.purchases WHERE id = (SELECT purchase_id FROM _pu_docs WHERE label = 'sementara'))
      = (SELECT value FROM _pu_values WHERE key = 'prefix') || ' Sumber Sementara');

SELECT pg_temp.catat_rpc(22, 'Supplier sementara tempo ditolak MD02', '{ok:false, MD02}',
  public.purchase_create(NULL, 'Sumber Tempo Uji', NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_kecap'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '22000')),
    0, 0, NULL, NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(23, 'Supplier sementara sebagian ditolak MD02', '{ok:false, MD02}',
  public.purchase_create(NULL, 'Sumber Sebagian Uji', NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_kecap'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '22000')),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'MD02');

-- Validasi create (sebagai ADMIN). Item dasar valid: Beras kg 1 @ 10000.
SELECT pg_temp.catat_rpc(24, 'Supplier ganda (id dan nama) -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), 'Nama Ganda Uji',
    NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(25, 'Supplier kosong (id dan nama null) -> MD02', '{ok:false, MD02}',
  public.purchase_create(NULL, NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(26, 'Nama supplier sementara 121 karakter -> MD02', '{ok:false, MD02}',
  public.purchase_create(NULL, repeat('x', 121), NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(27, 'Supplier tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.purchase_create(gen_random_uuid(), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'MD03');
SELECT pg_temp.catat_rpc(28, 'Supplier tidak aktif -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_inactive'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(29, 'Lokasi tidak dikenal -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'SIDEWAYS', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(30, 'Tanggal pembelian masa depan -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE',
    ((now() AT TIME ZONE 'Asia/Jakarta')::DATE + 1),
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(31, 'Items kosong -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    '[]'::JSONB, 0, 0, NULL, NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(32, 'Produk dobel dalam satu nota -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(
      pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000'),
      pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'u_karung'), '1', '240000')),
    0, 250000, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(33, 'Produk tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item(gen_random_uuid(),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'MD03');
SELECT pg_temp.catat_rpc(34, 'Produk nonaktif -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_inactive'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(35, 'Kuantitas 0 -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '0', '10000')),
    0, 0, NULL, NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(36, 'Kuantitas 4 desimal -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1.2345', '10000')),
    0, 12345, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(37, 'Pecahan pada satuan bulat -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_telur'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_pcs'), '1.5', '2850')),
    0, 4275, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(38, 'Harga beli negatif -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      'unit_id', (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'),
      'quantity', 1, 'unit_price', -5)),
    0, 0, NULL, NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(39, 'Harga beli desimal -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(jsonb_build_object(
      'product_id', (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      'unit_id', (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'),
      'quantity', 1, 'unit_price', 10.5)),
    0, 0, NULL, NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(40, 'Satuan tanpa konversi untuk produk -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_pcs'), '1', '10000')),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(41, 'Konversi menghasilkan >3 desimal -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_ons'), '3', '10000')),
    0, 30000, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(42, 'Kedaluwarsa sudah lewat -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000',
      ((now() AT TIME ZONE 'Asia/Jakarta')::DATE - 1)::TEXT)),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(43, 'Diskon sama dengan subtotal -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    10000, 0, NULL, NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(44, 'Diskon negatif -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    -1, 10000, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(45, 'Bayar awal melebihi total -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10001, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(46, 'Bayar awal tanpa metode -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, NULL, NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(47, 'Bayar awal negatif -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, -5, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(48, 'Nomor nota >60 karakter -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, repeat('x', 61), 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(49, 'Catatan >500 karakter -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, 'CASH', repeat('x', 501), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(50, 'Idempotency key NULL -> MD02', '{ok:false, MD02}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, 'CASH', NULL, NULL), 'MD02');
SELECT pg_temp.catat_rpc(51, 'Preview diskon >= subtotal -> MD02', '{ok:false, MD02}',
  public.purchase_preview(jsonb_build_array(
    pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')), 10000), 'MD02');

-- Atomik: campuran valid + tidak valid tidak menulis apa pun.
INSERT INTO _pu_values (key, value)
SELECT 'atomic_batches_before', count(*)::TEXT FROM public.inventory_batches
WHERE product_id = (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras');
WITH r AS (
  SELECT public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(
      pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000'),
      pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_telur'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'u_pcs'), '0', '2850')),
    0, 12850, 'CASH', NULL, (SELECT value::UUID FROM _pu_values WHERE key = 'k_atomic')) AS j
)
SELECT pg_temp.catat(52, 'Campuran valid+tidak valid atomik batal semua',
  'MD02; dokumen tetap baseline+4; batch Beras tetap; modal Beras tetap 10000',
  format('code=%s delta_doc=%s batch_delta=%s ref=%s',
    r.j #>> '{error,code}',
    (SELECT count(*) FROM public.purchases) - (SELECT value::INT FROM _pu_values WHERE key = 'base_total'),
    (SELECT count(*) FROM public.inventory_batches
      WHERE product_id = (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'))
      - (SELECT value::INT FROM _pu_values WHERE key = 'atomic_batches_before'),
    pg_temp.pu_ref_cost((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'))),
  r.j #>> '{error,code}' = 'MD02'
  AND (SELECT count(*) FROM public.purchases) - (SELECT value::INT FROM _pu_values WHERE key = 'base_total') = 4
  AND (SELECT count(*) FROM public.inventory_batches
      WHERE product_id = (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'))
      = (SELECT value::INT FROM _pu_values WHERE key = 'atomic_batches_before')
  AND pg_temp.pu_ref_cost((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras')) = 10000)
FROM r;

-- Daftar: counts selisih baseline dan filter (sebelum perubahan GUC di bagian akhir).
SELECT pg_temp.catat(53, 'Counts daftar sebagai selisih baseline',
  'all+4 unpaid+1 partial+1 paid+2',
  format('all=%s/%s unpaid=%s/%s partial=%s/%s paid=%s/%s total_delta=%s',
    r #>> '{data,counts,all}', (SELECT value FROM _pu_values WHERE key = 'base_all'),
    r #>> '{data,counts,unpaid}', (SELECT value FROM _pu_values WHERE key = 'base_unpaid'),
    r #>> '{data,counts,partial}', (SELECT value FROM _pu_values WHERE key = 'base_partial'),
    r #>> '{data,counts,paid}', (SELECT value FROM _pu_values WHERE key = 'base_paid'),
    (r #>> '{data,total}')::INT - (SELECT value::INT FROM _pu_values WHERE key = 'base_total')),
  (r #>> '{data,counts,all}')::INT - (SELECT value::INT FROM _pu_values WHERE key = 'base_all') = 4
  AND (r #>> '{data,counts,unpaid}')::INT - (SELECT value::INT FROM _pu_values WHERE key = 'base_unpaid') = 1
  AND (r #>> '{data,counts,partial}')::INT - (SELECT value::INT FROM _pu_values WHERE key = 'base_partial') = 1
  AND (r #>> '{data,counts,paid}')::INT - (SELECT value::INT FROM _pu_values WHERE key = 'base_paid') = 2
  AND (r #>> '{data,total}')::INT - (SELECT value::INT FROM _pu_values WHERE key = 'base_total') = 4)
FROM (SELECT public.purchase_list(NULL, NULL, 'ALL', NULL, NULL, 200, 0) AS r) x;

SELECT pg_temp.catat(54, 'Filter daftar per status/supplier/cari/tanggal',
  'PAID memuat tunai+sementara; supplier aktif=3; cari INV-001=1; tanggal depan=baseline',
  format('paid_tunai=%s paid_sem=%s sup=%s inv=%s future_delta=%s',
    EXISTS (SELECT 1 FROM jsonb_array_elements(p #> '{data,items}') i
      WHERE i->>'doc_number' = (SELECT doc_number FROM _pu_docs WHERE label = 'tunai')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(p #> '{data,items}') i
      WHERE i->>'doc_number' = (SELECT doc_number FROM _pu_docs WHERE label = 'sementara')),
    (SELECT total FROM (SELECT public.purchase_list(NULL, (SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), 'ALL', NULL, NULL, 200, 0) AS s) q
      , LATERAL (SELECT (q.s #>> '{data,total}')::INT AS total) t) ,
    (SELECT i #>> '{data,total}' FROM (SELECT public.purchase_list('INV-001', NULL, 'ALL', NULL, NULL, 200, 0) AS i) qi),
    (SELECT count(*) FROM public.purchases
      WHERE purchase_date > (now() AT TIME ZONE 'Asia/Jakarta')::DATE)),
  EXISTS (SELECT 1 FROM jsonb_array_elements(p #> '{data,items}') i
      WHERE i->>'doc_number' = (SELECT doc_number FROM _pu_docs WHERE label = 'tunai'))
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(p #> '{data,items}') i
      WHERE i->>'doc_number' = (SELECT doc_number FROM _pu_docs WHERE label = 'sementara'))
  AND (SELECT (s #>> '{data,total}')::INT FROM (SELECT public.purchase_list(NULL, (SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), 'ALL', NULL, NULL, 200, 0) AS s) q)
      - (SELECT value::INT FROM _pu_values WHERE key = 'base_sup_total') = 3
  AND (SELECT (i #>> '{data,total}')::INT FROM (SELECT public.purchase_list('INV-001', NULL, 'ALL', NULL, NULL, 200, 0) AS i) qi) = 1
  AND (SELECT (f #>> '{data,total}')::INT FROM (SELECT public.purchase_list(NULL, NULL, 'ALL',
        ((now() AT TIME ZONE 'Asia/Jakarta')::DATE + 1), NULL, 200, 0) AS f) qf) = 0)
FROM (SELECT public.purchase_list(NULL, NULL, 'PAID', NULL, NULL, 200, 0) AS p) x;

SELECT pg_temp.catat(55, 'Paginasi daftar konsisten',
  'limit1 items=1 total=baseline+4',
  format('items=%s delta=%s',
    jsonb_array_length(r #> '{data,items}'),
    (r #>> '{data,total}')::INT - (SELECT value::INT FROM _pu_values WHERE key = 'base_total')),
  jsonb_array_length(r #> '{data,items}') = 1
  AND (r #>> '{data,total}')::INT - (SELECT value::INT FROM _pu_values WHERE key = 'base_total') = 4)
FROM (SELECT public.purchase_list(NULL, NULL, 'ALL', NULL, NULL, 1, 0) AS r) x;

SELECT pg_temp.catat_rpc(56, 'Daftar status bayar tidak dikenal -> MD02', '{ok:false, MD02}',
  public.purchase_list(NULL, NULL, 'BROKEN', NULL, NULL, 50, 0), 'MD02');
SELECT pg_temp.catat_rpc(57, 'Daftar limit 0 -> MD02', '{ok:false, MD02}',
  public.purchase_list(NULL, NULL, 'ALL', NULL, NULL, 0, 0), 'MD02');

-- Detail dokumen tunai lengkap.
SELECT pg_temp.catat(58, 'Detail pembelian tunai lengkap',
  'header PAID; item Beras/Telur dengan alokasi & rounding; pembayaran CASH',
  q.aktual, q.ok)
FROM (
  SELECT format('doc=%s status=%s total=%s bnet=%s balloc=%s tround=%s pay=%s/%s',
    r #>> '{data,doc_number}', r #>> '{data,payment_status}', r #>> '{data,total}',
    (SELECT i #>> '{line_net}' FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'product_id' = (SELECT value FROM _pu_values WHERE key = 'p_beras')),
    (SELECT i #>> '{discount_allocated}' FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'product_id' = (SELECT value FROM _pu_values WHERE key = 'p_beras')),
    (SELECT i #>> '{rounding_diff}' FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'product_id' = (SELECT value FROM _pu_values WHERE key = 'p_telur')),
    r #>> '{data,payments,0,amount}', r #>> '{data,payments,0,method}') AS aktual,
    r->>'ok' = 'true'
    AND r #>> '{data,doc_number}' = (SELECT doc_number FROM _pu_docs WHERE label = 'tunai')
    AND r #>> '{data,payment_status}' = 'PAID'
    AND (r #>> '{data,total}')::BIGINT = 500000
    AND (SELECT (i #>> '{line_net}')::BIGINT FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'product_id' = (SELECT value FROM _pu_values WHERE key = 'p_beras')) = 471976
    AND (SELECT (i #>> '{discount_allocated}')::BIGINT FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'product_id' = (SELECT value FROM _pu_values WHERE key = 'p_beras')) = 8024
    AND (SELECT (i #>> '{rounding_diff}')::BIGINT FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'product_id' = (SELECT value FROM _pu_values WHERE key = 'p_telur')) = 4
    AND (r #>> '{data,payments,0,amount}')::BIGINT = 500000
    AND r #>> '{data,payments,0,method}' = 'CASH'
    AND jsonb_array_length(r #> '{data,items}') = 2 AS ok
  FROM (SELECT public.purchase_get((SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')) AS r) x
) q;

SELECT pg_temp.catat_rpc(59, 'Detail pembelian tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.purchase_get(gen_random_uuid()), 'MD03');
SELECT pg_temp.catat_rpc(60, 'Detail purchase_id NULL -> MD02', '{ok:false, MD02}',
  public.purchase_get(NULL::UUID), 'MD02');

-- FIFO: batch pembelian sesudah batch lama (received_at diterima).
-- Fungsi internal tanpa GRANT klien, jadi dipanggil sebagai postgres di sini.
RESET ROLE;
SELECT pg_temp.catat(61, 'FIFO mengambil batch lama sebelum batch pembelian',
  'urutan: old1 dulu, lalu batch tunai',
  q.aktual, q.ok)
FROM (
  SELECT format('ok=%s first_old=%s second_tunai=%s avail=%s',
    (CASE WHEN r->>'ok' = 'true' THEN 'true'
          WHEN r #>> '{error,code}' = 'STK02' THEN 'stk02'
          ELSE 'other' END),
    r #>> '{data,items,0,batch_id}' = (SELECT value FROM _pu_values WHERE key = 'b_old1'),
    r #>> '{data,items,1,batch_id}' = (SELECT i.batch_id::TEXT FROM public.purchase_items i
      WHERE i.purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')
        AND i.product_id = (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras')),
    r #>> '{data,available}') AS aktual,
    r->>'ok' = 'true'
    AND r #>> '{data,items,0,batch_id}' = (SELECT value FROM _pu_values WHERE key = 'b_old1')
    AND (r #>> '{data,items,0,quantity}')::NUMERIC = 5
    AND r #>> '{data,items,1,batch_id}' = (SELECT i.batch_id::TEXT FROM public.purchase_items i
      WHERE i.purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')
        AND i.product_id = (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras')) AS ok
  FROM (SELECT public.fn_stock_fifo_plan(
    (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
    (SELECT id FROM public.stock_locations WHERE code = 'WAREHOUSE'), 15) AS r) x
) q;

-- Otorisasi: KASIER semua RPC; OWNER hanya baca.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _pu_fixture WHERE role_code = 'CASHIER'))::TEXT, true);
SELECT pg_temp.catat_rpc(62, 'KASIR preview ditolak AUTH2', '{ok:false, AUTH2}',
  public.purchase_preview(jsonb_build_array(
    pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')), 0), 'AUTH2');
SELECT pg_temp.catat_rpc(63, 'KASIR create ditolak AUTH2', '{ok:false, AUTH2}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'AUTH2');
SELECT pg_temp.catat_rpc(64, 'KASIR list ditolak AUTH2', '{ok:false, AUTH2}',
  public.purchase_list(NULL, NULL, 'ALL', NULL, NULL, 50, 0), 'AUTH2');
SELECT pg_temp.catat_rpc(65, 'KASIR get ditolak AUTH2', '{ok:false, AUTH2}',
  public.purchase_get((SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')), 'AUTH2');

SELECT pg_temp.catat(66, 'KASIR SELECT langsung tabel pembelian = 0 baris',
  'purchases/items/payments 0 baris untuk kasir',
  format('%s/%s/%s',
    (SELECT count(*) FROM public.purchases),
    (SELECT count(*) FROM public.purchase_items),
    (SELECT count(*) FROM public.supplier_payments)),
  (SELECT count(*) FROM public.purchases) = 0
  AND (SELECT count(*) FROM public.purchase_items) = 0
  AND (SELECT count(*) FROM public.supplier_payments) = 0);

SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _pu_fixture WHERE role_code = 'OWNER'))::TEXT, true);
SELECT pg_temp.catat_rpc(67, 'OWNER preview ditolak AUTH2', '{ok:false, AUTH2}',
  public.purchase_preview(jsonb_build_array(
    pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')), 0), 'AUTH2');
SELECT pg_temp.catat_rpc(68, 'OWNER create ditolak AUTH2', '{ok:false, AUTH2}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'AUTH2');
SELECT pg_temp.catat(69, 'OWNER list dan get boleh',
  'ok=true keduanya',
  format('list=%s get=%s',
    (SELECT public.purchase_list(NULL, NULL, 'ALL', NULL, NULL, 1, 0) ->> 'ok'),
    (SELECT public.purchase_get((SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')) ->> 'ok')),
  (SELECT public.purchase_list(NULL, NULL, 'ALL', NULL, NULL, 1, 0) ->> 'ok') = 'true'
  AND (SELECT public.purchase_get((SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')) ->> 'ok') = 'true');

-- Tanpa login: keempat RPC AUTH1.
SELECT set_config('request.jwt.claims', '', true);
SELECT pg_temp.catat_rpc(70, 'Tanpa login preview -> AUTH1', '{ok:false, AUTH1}',
  public.purchase_preview(jsonb_build_array(
    pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')), 0), 'AUTH1');
SELECT pg_temp.catat_rpc(71, 'Tanpa login create -> AUTH1', '{ok:false, AUTH1}',
  public.purchase_create((SELECT value::UUID FROM _pu_values WHERE key = 'sup_active'), NULL, NULL, 'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.pu_item((SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _pu_values WHERE key = 'u_kg'), '1', '10000')),
    0, 10000, 'CASH', NULL, gen_random_uuid()), 'AUTH1');
SELECT pg_temp.catat_rpc(72, 'Tanpa login list -> AUTH1', '{ok:false, AUTH1}',
  public.purchase_list(NULL, NULL, 'ALL', NULL, NULL, 50, 0), 'AUTH1');
SELECT pg_temp.catat_rpc(73, 'Tanpa login get -> AUTH1', '{ok:false, AUTH1}',
  public.purchase_get((SELECT purchase_id FROM _pu_docs WHERE label = 'tunai')), 'AUTH1');

-- Append-only + kolom bayar hanya lewat GUC internal (sebagai postgres).
RESET ROLE;
DO $frozen1$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.purchases SET note = 'x'
    WHERE id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(74, 'UPDATE purchases kolom lain ditolak', 'append-only', v_blocked, v_blocked);
END;
$frozen1$;
DO $frozen2$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    DELETE FROM public.purchase_items
    WHERE purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(75, 'DELETE purchase_items ditolak', 'append-only', v_blocked, v_blocked);
END;
$frozen2$;
DO $frozen3$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.supplier_payments SET amount = 1
    WHERE purchase_id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tunai');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(76, 'UPDATE supplier_payments ditolak', 'append-only', v_blocked, v_blocked);
END;
$frozen3$;
DO $frozen4$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.purchases SET paid_total = 1
    WHERE id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tempo');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(77, 'UPDATE paid_total langsung tanpa GUC ditolak', '42501', v_blocked, v_blocked);
END;
$frozen4$;

-- Dengan GUC internal, perubahan paid_total yang konsisten diizinkan (jalur 6b).
SELECT set_config('app.purchase_pay', 'on', true);
UPDATE public.purchases
SET paid_total = 1000, payment_status = 'PARTIAL'
WHERE id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tempo');
SELECT set_config('app.purchase_pay', 'off', true);

SELECT pg_temp.catat(78, 'UPDATE paid_total dengan GUC internal yang konsisten diizinkan',
  'tempo menjadi PARTIAL paid=1000',
  format('status=%s paid=%s',
    (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tempo')),
    (SELECT paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tempo'))),
  (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tempo')) = 'PARTIAL'
  AND (SELECT paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tempo')) = 1000);

DO $frozen5$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  PERFORM set_config('app.purchase_pay', 'on', true);
  BEGIN
    UPDATE public.purchases SET payment_status = 'PAID'
    WHERE id = (SELECT purchase_id FROM _pu_docs WHERE label = 'tempo');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM set_config('app.purchase_pay', 'off', true);
  PERFORM pg_temp.catat(79, 'UPDATE status bayar tidak konsisten ditolak walau dengan GUC', 'konsistensi', v_blocked, v_blocked);
END;
$frozen5$;

-- Nilai persediaan akhir: delta dari sebelum pembelian apa pun.
SELECT pg_temp.catat(80, 'Nilai persediaan akhir bertambah tepat sesuai pembelian berhasil',
  'delta = 500020 + 66000 + 23000 + 20000 = 609020',
  format('delta=%s',
    (SELECT COALESCE(SUM(bal.quantity * b.unit_cost), 0)
      FROM public.inventory_batch_balances bal
      JOIN public.inventory_batches b ON b.id = bal.batch_id
      WHERE b.product_id IN (
        (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'p_kecap'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'p_telur')))
    - (SELECT value::NUMERIC FROM _pu_values WHERE key = 'value_before')),
  (SELECT COALESCE(SUM(bal.quantity * b.unit_cost), 0)
      FROM public.inventory_batch_balances bal
      JOIN public.inventory_batches b ON b.id = bal.batch_id
      WHERE b.product_id IN (
        (SELECT value::UUID FROM _pu_values WHERE key = 'p_beras'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'p_kecap'),
        (SELECT value::UUID FROM _pu_values WHERE key = 'p_telur')))
    - (SELECT value::NUMERIC FROM _pu_values WHERE key = 'value_before') = 609020);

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
