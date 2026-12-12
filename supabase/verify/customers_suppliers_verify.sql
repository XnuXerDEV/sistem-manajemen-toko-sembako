-- ============================================================================
-- supabase/verify/customers_suppliers_verify.sql
-- Tahap 4c: supplier, pelanggan, catatan, harga khusus, role, dan audit.
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut INTEGER PRIMARY KEY,
  pemeriksaan TEXT NOT NULL,
  hasil_diharapkan TEXT NOT NULL,
  hasil_aktual TEXT,
  lulus BOOLEAN
) ON COMMIT DROP;
CREATE TEMP TABLE _c4_fixture (
  role_code TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _c4_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;
INSERT INTO _c4_values VALUES ('prefix', 'c4v-' || replace(gen_random_uuid()::TEXT, '-', ''));

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _c4_fixture TO authenticated;
GRANT INSERT, SELECT ON _c4_values TO authenticated;

CREATE OR REPLACE FUNCTION pg_temp.catat(
  p_urut INTEGER, p_nama TEXT, p_harap TEXT, p_aktual TEXT, p_lulus BOOLEAN
)
RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO _verifikasi VALUES (p_urut, p_nama, p_harap, p_aktual, p_lulus);
END;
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
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;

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
      VALUES (
        v_uid, 'c4-' || lower(v_role) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid',
        now(), now()
      );
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Tahap 4c ' || v_role, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _c4_fixture VALUES (v_role, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

INSERT INTO _verifikasi
SELECT 1, 'RLS ENABLE dan FORCE untuk lima tabel baru',
  'semua relrowsecurity=true dan relforcerowsecurity=true',
  string_agg(format('%s:%s/%s', c.relname, c.relrowsecurity, c.relforcerowsecurity),
    ', ' ORDER BY c.relname),
  count(*) = 5 AND bool_and(c.relrowsecurity AND c.relforcerowsecurity)
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relname IN ('suppliers','customers','customer_notes',
    'customer_price_rules','customer_price_histories')
  AND c.relkind = 'r';

INSERT INTO _verifikasi
SELECT 2, 'Role tidak memiliki DML langsung pada tabel baru',
  'PUBLIC/anon/authenticated/service_role tidak INSERT/UPDATE/DELETE',
  string_agg(format('%s:%s/%s/%s', t.relname,
    has_table_privilege('authenticated', t.oid, 'INSERT'),
    has_table_privilege('authenticated', t.oid, 'UPDATE'),
    has_table_privilege('authenticated', t.oid, 'DELETE')), '; ' ORDER BY t.relname),
  count(*) = 5 AND bool_and(
    NOT has_table_privilege('authenticated', t.oid, 'INSERT')
    AND NOT has_table_privilege('authenticated', t.oid, 'UPDATE')
    AND NOT has_table_privilege('authenticated', t.oid, 'DELETE')
    AND NOT has_table_privilege('anon', t.oid, 'INSERT')
    AND NOT has_table_privilege('anon', t.oid, 'UPDATE')
    AND NOT has_table_privilege('anon', t.oid, 'DELETE')
  )
  AND NOT EXISTS (
    SELECT 1 FROM information_schema.role_table_grants g
    WHERE g.table_schema = 'public'
      AND g.table_name IN ('suppliers','customers','customer_notes',
        'customer_price_rules','customer_price_histories')
      AND g.grantee IN ('authenticated','anon','service_role')
      AND g.privilege_type IN ('INSERT','UPDATE','DELETE')
  )
FROM pg_class t JOIN pg_namespace n ON n.oid = t.relnamespace
WHERE n.nspname = 'public'
  AND t.relname IN ('suppliers','customers','customer_notes',
    'customer_price_rules','customer_price_histories')
  AND t.relkind = 'r';

INSERT INTO _verifikasi
SELECT 3, 'Privilege SELECT terbatas sesuai role dan tabel',
  'supplier tanpa SELECT; customer/note dan customer price hanya authenticated',
  string_agg(format('%s auth=%s anon=%s service=%s', t.relname,
    has_table_privilege('authenticated', t.oid, 'SELECT'),
    has_table_privilege('anon', t.oid, 'SELECT'),
    has_table_privilege('service_role', t.oid, 'SELECT')), '; ' ORDER BY t.relname),
  count(*) = 5 AND bool_and(
    NOT has_table_privilege('anon', t.oid, 'SELECT')
    AND NOT has_table_privilege('service_role', t.oid, 'SELECT')
    AND CASE WHEN t.relname = 'suppliers'
      THEN NOT has_table_privilege('authenticated', t.oid, 'SELECT')
      ELSE has_table_privilege('authenticated', t.oid, 'SELECT')
    END
  )
FROM pg_class t JOIN pg_namespace n ON n.oid = t.relnamespace
WHERE n.nspname = 'public'
  AND t.relname IN ('suppliers','customers','customer_notes',
    'customer_price_rules','customer_price_histories')
  AND t.relkind = 'r';

INSERT INTO _verifikasi
SELECT 4, 'RPC baru hanya executable authenticated',
  'authenticated EXECUTE; anon/service_role tidak pada 10 RPC Tahap 4c',
  string_agg(p.proname || ':auth=' ||
    has_function_privilege('authenticated', p.oid, 'EXECUTE') ||
    '/anon=' || has_function_privilege('anon', p.oid, 'EXECUTE') ||
    '/service=' || has_function_privilege('service_role', p.oid, 'EXECUTE'),
    ', ' ORDER BY p.proname),
  count(*) = 10 AND bool_and(
    has_function_privilege('authenticated', p.oid, 'EXECUTE')
    AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
    AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')
  )
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
    'master_supplier_upsert','master_supplier_list','master_supplier_get',
    'master_customer_upsert','master_customer_list','master_customer_get',
    'master_customer_note_add','master_customer_price_set',
    'master_customer_price_deactivate','master_customer_price_list'
  );

-- ADMIN-only mutations and fixtures for supplier/customer records.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _c4_fixture WHERE role_code='ADMIN'))::TEXT, true);

WITH created AS MATERIALIZED (
  SELECT public.master_supplier_upsert(
    (SELECT value FROM _c4_values WHERE key='prefix') || ' % supplier',
    'Kontak 4c', '081200000001', NULL, NULL, true
  ) AS result
), saved AS (
  INSERT INTO _c4_values (key, value)
  SELECT 'supplier_percent_id', result #>> '{data,id}' FROM created
  RETURNING key
)
SELECT pg_temp.catat_rpc(10, 'ADMIN membuat supplier bernama literal persen', 'ok=true', created.result)
FROM created CROSS JOIN saved;
WITH created AS MATERIALIZED (
  SELECT public.master_supplier_upsert(
    (SELECT value FROM _c4_values WHERE key='prefix') || ' supplier biasa',
    NULL, NULL, NULL, NULL, true
  ) AS result
), saved AS (
  INSERT INTO _c4_values (key, value)
  SELECT 'supplier_regular_id', result #>> '{data,id}' FROM created
  RETURNING key
)
SELECT pg_temp.catat_rpc(11, 'ADMIN membuat supplier kedua', 'ok=true', created.result)
FROM created CROSS JOIN saved;
SELECT pg_temp.catat_rpc(12, 'Nama supplier beda kapital ditolak MD01', '{ok:false, MD01}', r, 'MD01')
FROM (SELECT public.master_supplier_upsert(
  upper((SELECT value FROM _c4_values WHERE key='prefix') || ' % supplier'),
  NULL, NULL, NULL, NULL, true
) AS r) q;
SELECT pg_temp.catat_rpc(13, 'Nama supplier kosong ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_supplier_upsert('  ', NULL, NULL, NULL, NULL, true) AS r) q;

WITH created AS MATERIALIZED (
  SELECT public.master_customer_upsert(
    (SELECT value FROM _c4_values WHERE key='prefix') || ' Customer',
    '+62 812-3456-7890', NULL, NULL, true
  ) AS result
)
SELECT pg_temp.catat(
  20, 'ADMIN membuat customer dan menormalisasi telepon +62',
  'ok=true; phone_normalized=081234567890; category=UMUM',
  result::TEXT,
  result->>'ok' = 'true'
    AND result #>> '{data,phone_normalized}' = '081234567890'
    AND result #>> '{data,category}' = 'UMUM'
)
FROM created;

SELECT pg_temp.catat(
  21, 'Nomor 628... yang sama ditolak MD01 dengan normalisasi yang benar',
  'error.code=MD01; phone_normalized=081234567890',
  r::TEXT,
  r->>'ok' = 'false' AND r #>> '{error,code}' = 'MD01'
    AND r #>> '{error,phone_normalized}' = '081234567890'
)
FROM (SELECT public.master_customer_upsert(
  (SELECT value FROM _c4_values WHERE key='prefix') || ' Duplicate 62',
  '6281234567890', NULL, 'UMUM', true
) AS r) q;
SELECT pg_temp.catat(
  22, 'Nomor 0812... yang sama ditolak MD01 dengan normalisasi yang benar',
  'error.code=MD01; phone_normalized=081234567890',
  r::TEXT,
  r->>'ok' = 'false' AND r #>> '{error,code}' = 'MD01'
    AND r #>> '{error,phone_normalized}' = '081234567890'
)
FROM (SELECT public.master_customer_upsert(
  (SELECT value FROM _c4_values WHERE key='prefix') || ' Duplicate local',
  '0812 3456 7890', NULL, 'UMUM', true
) AS r) q;
SELECT pg_temp.catat_rpc(23, 'Telepon kosong ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_upsert(
  'empty phone', '  ', NULL, 'UMUM', true
) AS r) q;
SELECT pg_temp.catat_rpc(24, 'Telepon berhuruf ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_upsert(
  'letters phone', '0812abc345', NULL, 'UMUM', true
) AS r) q;
SELECT pg_temp.catat_rpc(25, 'Telepon terlalu pendek ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_upsert(
  'short phone', '081234', NULL, 'UMUM', true
) AS r) q;
SELECT pg_temp.catat_rpc(26, 'Kategori VIP ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_upsert(
  'invalid category', '081234567891', NULL, 'VIP', true
) AS r) q;
SELECT pg_temp.catat_rpc(27, 'ADMIN membuat customer kedua', 'ok=true', r)
FROM (SELECT public.master_customer_upsert(
  (SELECT value FROM _c4_values WHERE key='prefix') || ' Customer B',
  '081234567892', NULL, 'LANGGANAN', true
) AS r) q;
SELECT pg_temp.catat_rpc(28, 'ADMIN membuat customer nonaktif', 'ok=true', r)
FROM (SELECT public.master_customer_upsert(
  (SELECT value FROM _c4_values WHERE key='prefix') || ' Customer Inactive',
  '081234567893', NULL, 'GROSIR', false
) AS r) q;
WITH created AS MATERIALIZED (
  SELECT public.master_customer_upsert(
    'Notes fixture ' || replace(gen_random_uuid()::TEXT, '-', ''),
    '081' || lpad((floor(random() * 100000000)::BIGINT)::TEXT, 8, '0'),
    NULL, NULL, true
  ) AS result
), saved AS (
  INSERT INTO _c4_values (key, value)
  SELECT 'notes_customer_id', result #>> '{data,id}' FROM created
  RETURNING key
)
SELECT pg_temp.catat_rpc(112, 'ADMIN membuat customer khusus fixture urutan catatan', 'ok=true', created.result)
FROM created CROSS JOIN saved;

SELECT pg_temp.catat_rpc(29, 'Supplier id acak menghasilkan MD03', '{ok:false, MD03}', r, 'MD03')
FROM (SELECT public.master_supplier_get(gen_random_uuid()) AS r) q;
SELECT pg_temp.catat_rpc(30, 'Supplier limit 0 menghasilkan MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_supplier_list(NULL, 'ACTIVE', 0, 0) AS r) q;
SELECT pg_temp.catat_rpc(31, 'Supplier limit 201 menghasilkan MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_supplier_list(NULL, 'ACTIVE', 201, 0) AS r) q;
SELECT pg_temp.catat(
  32, 'Pencarian supplier % diperlakukan literal',
  'hanya supplier fixture dengan karakter persen yang ditemukan',
  r::TEXT,
  r->>'ok' = 'true' AND r #>> '{data,total}' = '1'
)
FROM (SELECT public.master_supplier_list(
  (SELECT value FROM _c4_values WHERE key='prefix') || ' %', 'ACTIVE', 50, 0
) AS r) q;

SELECT pg_temp.catat_rpc(33, 'ADMIN menonaktifkan supplier', 'ok=true', r)
FROM (SELECT public.master_supplier_upsert(
  (SELECT value FROM _c4_values WHERE key='prefix') || ' supplier biasa',
  NULL, NULL, NULL, NULL, false,
  (SELECT value::UUID FROM _c4_values WHERE key='supplier_regular_id')
) AS r) q;
SELECT pg_temp.catat(
  34, 'Supplier nonaktif tersembunyi dari list default',
  'total=0',
  (SELECT r #>> '{data,total}' FROM (
    SELECT public.master_supplier_list(
      (SELECT value FROM _c4_values WHERE key='prefix') || ' supplier biasa', 'ACTIVE', 50, 0
    ) AS r
  ) q),
  (SELECT r->>'ok' = 'true' AND r #>> '{data,total}' = '0' FROM (
    SELECT public.master_supplier_list(
      (SELECT value FROM _c4_values WHERE key='prefix') || ' supplier biasa', 'ACTIVE', 50, 0
    ) AS r
  ) q)
);
SELECT pg_temp.catat(
  35, 'Supplier nonaktif muncul dengan status ALL',
  'total=1',
  (SELECT r #>> '{data,total}' FROM (
    SELECT public.master_supplier_list(
      (SELECT value FROM _c4_values WHERE key='prefix') || ' supplier biasa', 'ALL', 50, 0
    ) AS r
  ) q),
  (SELECT r->>'ok' = 'true' AND r #>> '{data,total}' = '1' FROM (
    SELECT public.master_supplier_list(
      (SELECT value FROM _c4_values WHERE key='prefix') || ' supplier biasa', 'ALL', 50, 0
    ) AS r
  ) q)
);

SELECT pg_temp.catat(
  36, 'ADMIN membaca supplier list dan get',
  'kedua RPC sukses',
  format('list=%s get=%s',
    (public.master_supplier_list((SELECT value FROM _c4_values WHERE key='prefix') || ' %', 'ACTIVE', 50, 0)->>'ok'),
    (public.master_supplier_get((SELECT value::UUID FROM _c4_values WHERE key='supplier_percent_id'))->>'ok')),
  (public.master_supplier_list((SELECT value FROM _c4_values WHERE key='prefix') || ' %', 'ACTIVE', 50, 0)->>'ok') = 'true'
  AND (public.master_supplier_get((SELECT value::UUID FROM _c4_values WHERE key='supplier_percent_id'))->>'ok') = 'true'
);
SELECT pg_temp.catat_rpc(49, 'ADMIN membaca customer list', 'ok=true',
  public.master_customer_list((SELECT value FROM _c4_values WHERE key='prefix'), NULL, 'ALL', 50, 0));
SELECT pg_temp.catat_rpc(57, 'ADMIN membaca customer get', 'ok=true',
  public.master_customer_get((SELECT id FROM public.customers
    WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')));
SELECT pg_temp.catat(
  58, 'Pencarian customer dengan nomor 628... memakai nomor ternormalisasi',
  'tepat satu customer ditemukan',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '1'
)
FROM (SELECT public.master_customer_list('6281234567890', NULL, 'ACTIVE', 50, 0) AS r) q;

SELECT pg_temp.catat_rpc(37, 'ADMIN membuat kategori produk fixture', 'ok=true', r)
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _c4_values WHERE key='prefix') || '-Category', NULL, true, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(38, 'ADMIN membuat satuan dasar fixture', 'ok=true', r)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _c4_values WHERE key='prefix') || '-EA', 'Each', false, true, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(39, 'ADMIN membuat satuan turunan fixture', 'ok=true', r)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _c4_values WHERE key='prefix') || '-KG', 'Kilogram', true, true, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(40, 'ADMIN membuat produk harga khusus', 'ok=true', r)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _c4_values WHERE key='prefix') || '-Product',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(41, 'ADMIN membuat produk tanpa HPP fixture', 'ok=true', r)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _c4_values WHERE key='prefix') || '-NoCostProduct',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(42, 'ADMIN menetapkan HPP referensi fixture', 'ok=true', r)
FROM (SELECT public.master_cost_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
  1000, 'Fixture HPP customer price'
) AS r) q;
SELECT pg_temp.catat_rpc(43, 'ADMIN menetapkan margin minimum fixture', 'ok=true', r)
FROM (SELECT public.master_pricing_margin_set(20, 'Fixture margin 4c') AS r) q;
SELECT pg_temp.catat_rpc(44, 'ADMIN membuat konversi dua kilogram', 'ok=true', r)
FROM (SELECT public.master_conversion_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-KG'),
  2, 'Fixture customer conversion'
) AS r) q;

WITH product_normal AS MATERIALIZED (
  SELECT public.master_price_set(
    (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
    'NORMAL',
    (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'),
    NULL, 1200, 'Fixture harga normal produk'
  ) AS result
)
SELECT pg_temp.catat_rpc(45, 'ADMIN membuat harga NORMAL produk', 'ok=true', result)
FROM product_normal;

SELECT pg_temp.catat_rpc(46, 'Harga customer di bawah HPP dasar ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_price_set(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'),
  999, 'Harga customer di bawah HPP'
) AS r) q;
SELECT pg_temp.catat_rpc(47, 'Harga customer turunan satu rupiah di bawah lantai ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_price_set(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-KG'),
  1999, 'Harga customer turunan di bawah HPP'
) AS r) q;
SELECT pg_temp.catat_rpc(48, 'Harga customer tanpa HPP ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_price_set(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-NoCostProduct'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'),
  1200, 'Uji HPP belum ada'
) AS r) q;

-- OWNER can read suppliers, but cannot write them.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _c4_fixture WHERE role_code='OWNER'))::TEXT, true);
SELECT pg_temp.catat_rpc(50, 'OWNER membaca supplier list', 'ok=true',
  public.master_supplier_list((SELECT value FROM _c4_values WHERE key='prefix') || ' %', 'ACTIVE', 50, 0));
SELECT pg_temp.catat_rpc(51, 'OWNER membaca supplier get', 'ok=true',
  public.master_supplier_get((SELECT value::UUID FROM _c4_values WHERE key='supplier_percent_id')));
SELECT pg_temp.catat_rpc(52, 'OWNER menulis supplier ditolak AUTH2', '{ok:false, AUTH2}', r, 'AUTH2')
FROM (SELECT public.master_supplier_upsert(
  'owner forbidden supplier', 'x', NULL, NULL, NULL, true
) AS r) q;
SELECT pg_temp.catat_rpc(53, 'OWNER membaca customer list', 'ok=true',
  public.master_customer_list((SELECT value FROM _c4_values WHERE key='prefix'), NULL, 'ALL', 50, 0));
SELECT pg_temp.catat_rpc(54, 'OWNER membaca customer get', 'ok=true',
  public.master_customer_get((SELECT id FROM public.customers
    WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')));
SELECT pg_temp.catat_rpc(55, 'OWNER menambah catatan pelanggan', 'ok=true', r)
FROM (SELECT public.master_customer_note_add(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  'Catatan dari owner'
) AS r) q;
SELECT pg_temp.catat_rpc(56, 'OWNER menulis customer ditolak AUTH2', '{ok:false, AUTH2}', r, 'AUTH2')
FROM (SELECT public.master_customer_upsert(
  'owner forbidden customer', '081234567894', NULL, 'UMUM', true
) AS r) q;
SELECT pg_temp.catat_rpc(78, 'OWNER menonaktifkan harga khusus ditolak AUTH2', '{ok:false, AUTH2}', r, 'AUTH2')
FROM (SELECT public.master_customer_price_deactivate(NULL, 'owner denied') AS r) q;
SELECT pg_temp.catat_rpc(113, 'OWNER menulis harga khusus ditolak AUTH2', '{ok:false, AUTH2}', r, 'AUTH2')
FROM (SELECT public.master_customer_price_set(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'),
  1500, 'owner denied'
) AS r) q;

-- CASHIER can read active customers and add notes, but not suppliers or prices.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _c4_fixture WHERE role_code='CASHIER'))::TEXT, true);
SELECT pg_temp.catat_rpc(60, 'CASHIER membaca customer list dengan status ALL', 'ok=true', r)
FROM (SELECT public.master_customer_list(
  (SELECT value FROM _c4_values WHERE key='prefix'), NULL, 'ALL', 50, 0
) AS r) q;
SELECT pg_temp.catat_rpc(59, 'CASHIER membaca customer aktif', 'ok=true',
  public.master_customer_get((SELECT id FROM public.customers
    WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')));
SELECT pg_temp.catat(
  61, 'CASHIER selalu melihat hanya customer aktif',
  'dua customer aktif terlihat; customer nonaktif tersembunyi',
  (SELECT r #>> '{data,total}' FROM (
    SELECT public.master_customer_list(
      (SELECT value FROM _c4_values WHERE key='prefix'), NULL, 'ALL', 50, 0
    ) AS r
  ) q),
  (SELECT r->>'ok' = 'true' AND r #>> '{data,total}' = '2' FROM (
    SELECT public.master_customer_list(
      (SELECT value FROM _c4_values WHERE key='prefix'), NULL, 'ALL', 50, 0
    ) AS r
  ) q)
);
SELECT pg_temp.catat_rpc(62, 'CASHIER mendapat MD03 untuk customer nonaktif', '{ok:false, MD03}', r, 'MD03')
FROM (SELECT public.master_customer_get(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer Inactive')
) AS r) q;
SELECT pg_temp.catat_rpc(63, 'CASHIER menambah catatan pelanggan aktif', 'ok=true', r)
FROM (SELECT public.master_customer_note_add(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  'Catatan dari kasir'
) AS r) q;
SELECT pg_temp.catat_rpc(64, 'CASHIER menulis customer ditolak AUTH2', '{ok:false, AUTH2}', r, 'AUTH2')
FROM (SELECT public.master_customer_upsert(
  'cashier forbidden customer', '081234567895', NULL, 'UMUM', true
) AS r) q;
SELECT pg_temp.catat_rpc(65, 'CASHIER supplier list ditolak AUTH2', '{ok:false, AUTH2}', r, 'AUTH2')
FROM (SELECT public.master_supplier_list(NULL, 'ACTIVE', 50, 0) AS r) q;
SELECT pg_temp.catat_rpc(66, 'CASHIER supplier get ditolak AUTH2', '{ok:false, AUTH2}', r, 'AUTH2')
FROM (SELECT public.master_supplier_get(gen_random_uuid()) AS r) q;
SELECT pg_temp.catat_rpc(67, 'CASHIER supplier upsert ditolak AUTH2', '{ok:false, AUTH2}', r, 'AUTH2')
FROM (SELECT public.master_supplier_upsert(
  'cashier forbidden supplier', NULL, NULL, NULL, NULL, true
) AS r) q;
SELECT pg_temp.catat_rpc(68, 'CASHIER customer price set ditolak AUTH2', '{ok:false, AUTH2}', r, 'AUTH2')
FROM (SELECT public.master_customer_price_set(NULL, NULL, NULL, 1, 'cashier denied') AS r) q;
SELECT pg_temp.catat_rpc(69, 'CASHIER customer price list ditolak AUTH2', '{ok:false, AUTH2}', r, 'AUTH2')
FROM (SELECT public.master_customer_price_list(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
) AS r) q;
SELECT pg_temp.catat_rpc(79, 'CASHIER menonaktifkan harga khusus ditolak AUTH2', '{ok:false, AUTH2}', r, 'AUTH2')
FROM (SELECT public.master_customer_price_deactivate(NULL, 'cashier denied') AS r) q;
SELECT pg_temp.catat(
  70, 'CASHIER SELECT langsung customer_price_rules tidak memberi baris',
  '0 baris',
  (SELECT count(*)::TEXT FROM public.customer_price_rules),
  (SELECT count(*) = 0 FROM public.customer_price_rules)
);
SELECT pg_temp.catat(
  71, 'CASHIER SELECT langsung customer_price_histories tidak memberi baris',
  '0 baris',
  (SELECT count(*)::TEXT FROM public.customer_price_histories),
  (SELECT count(*) = 0 FROM public.customer_price_histories)
);
SELECT pg_temp.catat_rpc(72, 'CASHIER customer list dengan sesi aktif', 'ok=true', r)
FROM (SELECT public.master_customer_list(NULL, NULL, 'ACTIVE', 50, 0) AS r) q;

SELECT set_config('request.jwt.claims', '', true);
SELECT pg_temp.catat_rpc(73, 'Tanpa login master_customer_list -> AUTH1', '{ok:false, AUTH1}',
  public.master_customer_list(NULL, NULL, 'ACTIVE', 50, 0), 'AUTH1');
SELECT pg_temp.catat_rpc(74, 'Tanpa login master_customer_note_add -> AUTH1', '{ok:false, AUTH1}',
  public.master_customer_note_add(NULL, 'tanpa login'), 'AUTH1');
SELECT pg_temp.catat_rpc(75, 'Tanpa login harga khusus set -> AUTH1', '{ok:false, AUTH1}',
  public.master_customer_price_set(NULL, NULL, NULL, 1, 'unauthenticated'), 'AUTH1');
SELECT pg_temp.catat_rpc(76, 'Tanpa login harga khusus deactivate -> AUTH1', '{ok:false, AUTH1}',
  public.master_customer_price_deactivate(NULL, 'unauthenticated'), 'AUTH1');
SELECT pg_temp.catat_rpc(77, 'Tanpa login daftar harga khusus -> AUTH1', '{ok:false, AUTH1}',
  public.master_customer_price_list(NULL), 'AUTH1');
RESET ROLE;
-- Note validation, inactive customer denial, and returned latest notes.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _c4_fixture WHERE role_code='ADMIN'))::TEXT, true);
SELECT pg_temp.catat_rpc(80, 'ADMIN menambah catatan pelanggan', 'ok=true', r)
FROM (SELECT public.master_customer_note_add(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  'Catatan dari admin'
) AS r) q;
SELECT pg_temp.catat_rpc(81, 'Catatan kosong ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_note_add(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  ''
) AS r) q;
SELECT pg_temp.catat_rpc(82, 'Catatan spasi ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_note_add(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  '   '
) AS r) q;
SELECT pg_temp.catat_rpc(83, 'Catatan 1001 karakter ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_note_add(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  repeat('x', 1001)
) AS r) q;
SELECT pg_temp.catat_rpc(84, 'Catatan untuk pelanggan nonaktif ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_note_add(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer Inactive'),
  'inactive note'
) AS r) q;

RESET ROLE;
INSERT INTO public.customer_notes (customer_id, note, created_by, created_at)
VALUES
  ((SELECT value::UUID FROM _c4_values WHERE key='notes_customer_id'),
   'Catatan lama fixture', (SELECT user_id FROM _c4_fixture WHERE role_code='ADMIN'), now() - interval '2 minutes'),
  ((SELECT value::UUID FROM _c4_values WHERE key='notes_customer_id'),
   'Catatan baru fixture', (SELECT user_id FROM _c4_fixture WHERE role_code='ADMIN'), now() - interval '1 minute');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _c4_fixture WHERE role_code='OWNER'))::TEXT, true);
SELECT pg_temp.catat(
  85, 'master_customer_get mengembalikan catatan terbaru lebih dulu',
  'notes[0] = Catatan baru fixture; notes[1] = Catatan lama fixture',
  (r #>> '{data,notes,0,note}') || ' / ' || (r #>> '{data,notes,1,note}'),
  r->>'ok' = 'true'
    AND r #>> '{data,notes,0,note}' = 'Catatan baru fixture'
    AND r #>> '{data,notes,1,note}' = 'Catatan lama fixture'
)
FROM (SELECT public.master_customer_get(
  (SELECT value::UUID FROM _c4_values WHERE key='notes_customer_id')
) AS r) q;
RESET ROLE;

DO $notes_immutable$
DECLARE
  v_note_id UUID;
BEGIN
  SELECT id INTO v_note_id FROM public.customer_notes
  WHERE note = 'Catatan baru fixture';
  BEGIN
    UPDATE public.customer_notes SET note = 'Tidak boleh update' WHERE id = v_note_id;
    PERFORM pg_temp.catat(86, 'customer_notes menolak UPDATE', 'SQLSTATE 42501', 'UPDATE lolos', false);
  EXCEPTION WHEN insufficient_privilege THEN
    PERFORM pg_temp.catat(86, 'customer_notes menolak UPDATE', 'SQLSTATE 42501', SQLSTATE, true);
  END;
  BEGIN
    DELETE FROM public.customer_notes WHERE id = v_note_id;
    PERFORM pg_temp.catat(87, 'customer_notes menolak DELETE', 'SQLSTATE 42501', 'DELETE lolos', false);
  EXCEPTION WHEN insufficient_privilege THEN
    PERFORM pg_temp.catat(87, 'customer_notes menolak DELETE', 'SQLSTATE 42501', SQLSTATE, true);
  END;
END;
$notes_immutable$;

-- Customer-specific fixed pricing: floor, update history, margin warning,
-- conversion protection, and HPP increase warnings.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _c4_fixture WHERE role_code='ADMIN'))::TEXT, true);

SELECT pg_temp.catat_rpc(90, 'Harga khusus di bawah HPP dasar ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_price_set(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'),
  999, 'Harga khusus di bawah lantai'
) AS r) q;

WITH first_set AS MATERIALIZED (
  SELECT public.master_customer_price_set(
    (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
    (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
    (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'),
    1500, 'Harga khusus di atas harga NORMAL'
  ) AS result
)
SELECT pg_temp.catat(
  91, 'Harga khusus boleh di atas NORMAL dan per pelanggan tetap',
  'ok=true; harga=1500; warnings=[]',
  result::TEXT,
  result->>'ok' = 'true'
    AND (result #>> '{data,price}')::NUMERIC = 1500
    AND jsonb_array_length(result #> '{data,warnings}') = 0
)
FROM first_set;

WITH updated AS MATERIALIZED (
  SELECT public.master_customer_price_set(
    (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
    (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
    (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'),
    1000, 'Harga khusus di bawah NORMAL tetapi tepat lantai'
  ) AS result
)
SELECT pg_temp.catat(
  92, 'Harga khusus di bawah NORMAL dan tepat lantai diizinkan; MARGIN_LOW muncul',
  'ok=true; price=1000; warning MARGIN_LOW',
  result::TEXT,
  result->>'ok' = 'true'
    AND (result #>> '{data,price}')::NUMERIC = 1000
    AND EXISTS (
      SELECT 1 FROM jsonb_array_elements(result #> '{data,warnings}') w
      WHERE w->>'code' = 'MARGIN_LOW'
    )
)
FROM updated;

SELECT pg_temp.catat(
  93, 'Set ulang membuat satu aturan aktif dan riwayat memuat old_price benar',
  'satu rule aktif; history pertama NULL dan kedua old_price=1500/new_price=1000',
  format('active_rules=%s histories=%s old_second=%s new_second=%s',
    (SELECT count(*) FROM public.customer_price_rules
     WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
       AND product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
       AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA')
       AND is_active),
    (SELECT count(*) FROM public.customer_price_histories
     WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
       AND product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
       AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA')),
    (SELECT old_price FROM public.customer_price_histories
     WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
       AND product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
       AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA')
       AND reason='Harga khusus di bawah NORMAL tetapi tepat lantai'),
    (SELECT new_price FROM public.customer_price_histories
     WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
       AND product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
       AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA')
       AND reason='Harga khusus di bawah NORMAL tetapi tepat lantai')),
  (SELECT count(*) = 1 FROM public.customer_price_rules
   WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
     AND product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
     AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA')
     AND is_active)
  AND (SELECT count(*) = 2 AND count(*) FILTER (WHERE old_price IS NULL) = 1
       FROM public.customer_price_histories
       WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
         AND product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
         AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'))
  AND (SELECT old_price = 1500 AND new_price = 1000
       FROM public.customer_price_histories
       WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
         AND product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
         AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA')
         AND reason='Harga khusus di bawah NORMAL tetapi tepat lantai')
);

SELECT pg_temp.catat_rpc(94, 'Harga turunan tepat HPP x faktor diterima', 'ok=true', r)
FROM (SELECT public.master_customer_price_set(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-KG'),
  2000, 'Harga turunan tepat lantai'
) AS r) q;
SELECT pg_temp.catat_rpc(95, 'Harga turunan satu rupiah di bawah lantai ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_price_set(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-KG'),
  1999, 'Harga turunan kurang satu rupiah'
) AS r) q;
SELECT pg_temp.catat_rpc(96, 'Harga khusus turunan diperbarui', 'ok=true', r)
FROM (SELECT public.master_customer_price_set(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-KG'),
  2200, 'Perbarui harga turunan khusus'
) AS r) q;
SELECT pg_temp.catat_rpc(97, 'Alasan kosong pada harga khusus ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_price_set(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'),
  1100, '  '
) AS r) q;

SELECT pg_temp.catat_rpc(98, 'Perubahan faktor ditolak saat harga khusus aktif', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_conversion_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-KG'),
  3, 'Ubah faktor dengan harga khusus aktif'
) AS r) q;
SELECT pg_temp.catat_rpc(99, 'Penghapusan konversi ditolak saat harga khusus aktif', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_conversion_remove(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-KG'),
  'Hapus konversi dengan aturan harga'
) AS r) q;

WITH increased AS MATERIALIZED (
  SELECT public.master_cost_set(
    (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
    1300, 'Naikkan HPP melewati harga khusus'
  ) AS result
)
SELECT pg_temp.catat(
  100, 'HPP naik tetap sukses dan memberi PRICE_BELOW_COST untuk rule CUSTOMER',
  'ok=true; saved cost=1300; CUSTOMER warning price=2200 floor=2600 with ids',
  result::TEXT,
  result->>'ok' = 'true'
    AND (result #>> '{data,reference_cost}')::NUMERIC = 1300
    AND EXISTS (
      SELECT 1 FROM jsonb_array_elements(result #> '{data,warnings}') w
      WHERE w->>'code' = 'PRICE_BELOW_COST'
        AND w->>'price_source' = 'CUSTOMER'
        AND (w->>'customer_id')::UUID = (
          SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'
        )
        AND (w->>'rule_id')::UUID = (
          SELECT id FROM public.customer_price_rules
          WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
            AND product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
            AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-KG')
            AND is_active
        )
        AND w->>'price_type' IS NULL
        AND (w->>'unit_id')::UUID = (
          SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-KG'
        )
        AND (w->>'price')::NUMERIC = 2200
        AND (w->>'floor_price')::NUMERIC = 2600
    )
    AND (public.master_cost_get(
      (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
    ) #>> '{data,reference_cost}')::NUMERIC = 1300
)
FROM increased;

RESET ROLE;
DO $price_history_immutable$
DECLARE
  v_history_id UUID;
BEGIN
  SELECT id INTO v_history_id FROM public.customer_price_histories
  WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
    AND reason='Harga khusus di atas harga NORMAL';
  BEGIN
    UPDATE public.customer_price_histories SET reason='tidak boleh diubah' WHERE id=v_history_id;
    PERFORM pg_temp.catat(101, 'customer_price_histories menolak UPDATE', 'SQLSTATE 42501', 'UPDATE lolos', false);
  EXCEPTION WHEN insufficient_privilege THEN
    PERFORM pg_temp.catat(101, 'customer_price_histories menolak UPDATE', 'SQLSTATE 42501', SQLSTATE, true);
  END;
  BEGIN
    DELETE FROM public.customer_price_histories WHERE id=v_history_id;
    PERFORM pg_temp.catat(102, 'customer_price_histories menolak DELETE', 'SQLSTATE 42501', 'DELETE lolos', false);
  EXCEPTION WHEN insufficient_privilege THEN
    PERFORM pg_temp.catat(102, 'customer_price_histories menolak DELETE', 'SQLSTATE 42501', SQLSTATE, true);
  END;
END;
$price_history_immutable$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _c4_fixture WHERE role_code='OWNER'))::TEXT, true);
SELECT pg_temp.catat_rpc(103, 'OWNER membaca daftar harga khusus', 'ok=true', r)
FROM (SELECT public.master_customer_price_list(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  true
) AS r) q;
SELECT pg_temp.catat(
  104, 'OWNER melihat SKU, nama produk, kode satuan, dan harga khusus',
  'item berisi SKU, product_name, unit_code, price, is_active',
  r #>> '{data,items,0}' ,
  r->>'ok' = 'true'
    AND r #> '{data,items,0,sku}' IS NOT NULL
    AND (r #>> '{data,items,0,product_name}') = ((SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
    AND (r #>> '{data,items,0,unit_code}') = ((SELECT value FROM _c4_values WHERE key='prefix') || '-EA')
    AND r #> '{data,items,0,price}' IS NOT NULL
    AND r #> '{data,items,0,is_active}' = 'true'::JSONB
)
FROM (SELECT public.master_customer_price_list(
  (SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'),
  true
) AS r) q;
SELECT pg_temp.catat(
  114, 'OWNER melihat baris customer_price_rules melalui RLS',
  '>= 1 baris',
  (SELECT count(*)::TEXT FROM public.customer_price_rules
   WHERE customer_id=(SELECT id FROM public.customers
     WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')),
  (SELECT count(*) >= 1 FROM public.customer_price_rules
   WHERE customer_id=(SELECT id FROM public.customers
     WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'))
);
RESET ROLE;

-- Ensure cashier's RLS policy returns no customer price records.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _c4_fixture WHERE role_code='CASHIER'))::TEXT, true);
SELECT pg_temp.catat(
  105, 'CASHIER tidak membaca aturan harga khusus',
  '0 baris',
  (SELECT count(*)::TEXT FROM public.customer_price_rules
   WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')),
  (SELECT count(*) = 0 FROM public.customer_price_rules
   WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'))
);
SELECT pg_temp.catat(
  106, 'CASHIER tidak membaca riwayat harga khusus',
  '0 baris',
  (SELECT count(*)::TEXT FROM public.customer_price_histories
   WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')),
  (SELECT count(*) = 0 FROM public.customer_price_histories
   WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'))
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _c4_fixture WHERE role_code='ADMIN'))::TEXT, true);
SELECT pg_temp.catat_rpc(107, 'ADMIN menonaktifkan aturan harga khusus', 'ok=true', r)
FROM (SELECT public.master_customer_price_deactivate(
  (SELECT id FROM public.customer_price_rules
   WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
     AND product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
     AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA')
     AND is_active),
  'Nonaktifkan harga khusus dasar'
) AS r) q;
SELECT pg_temp.catat_rpc(108, 'Aturan harga sudah nonaktif ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_price_deactivate(
  (SELECT id FROM public.customer_price_rules
   WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
     AND product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
     AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA')),
  'Coba nonaktifkan ulang'
) AS r) q;
SELECT pg_temp.catat_rpc(109, 'Konversi tetap tidak dapat dihapus setelah aturan dinonaktifkan', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_conversion_remove(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-KG'),
  'Hapus konversi setelah aturan tidak aktif'
) AS r) q;
SELECT pg_temp.catat(
  110, 'Penonaktifan aturan harga menambahkan riwayat append-only',
  'tiga riwayat harga dasar; deactivate menyimpan old_price=new_price=1000',
  format('count=%s old=%s new=%s',
    (SELECT count(*) FROM public.customer_price_histories
     WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
       AND product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
       AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA')),
    (SELECT old_price FROM public.customer_price_histories
     WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
       AND product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
       AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA')
       AND reason='Nonaktifkan harga khusus dasar'),
    (SELECT new_price FROM public.customer_price_histories
     WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
       AND product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
       AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA')
       AND reason='Nonaktifkan harga khusus dasar')),
  (SELECT count(*) = 3
   FROM public.customer_price_histories
   WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
     AND product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
     AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA'))
  AND (SELECT old_price = 1000 AND new_price = 1000
       FROM public.customer_price_histories
       WHERE customer_id=(SELECT id FROM public.customers WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')
         AND product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || '-Product')
         AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _c4_values WHERE key='prefix') || '-EA')
         AND reason='Nonaktifkan harga khusus dasar')
);

RESET ROLE;

INSERT INTO _verifikasi
SELECT 160, 'Audit SUCCESS mencatat supplier, customer, note, harga, dan HPP',
  'semua kelompok memiliki audit SUCCESS',
  format('supplier=%s customer=%s note=%s price_set=%s price_deactivate=%s cost=%s',
    EXISTS (SELECT 1 FROM public.audit_logs WHERE action='master_supplier_upsert'
      AND outcome='SUCCESS' AND created_at >= transaction_timestamp()
      AND entity_id=(SELECT id::TEXT FROM public.suppliers
        WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' % supplier')),
    EXISTS (SELECT 1 FROM public.audit_logs WHERE action='master_customer_upsert'
      AND outcome='SUCCESS' AND created_at >= transaction_timestamp()
      AND entity_id=(SELECT id::TEXT FROM public.customers
        WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer')),
    EXISTS (SELECT 1 FROM public.audit_logs WHERE action='master_customer_note_add'
      AND outcome='SUCCESS' AND created_at >= transaction_timestamp()
      AND entity_type='customer_notes'),
    EXISTS (SELECT 1 FROM public.audit_logs WHERE action='master_customer_price_set'
      AND outcome='SUCCESS' AND created_at >= transaction_timestamp()),
    EXISTS (SELECT 1 FROM public.audit_logs WHERE action='master_customer_price_deactivate'
      AND outcome='SUCCESS' AND created_at >= transaction_timestamp()),
    EXISTS (SELECT 1 FROM public.audit_logs WHERE action='master_cost_set'
      AND outcome='SUCCESS' AND created_at >= transaction_timestamp()
      AND metadata->>'price_below_cost_count' IS NOT NULL)),
  EXISTS (SELECT 1 FROM public.audit_logs WHERE action='master_supplier_upsert'
    AND outcome='SUCCESS' AND created_at >= transaction_timestamp()
    AND entity_id=(SELECT id::TEXT FROM public.suppliers
      WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' % supplier'))
  AND EXISTS (SELECT 1 FROM public.audit_logs WHERE action='master_customer_upsert'
    AND outcome='SUCCESS' AND created_at >= transaction_timestamp()
    AND entity_id=(SELECT id::TEXT FROM public.customers
      WHERE name=(SELECT value FROM _c4_values WHERE key='prefix') || ' Customer'))
  AND EXISTS (SELECT 1 FROM public.audit_logs WHERE action='master_customer_note_add'
    AND outcome='SUCCESS' AND created_at >= transaction_timestamp()
    AND entity_type='customer_notes')
  AND EXISTS (SELECT 1 FROM public.audit_logs WHERE action='master_customer_price_set'
    AND outcome='SUCCESS' AND created_at >= transaction_timestamp())
  AND EXISTS (SELECT 1 FROM public.audit_logs WHERE action='master_customer_price_deactivate'
    AND outcome='SUCCESS' AND created_at >= transaction_timestamp())
  AND EXISTS (SELECT 1 FROM public.audit_logs WHERE action='master_cost_set'
    AND outcome='SUCCESS' AND created_at >= transaction_timestamp()
    AND metadata->>'price_below_cost_count' IS NOT NULL);

INSERT INTO _verifikasi
SELECT 161, 'Audit DENIED mencatat duplikat dan penolakan role',
  'supplier/customer duplicate, cashier supplier/price dan owner price tercatat',
  format('supplier_duplicate=%s customer_duplicates=%s cashier_supplier=%s cashier_price=%s cashier_deactivate=%s owner_price=%s owner_deactivate=%s',
    EXISTS (SELECT 1 FROM public.audit_logs WHERE action='master_supplier_upsert'
      AND outcome='DENIED' AND metadata->>'error_code'='MD01'
      AND created_at >= transaction_timestamp()),
    (SELECT count(*) FROM public.audit_logs WHERE action='master_customer_upsert'
      AND outcome='DENIED' AND metadata->>'error_code'='MD01'
      AND created_at >= transaction_timestamp()),
    EXISTS (SELECT 1 FROM public.audit_logs
      WHERE actor_user_id=(SELECT user_id FROM _c4_fixture WHERE role_code='CASHIER')
        AND action='master_supplier_list' AND outcome='DENIED'
        AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp()),
    EXISTS (SELECT 1 FROM public.audit_logs
      WHERE actor_user_id=(SELECT user_id FROM _c4_fixture WHERE role_code='CASHIER')
        AND action='master_customer_price_set' AND outcome='DENIED'
        AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp()),
    EXISTS (SELECT 1 FROM public.audit_logs
      WHERE actor_user_id=(SELECT user_id FROM _c4_fixture WHERE role_code='CASHIER')
        AND action='master_customer_price_deactivate' AND outcome='DENIED'
        AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp()),
    EXISTS (SELECT 1 FROM public.audit_logs
      WHERE actor_user_id=(SELECT user_id FROM _c4_fixture WHERE role_code='OWNER')
        AND action='master_customer_price_set' AND outcome='DENIED'
        AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp()),
    EXISTS (SELECT 1 FROM public.audit_logs
      WHERE actor_user_id=(SELECT user_id FROM _c4_fixture WHERE role_code='OWNER')
        AND action='master_customer_price_deactivate' AND outcome='DENIED'
        AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp())),
  EXISTS (SELECT 1 FROM public.audit_logs WHERE action='master_supplier_upsert'
    AND outcome='DENIED' AND metadata->>'error_code'='MD01'
    AND created_at >= transaction_timestamp())
  AND (SELECT count(*) >= 2 FROM public.audit_logs WHERE action='master_customer_upsert'
    AND outcome='DENIED' AND metadata->>'error_code'='MD01'
    AND created_at >= transaction_timestamp())
  AND EXISTS (SELECT 1 FROM public.audit_logs
    WHERE actor_user_id=(SELECT user_id FROM _c4_fixture WHERE role_code='CASHIER')
      AND action='master_supplier_list' AND outcome='DENIED'
      AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp())
  AND EXISTS (SELECT 1 FROM public.audit_logs
    WHERE actor_user_id=(SELECT user_id FROM _c4_fixture WHERE role_code='CASHIER')
      AND action='master_customer_price_set' AND outcome='DENIED'
      AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp())
  AND EXISTS (SELECT 1 FROM public.audit_logs
    WHERE actor_user_id=(SELECT user_id FROM _c4_fixture WHERE role_code='CASHIER')
      AND action='master_customer_price_deactivate' AND outcome='DENIED'
      AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp())
  AND EXISTS (SELECT 1 FROM public.audit_logs
    WHERE actor_user_id=(SELECT user_id FROM _c4_fixture WHERE role_code='OWNER')
      AND action='master_customer_price_set' AND outcome='DENIED'
      AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp())
  AND EXISTS (SELECT 1 FROM public.audit_logs
    WHERE actor_user_id=(SELECT user_id FROM _c4_fixture WHERE role_code='OWNER')
      AND action='master_customer_price_deactivate' AND outcome='DENIED'
      AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp());

INSERT INTO _verifikasi
SELECT 162, 'CASHIER tidak membaca RPC dan data harga khusus',
  'cashier list ditolak AUTH2; pemeriksaan RLS harga dan riwayat oleh CASHIER lulus',
  format('rpc_denied=%s cashier_rules_check=%s cashier_history_check=%s',
    EXISTS (SELECT 1 FROM public.audit_logs
      WHERE actor_user_id=(SELECT user_id FROM _c4_fixture WHERE role_code='CASHIER')
        AND action='master_customer_price_list' AND outcome='DENIED'
        AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp()),
    (SELECT lulus FROM _verifikasi WHERE urut=105),
    (SELECT lulus FROM _verifikasi WHERE urut=106)),
  EXISTS (SELECT 1 FROM public.audit_logs
    WHERE actor_user_id=(SELECT user_id FROM _c4_fixture WHERE role_code='CASHIER')
      AND action='master_customer_price_list' AND outcome='DENIED'
      AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp())
  AND (SELECT lulus IS TRUE FROM _verifikasi WHERE urut=105)
  AND (SELECT lulus IS TRUE FROM _verifikasi WHERE urut=106);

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
