-- ============================================================================
-- supabase/verify/supplier_payments_verify.sql
-- Tahap 6b: verifikasi pembayaran utang supplier + daftar utang.
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- Tahan terhadap data lama: awalan unik per jalankan (spv-<uuid>), semua
-- hitungan global dibandingkan sebagai selisih baseline, alokasi diuji pada
-- pembelian fixture supplier fixture saja.
-- Jumlah bayar diterima RPC sebagai BIGINT (tanda tangan 6b), jadi input
-- desimal tidak dapat mencapai RPC dari SQL (PostgreSQL meng-cast sebelum
-- panggilan); yang diuji di sini adalah 0 dan negatif sebagai MD02.
-- Hasil akhir: satu tabel pemeriksaan | hasil_diharapkan | hasil_aktual | lulus.
-- Jumlah baris hasil: 59 pemeriksaan bernomor + 1 RINGKASAN = 60 baris.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut INTEGER PRIMARY KEY,
  pemeriksaan TEXT NOT NULL,
  hasil_diharapkan TEXT NOT NULL,
  hasil_aktual TEXT,
  lulus BOOLEAN
) ON COMMIT DROP;
CREATE TEMP TABLE _sp_fixture (
  role_code TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _sp_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;
CREATE TEMP TABLE _sp_docs (
  label TEXT PRIMARY KEY,
  purchase_id UUID NOT NULL,
  doc_number TEXT NOT NULL
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _sp_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE ON _sp_values TO authenticated;
GRANT INSERT, SELECT ON _sp_docs TO authenticated;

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
CREATE OR REPLACE FUNCTION pg_temp.sp_item(
  p_product UUID,
  p_unit UUID,
  p_quantity TEXT,
  p_unit_price TEXT
)
RETURNS JSONB LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'product_id', p_product,
    'unit_id', p_unit,
    'quantity', p_quantity,
    'unit_price', p_unit_price
  );
$$;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.sp_item(UUID, UUID, TEXT, TEXT) TO authenticated;

-- Kolom payment_group_id dan indeksnya ada; RLS purchases/payments tetap FORCE.
SELECT pg_temp.catat(1, 'Kolom payment_group_id, indeks, dan RLS tetap FORCE',
  'kolom ada; 2 indeks ada; force=true',
  q.aktual, q.ok)
FROM (
  SELECT format('col=%s grp_idx=%s open_idx=%s force=%s/%s',
    EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public'
      AND table_name = 'supplier_payments' AND column_name = 'payment_group_id'),
    to_regclass('public.idx_supplier_payments_group') IS NOT NULL,
    to_regclass('public.idx_purchases_supplier_open') IS NOT NULL,
    (SELECT relforcerowsecurity FROM pg_class WHERE oid = 'public.purchases'::regclass),
    (SELECT relforcerowsecurity FROM pg_class WHERE oid = 'public.supplier_payments'::regclass)) AS aktual,
    EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public'
      AND table_name = 'supplier_payments' AND column_name = 'payment_group_id')
    AND to_regclass('public.idx_supplier_payments_group') IS NOT NULL
    AND to_regclass('public.idx_purchases_supplier_open') IS NOT NULL
    AND (SELECT relforcerowsecurity FROM pg_class WHERE oid = 'public.purchases'::regclass)
    AND (SELECT relforcerowsecurity FROM pg_class WHERE oid = 'public.supplier_payments'::regclass) AS ok
) q;

-- Signature dan ACL kelima RPC pembayaran.
SELECT pg_temp.catat(2, 'Signature/ACL lima RPC pembayaran supplier',
  '5 RPC authenticated; tanpa anon/service_role', q.aktual, q.ok)
FROM (
  SELECT format('rpc=%s', count(*)) AS aktual,
    count(*) = 5 AS ok
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND p.proname IN ('supplier_payment_record', 'supplier_payment_allocate',
      'supplier_payable_summary_list', 'supplier_payable_list', 'supplier_payment_list')
    AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, pg_temp']
    AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
    AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
    AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')
) q
CROSS JOIN (SELECT 1 AS dummy) d
WHERE to_regprocedure('public.supplier_payment_record(uuid,bigint,text,text,uuid)') IS NOT NULL;

-- Tanpa hak tulis langsung ke tabel pembayaran/pembelian.
SELECT pg_temp.catat(3, 'Tanpa hak tulis langsung ke tabel pembelian/pembayaran',
  'write=0', q.aktual, q.ok)
FROM (
  SELECT count(*)::TEXT AS aktual,
    NOT EXISTS (SELECT 1 FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public'
        AND g.table_name IN ('purchases', 'purchase_items', 'supplier_payments')
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE')) AS ok
  FROM information_schema.role_table_grants g
  WHERE g.table_schema = 'public'
    AND g.table_name IN ('purchases', 'purchase_items', 'supplier_payments')
    AND g.grantee IN ('authenticated', 'anon', 'service_role')
    AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE')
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
      VALUES (v_uid, 'spv-' || lower(v_role) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Tahap 6b ' || v_role, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _sp_fixture VALUES (v_role, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

INSERT INTO _sp_values (key, value) VALUES
  ('prefix', 'spv-' || replace(gen_random_uuid()::TEXT, '-', '')),
  ('k_rec1', gen_random_uuid()::TEXT),
  ('k_rec2', gen_random_uuid()::TEXT),
  ('k_alloc1', gen_random_uuid()::TEXT),
  ('k_alloc2', gen_random_uuid()::TEXT);

SELECT pg_temp.catat(4, 'Tiga role fixture aktif',
  'OWNER, ADMIN, CASHIER aktif', q.aktual, q.ok)
FROM (
  SELECT string_agg(role_code, ', ' ORDER BY role_code) AS aktual,
    count(*) = 3 AND bool_and(is_active) AS ok
  FROM public.profiles
  WHERE user_id IN (SELECT user_id FROM _sp_fixture)
) q;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _sp_fixture WHERE role_code = 'ADMIN'))::TEXT, true);

-- Baseline global SEBELUM pembelian fixture (selisih dari nilai ini).
INSERT INTO _sp_values (key, value)
SELECT v.k, v.v
FROM (SELECT public.supplier_payable_summary_list(NULL, 'ALL', 1, 0) AS r) x
CROSS JOIN LATERAL (VALUES
  ('base_outstanding', x.r #>> '{data,totals,total_outstanding}'),
  ('base_open_purchases', x.r #>> '{data,totals,open_purchase_count}')
) v(k, v);
INSERT INTO _sp_values (key, value)
SELECT 'base_payments_total', r #>> '{data,total}'
FROM (SELECT public.supplier_payment_list(NULL, NULL, 1, 0) AS r) x;

INSERT INTO _sp_values (key, value)
SELECT 'u_kg', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sp_values WHERE key = 'prefix') || '-kg', 'Kilogram 6b', true, true, NULL) AS j) q;
INSERT INTO _sp_values (key, value)
SELECT 'u_pcs', j #>> '{data,id}'
FROM (SELECT public.master_unit_upsert((SELECT value FROM _sp_values WHERE key = 'prefix') || '-pcs', 'Pcs 6b', false, true, NULL) AS j) q;
INSERT INTO _sp_values (key, value)
SELECT 'cat', j #>> '{data,id}'
FROM (SELECT public.master_category_upsert((SELECT value FROM _sp_values WHERE key = 'prefix') || '-Cat', NULL, true, NULL) AS j) q;

INSERT INTO _sp_values (key, value)
SELECT 'p_beras', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sp_values WHERE key = 'prefix') || ' Beras', (SELECT value::UUID FROM _sp_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), 5, NULL) AS j) q;
INSERT INTO _sp_values (key, value)
SELECT 'p_telur', j #>> '{data,id}'
FROM (SELECT public.master_product_create((SELECT value FROM _sp_values WHERE key = 'prefix') || ' Telur', (SELECT value::UUID FROM _sp_values WHERE key = 'cat'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'), (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'),
  (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'), 10, NULL) AS j) q;

RESET ROLE;
WITH ins AS (
  INSERT INTO public.suppliers (name, contact_person, phone, address, notes, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sp_values WHERE key = 'prefix') || ' Supplier A', 'Budi', '0812', 'Jakarta', NULL, true,
    (SELECT user_id FROM _sp_fixture WHERE role_code = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE role_code = 'ADMIN'))
  RETURNING id
)
INSERT INTO _sp_values (key, value) SELECT 'sup_a', id::TEXT FROM ins;
WITH ins2 AS (
  INSERT INTO public.suppliers (name, contact_person, phone, address, notes, is_active, created_by, updated_by)
  VALUES ((SELECT value FROM _sp_values WHERE key = 'prefix') || ' Supplier B', NULL, NULL, NULL, NULL, true,
    (SELECT user_id FROM _sp_fixture WHERE role_code = 'ADMIN'),
    (SELECT user_id FROM _sp_fixture WHERE role_code = 'ADMIN'))
  RETURNING id
)
INSERT INTO _sp_values (key, value) SELECT 'sup_b', id::TEXT FROM ins2;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _sp_fixture WHERE role_code = 'ADMIN'))::TEXT, true);

SELECT pg_temp.catat(5, 'Fixture satuan/produk/dua supplier siap',
  'semua id terisi',
  format('beras=%s telur=%s supA=%s supB=%s',
    (SELECT value IS NOT NULL FROM _sp_values WHERE key = 'p_beras'),
    (SELECT value IS NOT NULL FROM _sp_values WHERE key = 'p_telur'),
    (SELECT value IS NOT NULL FROM _sp_values WHERE key = 'sup_a'),
    (SELECT value IS NOT NULL FROM _sp_values WHERE key = 'sup_b')),
  (SELECT count(*) FROM _sp_values WHERE key IN ('u_kg','u_pcs','cat','p_beras','p_telur','sup_a','sup_b') AND value IS NOT NULL) = 7);

-- Empat pembelian fixture supplier A: P0 sebagian (tertua), P1/P2 tempo, P3 tempo.
DO $create_purchases$
DECLARE
  v_today DATE := (now() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_res JSONB;
BEGIN
  v_res := public.purchase_create(
    (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a'), NULL, 'INV-P0',
    'WAREHOUSE', (v_today - 20),
    jsonb_build_array(pg_temp.sp_item((SELECT value::UUID FROM _sp_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1', '10000')),
    0, 4000, 'TRANSFER', NULL, gen_random_uuid());
  INSERT INTO _sp_docs VALUES ('p0', (v_res #>> '{data,purchase_id}')::UUID, v_res #>> '{data,doc_number}');

  v_res := public.purchase_create(
    (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a'), NULL, 'INV-P1',
    'WAREHOUSE', (v_today - 10),
    jsonb_build_array(pg_temp.sp_item((SELECT value::UUID FROM _sp_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '2', '10000')),
    0, 0, NULL, NULL, gen_random_uuid());
  INSERT INTO _sp_docs VALUES ('p1', (v_res #>> '{data,purchase_id}')::UUID, v_res #>> '{data,doc_number}');

  v_res := public.purchase_create(
    (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a'), NULL, 'INV-P2',
    'WAREHOUSE', (v_today - 5),
    jsonb_build_array(pg_temp.sp_item((SELECT value::UUID FROM _sp_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1', '15000')),
    0, 0, NULL, NULL, gen_random_uuid());
  INSERT INTO _sp_docs VALUES ('p2', (v_res #>> '{data,purchase_id}')::UUID, v_res #>> '{data,doc_number}');

  v_res := public.purchase_create(
    (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a'), NULL, 'INV-P3',
    'WAREHOUSE', v_today,
    jsonb_build_array(pg_temp.sp_item((SELECT value::UUID FROM _sp_values WHERE key = 'p_telur'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_pcs'), '3', '3000')),
    0, 0, NULL, NULL, gen_random_uuid());
  INSERT INTO _sp_docs VALUES ('p3', (v_res #>> '{data,purchase_id}')::UUID, v_res #>> '{data,doc_number}');

  -- Pembelian supplier sementara lunas (untuk uji record ditolak).
  v_res := public.purchase_create(
    NULL, (SELECT value FROM _sp_values WHERE key = 'prefix') || ' Sementara', 'INV-T',
    'WAREHOUSE', NULL,
    jsonb_build_array(pg_temp.sp_item((SELECT value::UUID FROM _sp_values WHERE key = 'p_beras'),
      (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1', '8000')),
    0, 8000, 'CASH', NULL, gen_random_uuid());
  INSERT INTO _sp_docs VALUES ('temp', (v_res #>> '{data,purchase_id}')::UUID, v_res #>> '{data,doc_number}');
END;
$create_purchases$;

SELECT pg_temp.catat(6, 'Empat pembelian berutang + satu sementara lunas fixture tersimpan',
  'P0 PARTIAL sisa6000; P1/P2/P3 UNPAID; temp PAID',
  format('p0=%s/%s p1=%s p2=%s p3=%s temp=%s',
    (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p0')),
    (SELECT total - paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p0')),
    (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1')),
    (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p2')),
    (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p3')),
    (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'temp'))),
  (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p0')) = 'PARTIAL'
  AND (SELECT total - paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p0')) = 6000
  AND (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1')) = 'UNPAID'
  AND (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p2')) = 'UNPAID'
  AND (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p3')) = 'UNPAID'
  AND (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'temp')) = 'PAID');

-- Pembayaran sebagian pada P1 lalu pelunasan; paid_total = jumlah pembayaran.
INSERT INTO _sp_values (key, value)
SELECT 'rec1_result', r::TEXT
FROM (SELECT public.supplier_payment_record(
  (SELECT purchase_id FROM _sp_docs WHERE label = 'p1'), 5000, 'CASH', 'cicil pertama',
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_rec1')) AS r) x;

SELECT pg_temp.catat(7, 'Bayar sebagian mengurangi utang dan mengubah status PARTIAL',
  'paid=5000 remaining=15000 PARTIAL; payment_group_id NULL',
  format('paid=%s rem=%s status=%s group=%s stored=%s',
    (SELECT value::JSONB #>> '{data,paid_total}' FROM _sp_values WHERE key = 'rec1_result'),
    (SELECT value::JSONB #>> '{data,remaining}' FROM _sp_values WHERE key = 'rec1_result'),
    (SELECT value::JSONB #>> '{data,payment_status}' FROM _sp_values WHERE key = 'rec1_result'),
    (SELECT payment_group_id FROM public.supplier_payments
      WHERE purchase_id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1')),
    (SELECT paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1'))),
  (SELECT value::JSONB ->> 'ok' FROM _sp_values WHERE key = 'rec1_result') = 'true'
  AND (SELECT value::JSONB #>> '{data,paid_total}' FROM _sp_values WHERE key = 'rec1_result') = '5000'
  AND (SELECT value::JSONB #>> '{data,remaining}' FROM _sp_values WHERE key = 'rec1_result') = '15000'
  AND (SELECT value::JSONB #>> '{data,payment_status}' FROM _sp_values WHERE key = 'rec1_result') = 'PARTIAL'
  AND (SELECT payment_group_id FROM public.supplier_payments
      WHERE purchase_id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1')) IS NULL
  AND (SELECT paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1')) = 5000);

WITH r AS (
  SELECT public.supplier_payment_record(
    (SELECT purchase_id FROM _sp_docs WHERE label = 'p1'), 5000, 'CASH', 'cicil pertama',
    (SELECT value::UUID FROM _sp_values WHERE key = 'k_rec1')) AS j
)
SELECT pg_temp.catat(8, 'Replay pembayaran mengembalikan hasil sama tanpa pembayaran ganda',
  'payment_id sama; paid_total tetap 5000; pembayaran P1 tetap 1 baris',
  format('same=%s paid=%s n=%s',
    (r.j #>> '{data,payment_id}') = (SELECT value::JSONB #>> '{data,payment_id}' FROM _sp_values WHERE key = 'rec1_result'),
    (SELECT paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1')),
    (SELECT count(*) FROM public.supplier_payments WHERE purchase_id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1'))),
  (r.j #>> '{data,payment_id}') = (SELECT value::JSONB #>> '{data,payment_id}' FROM _sp_values WHERE key = 'rec1_result')
  AND (SELECT paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1')) = 5000
  AND (SELECT count(*) FROM public.supplier_payments WHERE purchase_id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1')) = 1)
FROM r;

SELECT pg_temp.catat_rpc(9, 'Key sama jumlah beda pada pembayaran -> IDE01', '{ok:false, IDE01}',
  public.supplier_payment_record(
    (SELECT purchase_id FROM _sp_docs WHERE label = 'p1'), 4000, 'CASH', 'cicil pertama',
    (SELECT value::UUID FROM _sp_values WHERE key = 'k_rec1')), 'IDE01');

INSERT INTO _sp_values (key, value)
SELECT 'rec2_result', r::TEXT
FROM (SELECT public.supplier_payment_record(
  (SELECT purchase_id FROM _sp_docs WHERE label = 'p1'), 15000, 'TRANSFER', NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_rec2')) AS r) x;

SELECT pg_temp.catat(10, 'Pelunasan mengubah status PAID sisa nol',
  'PAID; paid_total=20000 = jumlah semua pembayaran P1',
  format('status=%s paid=%s sum=%s n=%s',
    (SELECT value::JSONB #>> '{data,payment_status}' FROM _sp_values WHERE key = 'rec2_result'),
    (SELECT paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1')),
    (SELECT COALESCE(SUM(amount), 0) FROM public.supplier_payments WHERE purchase_id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1')),
    (SELECT count(*) FROM public.supplier_payments WHERE purchase_id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1'))),
  (SELECT value::JSONB #>> '{data,payment_status}' FROM _sp_values WHERE key = 'rec2_result') = 'PAID'
  AND (SELECT paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1')) = 20000
  AND (SELECT COALESCE(SUM(amount), 0) FROM public.supplier_payments WHERE purchase_id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1')) = 20000
  AND (SELECT count(*) FROM public.supplier_payments WHERE purchase_id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1')) = 2);

SELECT pg_temp.catat_rpc(11, 'Bayar pembelian sudah lunas -> MD02', '{ok:false, MD02}',
  public.supplier_payment_record(
    (SELECT purchase_id FROM _sp_docs WHERE label = 'p1'), 1, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(12, 'Bayar pembelian supplier sementara -> MD02', '{ok:false, MD02}',
  public.supplier_payment_record(
    (SELECT purchase_id FROM _sp_docs WHERE label = 'temp'), 1, 'CASH', NULL, gen_random_uuid()), 'MD02');

WITH r AS (
  SELECT public.supplier_payment_record(
    (SELECT purchase_id FROM _sp_docs WHERE label = 'p2'), 15001, 'CASH', NULL, gen_random_uuid()) AS j
)
SELECT pg_temp.catat(13, 'Kelebihan bayar ditolak MD02 memuat sisa utang',
  'MD02; remaining=15000',
  format('code=%s rem=%s paid_stored=%s',
    r.j #>> '{error,code}', r.j #>> '{error,remaining}',
    (SELECT paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p2'))),
  r.j #>> '{error,code}' = 'MD02'
  AND (r.j #>> '{error,remaining}')::BIGINT = 15000
  AND (SELECT paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p2')) = 0)
FROM r;

SELECT pg_temp.catat_rpc(14, 'Jumlah bayar 0 -> MD02', '{ok:false, MD02}',
  public.supplier_payment_record((SELECT purchase_id FROM _sp_docs WHERE label = 'p2'), 0, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(15, 'Jumlah bayar negatif -> MD02', '{ok:false, MD02}',
  public.supplier_payment_record((SELECT purchase_id FROM _sp_docs WHERE label = 'p2'), -100, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(16, 'Metode pembayaran salah -> MD02', '{ok:false, MD02}',
  public.supplier_payment_record((SELECT purchase_id FROM _sp_docs WHERE label = 'p2'), 100, 'QRIS', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(17, 'Pembelian tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.supplier_payment_record(gen_random_uuid(), 100, 'CASH', NULL, gen_random_uuid()), 'MD03');
SELECT pg_temp.catat_rpc(18, 'Purchase_id NULL -> MD02', '{ok:false, MD02}',
  public.supplier_payment_record(NULL::UUID, 100, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(19, 'Catatan pembayaran >500 karakter -> MD02', '{ok:false, MD02}',
  public.supplier_payment_record((SELECT purchase_id FROM _sp_docs WHERE label = 'p2'), 100, 'CASH', repeat('x', 501), gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(20, 'Idempotency key NULL pada record -> MD02', '{ok:false, MD02}',
  public.supplier_payment_record((SELECT purchase_id FROM _sp_docs WHERE label = 'p2'), 100, 'CASH', NULL, NULL), 'MD02');

-- Alokasi tertua dulu: utang tersisa P0 6000, P2 15000, P3 9000 (total 30000).
INSERT INTO _sp_values (key, value)
SELECT 'alloc1_result', r::TEXT
FROM (SELECT public.supplier_payment_allocate(
  (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a'), 20000, 'TRANSFER', 'alokasi pertama',
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_alloc1')) AS r) x;

SELECT pg_temp.catat(21, 'Alokasi tertua dulu: P0 lunas, P2 sebagian, P3 tak tersentuh; grup sama',
  'alloc 2 baris; P0 PAID; P2 remaining=1000 PARTIAL; P3 paid=0; grup sama bukan null',
  format('n=%s p0=%s p2rem=%s p2status=%s p3paid=%s grp_same=%s grp_notnull=%s',
    jsonb_array_length((SELECT value::JSONB #> '{data,allocations}' FROM _sp_values WHERE key = 'alloc1_result')),
    (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p0')),
    (SELECT total - paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p2')),
    (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p2')),
    (SELECT paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p3')),
    (SELECT count(DISTINCT payment_group_id) FROM public.supplier_payments
      WHERE payment_group_id = ((SELECT value::JSONB #>> '{data,payment_group_id}' FROM _sp_values WHERE key = 'alloc1_result')::UUID)),
    (SELECT count(*) FROM public.supplier_payments
      WHERE payment_group_id = ((SELECT value::JSONB #>> '{data,payment_group_id}' FROM _sp_values WHERE key = 'alloc1_result')::UUID))),
  (SELECT value::JSONB ->> 'ok' FROM _sp_values WHERE key = 'alloc1_result') = 'true'
  AND jsonb_array_length((SELECT value::JSONB #> '{data,allocations}' FROM _sp_values WHERE key = 'alloc1_result')) = 2
  AND (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p0')) = 'PAID'
  AND (SELECT total - paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p2')) = 1000
  AND (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p2')) = 'PARTIAL'
  AND (SELECT paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p3')) = 0
  AND (SELECT count(*) FROM public.supplier_payments
      WHERE payment_group_id = ((SELECT value::JSONB #>> '{data,payment_group_id}' FROM _sp_values WHERE key = 'alloc1_result')::UUID)) = 2);

-- Daftar utang supplier A pada tahap ini: hanya P2 dan P3, tertua dulu.
SELECT pg_temp.catat(22, 'Daftar utang supplier tertua dulu dan hanya yang belum lunas',
  'urutan P2 lalu P3; sisa total 10000',
  format('n=%s first=%s second=%s outstanding=%s',
    (SELECT count(*) FROM public.purchases
      WHERE supplier_id = (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a')
        AND total > paid_total),
    (SELECT doc_number FROM public.purchases
      WHERE supplier_id = (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a')
        AND total > paid_total ORDER BY purchase_date, created_at, id LIMIT 1),
    (SELECT doc_number FROM public.purchases
      WHERE supplier_id = (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a')
        AND total > paid_total ORDER BY purchase_date, created_at, id OFFSET 1 LIMIT 1),
    (SELECT COALESCE(SUM(total - paid_total), 0) FROM public.purchases
      WHERE supplier_id = (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a')
        AND total > paid_total)),
  (SELECT id FROM public.purchases
      WHERE supplier_id = (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a')
        AND total > paid_total ORDER BY purchase_date, created_at, id LIMIT 1)
    = (SELECT purchase_id FROM _sp_docs WHERE label = 'p2')
  AND (SELECT id FROM public.purchases
      WHERE supplier_id = (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a')
        AND total > paid_total ORDER BY purchase_date, created_at, id OFFSET 1 LIMIT 1)
    = (SELECT purchase_id FROM _sp_docs WHERE label = 'p3')
  AND (SELECT COALESCE(SUM(total - paid_total), 0) FROM public.purchases
      WHERE supplier_id = (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a')
        AND total > paid_total) = 10000);

WITH r AS (
  SELECT public.supplier_payment_allocate(
    (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a'), 10001, 'CASH', NULL, gen_random_uuid()) AS j
)
SELECT pg_temp.catat(23, 'Alokasi melebihi total utang -> MD02 atomik tanpa perubahan',
  'MD02; total_outstanding=10000; tiga pembelian tetap',
  format('code=%s outstanding=%s p3paid=%s',
    r.j #>> '{error,code}', r.j #>> '{error,total_outstanding}',
    (SELECT paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p3'))),
  r.j #>> '{error,code}' = 'MD02'
  AND (r.j #>> '{error,total_outstanding}')::BIGINT = 10000
  AND (SELECT paid_total FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p3')) = 0
  AND (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p2')) = 'PARTIAL'
  AND (SELECT count(*) FROM public.supplier_payments
      WHERE payment_group_id IS NOT NULL) = 2)
FROM r;

-- Alokasi tepat = total utang melunasi semua.
INSERT INTO _sp_values (key, value)
SELECT 'alloc2_result', r::TEXT
FROM (SELECT public.supplier_payment_allocate(
  (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a'), 10000, 'CASH', NULL,
  (SELECT value::UUID FROM _sp_values WHERE key = 'k_alloc2')) AS r) x;

SELECT pg_temp.catat(24, 'Alokasi tepat total utang melunasi P2 dan P3',
  'keduanya PAID; sisa supplier A nol',
  format('p2=%s p3=%s rem_after=%s n=%s',
    (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p2')),
    (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p3')),
    (SELECT value::JSONB #>> '{data,remaining_total_after}' FROM _sp_values WHERE key = 'alloc2_result'),
    jsonb_array_length((SELECT value::JSONB #> '{data,allocations}' FROM _sp_values WHERE key = 'alloc2_result'))),
  (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p2')) = 'PAID'
  AND (SELECT payment_status FROM public.purchases WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p3')) = 'PAID'
  AND (SELECT value::JSONB #>> '{data,remaining_total_after}' FROM _sp_values WHERE key = 'alloc2_result') = '0'
  AND (SELECT COALESCE(SUM(total - paid_total), 0) FROM public.purchases
      WHERE supplier_id = (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a')) = 0);

SELECT pg_temp.catat_rpc(25, 'Alokasi saat tidak ada utang -> MD02', '{ok:false, MD02}',
  public.supplier_payment_allocate(
    (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a'), 100, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(26, 'Alokasi supplier tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.supplier_payment_allocate(gen_random_uuid(), 100, 'CASH', NULL, gen_random_uuid()), 'MD03');
SELECT pg_temp.catat_rpc(27, 'Alokasi jumlah 0 -> MD02', '{ok:false, MD02}',
  public.supplier_payment_allocate(
    (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a'), 0, 'CASH', NULL, gen_random_uuid()), 'MD02');
SELECT pg_temp.catat_rpc(28, 'Alokasi metode salah -> MD02', '{ok:false, MD02}',
  public.supplier_payment_allocate(
    (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a'), 100, 'QRIS', NULL, gen_random_uuid()), 'MD02');

-- Replay alokasi pertama mengembalikan grup yang sama tanpa pembayaran baru.
WITH r AS (
  SELECT public.supplier_payment_allocate(
    (SELECT value::UUID FROM _sp_values WHERE key = 'sup_a'), 20000, 'TRANSFER', 'alokasi pertama',
    (SELECT value::UUID FROM _sp_values WHERE key = 'k_alloc1')) AS j
)
SELECT pg_temp.catat(29, 'Replay alokasi mengembalikan payment_group_id sama',
  'grup sama; baris grup tetap 2',
  format('same=%s n=%s',
    (r.j #>> '{data,payment_group_id}') = (SELECT value::JSONB #>> '{data,payment_group_id}' FROM _sp_values WHERE key = 'alloc1_result'),
    (SELECT count(*) FROM public.supplier_payments
      WHERE payment_group_id = ((SELECT value::JSONB #>> '{data,payment_group_id}' FROM _sp_values WHERE key = 'alloc1_result')::UUID))),
  (r.j #>> '{data,payment_group_id}') = (SELECT value::JSONB #>> '{data,payment_group_id}' FROM _sp_values WHERE key = 'alloc1_result')
  AND (SELECT count(*) FROM public.supplier_payments
      WHERE payment_group_id = ((SELECT value::JSONB #>> '{data,payment_group_id}' FROM _sp_values WHERE key = 'alloc1_result')::UUID)) = 2)
FROM r;

-- Pembelian tempo supplier kedua untuk ringkasan akhir.
INSERT INTO _sp_values (key, value)
SELECT 'b1_result', r::TEXT
FROM (SELECT public.purchase_create(
  (SELECT value::UUID FROM _sp_values WHERE key = 'sup_b'), NULL, 'INV-B1',
  'WAREHOUSE', NULL,
  jsonb_build_array(pg_temp.sp_item((SELECT value::UUID FROM _sp_values WHERE key = 'p_beras'),
    (SELECT value::UUID FROM _sp_values WHERE key = 'u_kg'), '1', '7000')),
  0, 0, NULL, NULL, gen_random_uuid()) AS r) x;
INSERT INTO _sp_docs (label, purchase_id, doc_number)
SELECT 'b1', (value::JSONB #>> '{data,purchase_id}')::UUID, value::JSONB #>> '{data,doc_number}'
FROM _sp_values WHERE key = 'b1_result';

-- Ringkasan utang: OPEN hanya supplier berutang; totals selisih baseline.
SELECT pg_temp.catat(30, 'Ringkasan OPEN memuat supplier B berutang 7000 dan mengecualikan A lunas',
  'B outstanding=7000 oldest_open terisi; A tidak ada pada OPEN',
  format('b_out=%s b_open=%s a_present=%s delta_outstanding=%s',
    (SELECT i #>> '{total_outstanding}' FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'supplier_id' = (SELECT value FROM _sp_values WHERE key = 'sup_b')),
    (SELECT i #>> '{open_purchase_count}' FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'supplier_id' = (SELECT value FROM _sp_values WHERE key = 'sup_b')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'supplier_id' = (SELECT value FROM _sp_values WHERE key = 'sup_a')),
    (r #>> '{data,totals,total_outstanding}')::BIGINT - (SELECT value::BIGINT FROM _sp_values WHERE key = 'base_outstanding')),
  (SELECT (i #>> '{total_outstanding}')::BIGINT FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'supplier_id' = (SELECT value FROM _sp_values WHERE key = 'sup_b')) = 7000
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{data,items}') i
      WHERE i->>'supplier_id' = (SELECT value FROM _sp_values WHERE key = 'sup_a'))
  AND (r #>> '{data,totals,total_outstanding}')::BIGINT - (SELECT value::BIGINT FROM _sp_values WHERE key = 'base_outstanding') = 7000)
FROM (SELECT public.supplier_payable_summary_list(NULL, 'OPEN', 200, 0) AS r) x;

SELECT pg_temp.catat(31, 'Ringkasan ALL untuk supplier A: lunas penuh dengan total benar',
  'A purchase_count=4 total_paid=54000 outstanding=0',
  format('pc=%s paid=%s out=%s oldest=%s',
    i #>> '{purchase_count}', i #>> '{total_paid}', i #>> '{total_outstanding}', i #>> '{oldest_open_date}'),
  (i #>> '{purchase_count}')::INT = 4
  AND (i #>> '{total_paid}')::BIGINT = 54000
  AND (i #>> '{total_outstanding}')::BIGINT = 0
  AND i #>> '{oldest_open_date}' IS NULL)
FROM (SELECT public.supplier_payable_summary_list(
    (SELECT value FROM _sp_values WHERE key = 'prefix') || ' Supplier A', 'ALL', 200, 0) AS r) x,
  LATERAL (SELECT e FROM jsonb_array_elements(x.r #> '{data,items}') e
    WHERE e->>'supplier_id' = (SELECT value FROM _sp_values WHERE key = 'sup_a') LIMIT 1) q(i);

SELECT pg_temp.catat_rpc(32, 'Status ringkasan tidak dikenal -> MD02', '{ok:false, MD02}',
  public.supplier_payable_summary_list(NULL, 'BROKEN', 50, 0), 'MD02');

-- Daftar utang per supplier.
WITH r AS (
  SELECT public.supplier_payable_list((SELECT value::UUID FROM _sp_values WHERE key = 'sup_b'), 50, 0) AS j
)
SELECT pg_temp.catat(33, 'Daftar utang supplier B memuat pembelian berutangnya',
  'total=1; sisa=7000; summary outstanding=7000',
  format('total=%s rem=%s out=%s',
    r.j #>> '{data,total}',
    r.j #>> '{data,items,0,remaining}',
    r.j #>> '{data,summary,total_outstanding}'),
  (r.j #>> '{data,total}') = '1'
  AND (r.j #>> '{data,items,0,remaining}')::BIGINT = 7000
  AND (r.j #>> '{data,summary,total_outstanding}')::BIGINT = 7000
  AND r.j #>> '{data,items,0,doc_number}' = (SELECT doc_number FROM _sp_docs WHERE label = 'b1'))
FROM r;

WITH r AS (
  SELECT public.supplier_payable_list((SELECT value::UUID FROM _sp_values WHERE key = 'sup_a'), 50, 0) AS j
)
SELECT pg_temp.catat(34, 'Daftar utang supplier A kosong sesudah lunas semua',
  'total=0; outstanding=0',
  format('total=%s out=%s',
    r.j #>> '{data,total}', r.j #>> '{data,summary,total_outstanding}'),
  r.j #>> '{data,total}' = '0'
  AND (r.j #>> '{data,summary,total_outstanding}')::BIGINT = 0)
FROM r;

SELECT pg_temp.catat_rpc(35, 'Daftar utang supplier tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.supplier_payable_list(gen_random_uuid(), 50, 0), 'MD03');
SELECT pg_temp.catat_rpc(36, 'Daftar utang supplier_id NULL -> MD02', '{ok:false, MD02}',
  public.supplier_payable_list(NULL::UUID, 50, 0), 'MD02');

-- Riwayat pembayaran: filter pembelian, supplier, dan global.
WITH r AS (
  SELECT public.supplier_payment_list(NULL, (SELECT purchase_id FROM _sp_docs WHERE label = 'p1'), 50, 0) AS j
)
SELECT pg_temp.catat(37, 'Riwayat pembayaran per pembelian terbaru dulu',
  'total=2; pertama 15000 TRANSFER, lalu 5000 CASH',
  format('total=%s first=%s/%s second=%s/%s',
    r.j #>> '{data,total}',
    r.j #>> '{data,items,0,amount}', r.j #>> '{data,items,0,method}',
    r.j #>> '{data,items,1,amount}', r.j #>> '{data,items,1,method}'),
  (r.j #>> '{data,total}') = '2'
  AND (r.j #>> '{data,items,0,amount}')::BIGINT = 15000
  AND r.j #>> '{data,items,0,method}' = 'TRANSFER'
  AND (r.j #>> '{data,items,1,amount}')::BIGINT = 5000
  AND r.j #>> '{data,items,1,method}' = 'CASH')
FROM r;

WITH r AS (
  SELECT public.supplier_payment_list((SELECT value::UUID FROM _sp_values WHERE key = 'sup_a'), NULL, 200, 0) AS j
)
SELECT pg_temp.catat(38, 'Riwayat pembayaran supplier A memuat awal + lanjutan + alokasi',
  'total=7; ada baris berpayment_group_id',
  format('total=%s with_group=%s',
    r.j #>> '{data,total}',
    (SELECT count(*) FROM jsonb_array_elements(r.j #> '{data,items}') i
      WHERE i->>'payment_group_id' IS NOT NULL)),
  (r.j #>> '{data,total}')::INT = 7
  AND (SELECT count(*) FROM jsonb_array_elements(r.j #> '{data,items}') i
      WHERE i->>'payment_group_id' IS NOT NULL) = 4)
FROM r;

WITH r AS (
  SELECT public.supplier_payment_list(NULL, NULL, 200, 0) AS j
)
SELECT pg_temp.catat(39, 'Riwayat pembayaran global selisih baseline',
  'total = baseline + 8 (7 milik A + 1 awal sementara)',
  format('total=%s delta=%s',
    r.j #>> '{data,total}',
    (r.j #>> '{data,total}')::INT - (SELECT value::INT FROM _sp_values WHERE key = 'base_payments_total')),
  (r.j #>> '{data,total}')::INT - (SELECT value::INT FROM _sp_values WHERE key = 'base_payments_total') = 8)
FROM r;

WITH r AS (
  SELECT public.supplier_payment_list(NULL, NULL, 1, 0) AS j
)
SELECT pg_temp.catat(40, 'Paginasi riwayat pembayaran konsisten',
  'items=1; total=baseline+8',
  format('items=%s delta=%s',
    jsonb_array_length(r.j #> '{data,items}'),
    (r.j #>> '{data,total}')::INT - (SELECT value::INT FROM _sp_values WHERE key = 'base_payments_total')),
  jsonb_array_length(r.j #> '{data,items}') = 1
  AND (r.j #>> '{data,total}')::INT - (SELECT value::INT FROM _sp_values WHERE key = 'base_payments_total') = 8)
FROM r;

SELECT pg_temp.catat_rpc(41, 'Riwayat pembayaran limit 0 -> MD02', '{ok:false, MD02}',
  public.supplier_payment_list(NULL, NULL, 0, 0), 'MD02');

-- Konsistensi akhir: paid_total setiap pembelian fixture = jumlah pembayaran.
RESET ROLE;
SELECT pg_temp.catat(42, 'Konsistensi akhir paid_total = jumlah supplier_payments per pembelian fixture',
  '0 pembelian fixture tidak konsisten',
  format('mismatch=%s checked=%s',
    (SELECT count(*) FROM public.purchases p
      WHERE p.id IN (SELECT purchase_id FROM _sp_docs)
        AND p.paid_total <> COALESCE((SELECT SUM(amount) FROM public.supplier_payments sp WHERE sp.purchase_id = p.id), 0)),
    (SELECT count(*) FROM _sp_docs)),
  (SELECT count(*) FROM public.purchases p
      WHERE p.id IN (SELECT purchase_id FROM _sp_docs)
        AND p.paid_total <> COALESCE((SELECT SUM(amount) FROM public.supplier_payments sp WHERE sp.purchase_id = p.id), 0)) = 0
  AND (SELECT count(*) FROM _sp_docs) = 6);

SET LOCAL ROLE authenticated;

-- Otorisasi KASIER: semua RPC ditolak; tidak bisa SELECT langsung.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _sp_fixture WHERE role_code = 'CASHIER'))::TEXT, true);
SELECT pg_temp.catat_rpc(43, 'KASIR record ditolak AUTH2', '{ok:false, AUTH2}',
  public.supplier_payment_record((SELECT purchase_id FROM _sp_docs WHERE label = 'b1'), 100, 'CASH', NULL, gen_random_uuid()), 'AUTH2');
SELECT pg_temp.catat_rpc(44, 'KASIR allocate ditolak AUTH2', '{ok:false, AUTH2}',
  public.supplier_payment_allocate((SELECT value::UUID FROM _sp_values WHERE key = 'sup_b'), 100, 'CASH', NULL, gen_random_uuid()), 'AUTH2');
SELECT pg_temp.catat_rpc(45, 'KASIR ringkasan utang ditolak AUTH2', '{ok:false, AUTH2}',
  public.supplier_payable_summary_list(NULL, 'OPEN', 50, 0), 'AUTH2');
SELECT pg_temp.catat_rpc(46, 'KASIR daftar utang ditolak AUTH2', '{ok:false, AUTH2}',
  public.supplier_payable_list((SELECT value::UUID FROM _sp_values WHERE key = 'sup_b'), 50, 0), 'AUTH2');
SELECT pg_temp.catat_rpc(47, 'KASIR riwayat bayar ditolak AUTH2', '{ok:false, AUTH2}',
  public.supplier_payment_list(NULL, NULL, 50, 0), 'AUTH2');

SELECT pg_temp.catat(48, 'KASIR SELECT langsung purchases/payments = 0 baris',
  'purchases/payments/items 0 baris untuk kasir',
  format('%s/%s/%s',
    (SELECT count(*) FROM public.purchases),
    (SELECT count(*) FROM public.supplier_payments),
    (SELECT count(*) FROM public.purchase_items)),
  (SELECT count(*) FROM public.purchases) = 0
  AND (SELECT count(*) FROM public.supplier_payments) = 0
  AND (SELECT count(*) FROM public.purchase_items) = 0);

-- Otorisasi OWNER: tulis ditolak, baca boleh.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _sp_fixture WHERE role_code = 'OWNER'))::TEXT, true);
SELECT pg_temp.catat_rpc(49, 'OWNER record ditolak AUTH2', '{ok:false, AUTH2}',
  public.supplier_payment_record((SELECT purchase_id FROM _sp_docs WHERE label = 'b1'), 100, 'CASH', NULL, gen_random_uuid()), 'AUTH2');
SELECT pg_temp.catat_rpc(50, 'OWNER allocate ditolak AUTH2', '{ok:false, AUTH2}',
  public.supplier_payment_allocate((SELECT value::UUID FROM _sp_values WHERE key = 'sup_b'), 100, 'CASH', NULL, gen_random_uuid()), 'AUTH2');
SELECT pg_temp.catat(51, 'OWNER ringkasan/daftar/riwayat boleh',
  'ok=true ketiganya',
  format('summary=%s payable=%s history=%s',
    (SELECT public.supplier_payable_summary_list(NULL, 'OPEN', 1, 0) ->> 'ok'),
    (SELECT public.supplier_payable_list((SELECT value::UUID FROM _sp_values WHERE key = 'sup_b'), 1, 0) ->> 'ok'),
    (SELECT public.supplier_payment_list(NULL, NULL, 1, 0) ->> 'ok')),
  (SELECT public.supplier_payable_summary_list(NULL, 'OPEN', 1, 0) ->> 'ok') = 'true'
  AND (SELECT public.supplier_payable_list((SELECT value::UUID FROM _sp_values WHERE key = 'sup_b'), 1, 0) ->> 'ok') = 'true'
  AND (SELECT public.supplier_payment_list(NULL, NULL, 1, 0) ->> 'ok') = 'true');

-- Tanpa login: kelima RPC AUTH1.
SELECT set_config('request.jwt.claims', '', true);
SELECT pg_temp.catat_rpc(52, 'Tanpa login record -> AUTH1', '{ok:false, AUTH1}',
  public.supplier_payment_record((SELECT purchase_id FROM _sp_docs WHERE label = 'b1'), 100, 'CASH', NULL, gen_random_uuid()), 'AUTH1');
SELECT pg_temp.catat_rpc(53, 'Tanpa login allocate -> AUTH1', '{ok:false, AUTH1}',
  public.supplier_payment_allocate((SELECT value::UUID FROM _sp_values WHERE key = 'sup_b'), 100, 'CASH', NULL, gen_random_uuid()), 'AUTH1');
SELECT pg_temp.catat_rpc(54, 'Tanpa login ringkasan -> AUTH1', '{ok:false, AUTH1}',
  public.supplier_payable_summary_list(NULL, 'OPEN', 50, 0), 'AUTH1');
SELECT pg_temp.catat_rpc(55, 'Tanpa login daftar utang -> AUTH1', '{ok:false, AUTH1}',
  public.supplier_payable_list((SELECT value::UUID FROM _sp_values WHERE key = 'sup_b'), 50, 0), 'AUTH1');
SELECT pg_temp.catat_rpc(56, 'Tanpa login riwayat -> AUTH1', '{ok:false, AUTH1}',
  public.supplier_payment_list(NULL, NULL, 50, 0), 'AUTH1');

-- Append-only dan guard kolom bayar tetap bekerja (sebagai postgres).
RESET ROLE;
DO $frozen1$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.supplier_payments SET amount = 1
    WHERE purchase_id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(57, 'UPDATE supplier_payments ditolak', 'append-only', v_blocked, v_blocked);
END;
$frozen1$;
DO $frozen2$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    DELETE FROM public.supplier_payments
    WHERE purchase_id = (SELECT purchase_id FROM _sp_docs WHERE label = 'p1');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(58, 'DELETE supplier_payments ditolak', 'append-only', v_blocked, v_blocked);
END;
$frozen2$;
DO $frozen3$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.purchases SET paid_total = 1
    WHERE id = (SELECT purchase_id FROM _sp_docs WHERE label = 'b1');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(59, 'UPDATE paid_total langsung tanpa GUC ditolak (guard 6a)', '42501', v_blocked, v_blocked);
END;
$frozen3$;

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
