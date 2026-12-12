-- ============================================================================
-- supabase/verify/list_filters_verify.sql
-- Tahap 4e: filter status daftar supplier/pelanggan dan master_product_list.
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- Hasil akhir: satu tabel pemeriksaan | hasil_diharapkan | hasil_aktual | lulus.
-- Jumlah baris hasil: 63 pemeriksaan bernomor + 1 RINGKASAN = 64 baris.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut INTEGER PRIMARY KEY,
  pemeriksaan TEXT NOT NULL,
  hasil_diharapkan TEXT NOT NULL,
  hasil_aktual TEXT,
  lulus BOOLEAN
) ON COMMIT DROP;
CREATE TEMP TABLE _lf_fixture (
  role_code TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _lf_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

INSERT INTO _lf_values VALUES ('prefix', 'lfv-' || replace(gen_random_uuid()::TEXT, '-', ''));

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _lf_fixture TO authenticated;
GRANT INSERT, SELECT ON _lf_values TO authenticated;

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
CREATE OR REPLACE FUNCTION pg_temp.catat(
  p_urut INTEGER, p_nama TEXT, p_harap TEXT, p_aktual BOOLEAN, p_lulus BOOLEAN
) RETURNS VOID LANGUAGE sql AS $$
  SELECT pg_temp.catat(p_urut, p_nama, p_harap, p_aktual::TEXT, p_lulus);
$$;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;

-- 1. Tanda tangan lama hilang dan tepat satu fungsi per nama.
INSERT INTO _verifikasi
SELECT 1, 'Tanda tangan lama hilang dan tepat satu fungsi per nama',
  'lama tidak ada; signature baru tepat; 1 fungsi per nama',
  format('supplier=%s | customer=%s | product=%s',
    (SELECT pg_get_function_identity_arguments(p.oid) FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'master_supplier_list'),
    (SELECT pg_get_function_identity_arguments(p.oid) FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'master_customer_list'),
    (SELECT pg_get_function_identity_arguments(p.oid) FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'master_product_list')),
  to_regprocedure('public.master_supplier_list(text,boolean,integer,integer)') IS NULL
  AND to_regprocedure('public.master_customer_list(text,text,boolean,integer,integer)') IS NULL
  AND (SELECT count(*) = 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public' AND p.proname = 'master_supplier_list')
  AND (SELECT count(*) = 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public' AND p.proname = 'master_customer_list')
  AND (SELECT count(*) = 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public' AND p.proname = 'master_product_list')
  AND (SELECT pg_get_function_identity_arguments(p.oid) FROM pg_proc p
       JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public' AND p.proname = 'master_supplier_list')
      = 'p_search text, p_status text, p_limit integer, p_offset integer'
  AND (SELECT pg_get_function_identity_arguments(p.oid) FROM pg_proc p
       JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public' AND p.proname = 'master_customer_list')
      = 'p_search text, p_category text, p_status text, p_limit integer, p_offset integer'
  AND (SELECT pg_get_function_identity_arguments(p.oid) FROM pg_proc p
       JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public' AND p.proname = 'master_product_list')
      = 'p_search text, p_category_id uuid, p_status text, p_limit integer, p_offset integer';

-- 2. ACL, SECURITY DEFINER, dan search_path terkunci untuk tiga RPC.
INSERT INTO _verifikasi
SELECT 2, 'ACL tiga RPC daftar',
  'authenticated EXECUTE; anon/service_role tidak; SECURITY DEFINER; search_path terkunci',
  string_agg(format('%s auth=%s anon=%s service=%s definer=%s config=%s',
    p.proname,
    has_function_privilege('authenticated', p.oid, 'EXECUTE'),
    has_function_privilege('anon', p.oid, 'EXECUTE'),
    has_function_privilege('service_role', p.oid, 'EXECUTE'),
    p.prosecdef, p.proconfig::TEXT), '; ' ORDER BY p.proname),
  count(*) = 3 AND bool_and(
    has_function_privilege('authenticated', p.oid, 'EXECUTE')
    AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
    AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')
    AND p.prosecdef
    AND p.proconfig @> ARRAY['search_path=public, pg_temp']
  )
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN ('master_supplier_list','master_customer_list','master_product_list');

-- 3. Tidak ada GRANT tulis langsung baru pada tabel terkait.
INSERT INTO _verifikasi
SELECT 3, 'Tidak ada GRANT tulis langsung baru',
  'authenticated/anon/service_role tanpa INSERT/UPDATE/DELETE',
  COALESCE((
    SELECT string_agg(format('%s:%s', g.table_name, g.privilege_type), ', ' ORDER BY g.table_name, g.privilege_type)
    FROM information_schema.role_table_grants g
    WHERE g.table_schema = 'public'
      AND g.table_name IN ('suppliers','customers','products','product_aliases',
        'product_costs','product_prices')
      AND g.grantee IN ('authenticated','anon','service_role')
      AND g.privilege_type IN ('INSERT','UPDATE','DELETE')
  ), 'tidak ada'),
  NOT EXISTS (
    SELECT 1 FROM information_schema.role_table_grants g
    WHERE g.table_schema = 'public'
      AND g.table_name IN ('suppliers','customers','products','product_aliases',
        'product_costs','product_prices')
      AND g.grantee IN ('authenticated','anon','service_role')
      AND g.privilege_type IN ('INSERT','UPDATE','DELETE')
  );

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
      VALUES (
        v_uid, 'lfv-' || lower(v_role) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid',
        now(), now()
      );
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Tahap 4e ' || v_role, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _lf_fixture VALUES (v_role, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _lf_fixture WHERE role_code='ADMIN'))::TEXT, true);

-- Fixture kategori dan satuan.
WITH created AS (
  SELECT public.master_category_upsert(
    (SELECT value FROM _lf_values WHERE key='prefix') || '-Cat-A', NULL, true, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'cat_a', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  4, 'ADMIN membuat kategori A fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='cat_a') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='cat_a') IS NOT NULL);

WITH created AS (
  SELECT public.master_category_upsert(
    (SELECT value FROM _lf_values WHERE key='prefix') || '-Cat-B', NULL, true, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'cat_b', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  5, 'ADMIN membuat kategori B fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='cat_b') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='cat_b') IS NOT NULL);

WITH created AS (
  SELECT public.master_unit_upsert(
    (SELECT value FROM _lf_values WHERE key='prefix') || '-EA', 'Each', false, true, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'unit_ea', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  6, 'ADMIN membuat satuan dasar fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='unit_ea') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='unit_ea') IS NOT NULL);

WITH created AS (
  SELECT public.master_unit_upsert(
    (SELECT value FROM _lf_values WHERE key='prefix') || '-KG', 'Kilogram', true, true, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'unit_kg', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  7, 'ADMIN membuat satuan turunan fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='unit_kg') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='unit_kg') IS NOT NULL);

-- Fixture supplier aktif/nonaktif.
WITH created AS (
  SELECT public.master_supplier_upsert(
    (SELECT value FROM _lf_values WHERE key='prefix') || ' Supplier Aktif',
    'Kontak A', '021000001', NULL, NULL, true, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'supplier_active', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  8, 'ADMIN membuat supplier aktif fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='supplier_active') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='supplier_active') IS NOT NULL);

WITH created AS (
  SELECT public.master_supplier_upsert(
    (SELECT value FROM _lf_values WHERE key='prefix') || ' Supplier Nonaktif',
    'Kontak B', '021000002', NULL, NULL, false, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'supplier_inactive', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  9, 'ADMIN membuat supplier nonaktif fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='supplier_inactive') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='supplier_inactive') IS NOT NULL);

-- Fixture pelanggan aktif/nonaktif.
WITH created AS (
  SELECT public.master_customer_upsert(
    (SELECT value FROM _lf_values WHERE key='prefix') || ' Pelanggan Aktif',
    '089900000001', NULL, 'UMUM', true, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'customer_active', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  10, 'ADMIN membuat pelanggan aktif fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='customer_active') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='customer_active') IS NOT NULL);

WITH created AS (
  SELECT public.master_customer_upsert(
    (SELECT value FROM _lf_values WHERE key='prefix') || ' Pelanggan Nonaktif',
    '089900000002', NULL, 'UMUM', false, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'customer_inactive', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  11, 'ADMIN membuat pelanggan nonaktif fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='customer_inactive') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='customer_inactive') IS NOT NULL);

-- Fixture produk. P1: harga dasar + alias; P2: satuan non-dasar; P3: tanpa HPP;
-- P4: nonaktif; P5/P6: uji '%' literal; P7/P8: uji '_' literal.
WITH created AS (
  SELECT public.master_product_create(
    (SELECT value FROM _lf_values WHERE key='prefix') || '-Beras',
    (SELECT value::UUID FROM _lf_values WHERE key='cat_a'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    0, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'p1', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  12, 'ADMIN membuat produk P1 fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='p1') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='p1') IS NOT NULL);

WITH created AS (
  SELECT public.master_product_create(
    (SELECT value FROM _lf_values WHERE key='prefix') || '-Gula',
    (SELECT value::UUID FROM _lf_values WHERE key='cat_b'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_kg'),
    0, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'p2', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  13, 'ADMIN membuat produk P2 fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='p2') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='p2') IS NOT NULL);

WITH created AS (
  SELECT public.master_product_create(
    (SELECT value FROM _lf_values WHERE key='prefix') || '-TanpaHpp',
    (SELECT value::UUID FROM _lf_values WHERE key='cat_a'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    0, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'p3', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  14, 'ADMIN membuat produk P3 fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='p3') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='p3') IS NOT NULL);

WITH created AS (
  SELECT public.master_product_create(
    (SELECT value FROM _lf_values WHERE key='prefix') || '-Nonaktif',
    (SELECT value::UUID FROM _lf_values WHERE key='cat_a'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    0, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'p4', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  15, 'ADMIN membuat produk P4 fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='p4') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='p4') IS NOT NULL);

WITH created AS (
  SELECT public.master_product_create(
    (SELECT value FROM _lf_values WHERE key='prefix') || '-Diskon 50%',
    (SELECT value::UUID FROM _lf_values WHERE key='cat_a'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    0, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'p5', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  16, 'ADMIN membuat produk P5 fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='p5') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='p5') IS NOT NULL);

WITH created AS (
  SELECT public.master_product_create(
    (SELECT value FROM _lf_values WHERE key='prefix') || '-Diskon 50 Persen',
    (SELECT value::UUID FROM _lf_values WHERE key='cat_a'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    0, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'p6', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  17, 'ADMIN membuat produk P6 fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='p6') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='p6') IS NOT NULL);

WITH created AS (
  SELECT public.master_product_create(
    (SELECT value FROM _lf_values WHERE key='prefix') || '-Roti_Tawar',
    (SELECT value::UUID FROM _lf_values WHERE key='cat_a'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    0, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'p7', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  18, 'ADMIN membuat produk P7 fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='p7') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='p7') IS NOT NULL);

WITH created AS (
  SELECT public.master_product_create(
    (SELECT value FROM _lf_values WHERE key='prefix') || '-RotiXTawar',
    (SELECT value::UUID FROM _lf_values WHERE key='cat_a'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    0, NULL
  ) AS r
)
INSERT INTO _lf_values(key, value) SELECT 'p8', r #>> '{data,id}' FROM created;
SELECT pg_temp.catat(
  19, 'ADMIN membuat produk P8 fixture', 'ok=true',
  (SELECT value FROM _lf_values WHERE key='p8') IS NOT NULL,
  (SELECT value FROM _lf_values WHERE key='p8') IS NOT NULL);

SELECT pg_temp.catat_rpc(20, 'ADMIN menambah alias produk P1', 'ok=true',
  public.master_alias_add(
    (SELECT value::UUID FROM _lf_values WHERE key='p1'),
    'Alias ' || (SELECT value FROM _lf_values WHERE key='prefix') || ' Khusus'));

SELECT pg_temp.catat_rpc(21, 'ADMIN menetapkan HPP P1', 'ok=true',
  public.master_cost_set((SELECT value::UUID FROM _lf_values WHERE key='p1'),
    1200, 'Fixture HPP P1'));
SELECT pg_temp.catat_rpc(22, 'ADMIN menetapkan HPP P2', 'ok=true',
  public.master_cost_set((SELECT value::UUID FROM _lf_values WHERE key='p2'),
    1000, 'Fixture HPP P2'));
SELECT pg_temp.catat_rpc(23, 'ADMIN membuat konversi KG = 2 satuan dasar', 'ok=true',
  public.master_conversion_set((SELECT value::UUID FROM _lf_values WHERE key='p2'),
    (SELECT value::UUID FROM _lf_values WHERE key='unit_kg'), 2, 'Fixture konversi P2'));
SELECT pg_temp.catat_rpc(24, 'ADMIN membuat harga NORMAL P1 pada satuan dasar', 'ok=true',
  public.master_price_set((SELECT value::UUID FROM _lf_values WHERE key='p1'),
    'NORMAL', (SELECT value::UUID FROM _lf_values WHERE key='unit_ea'),
    NULL, 1200, 'Fixture harga P1'));
SELECT pg_temp.catat_rpc(25, 'ADMIN membuat harga NORMAL P2 pada satuan KG', 'ok=true',
  public.master_price_set((SELECT value::UUID FROM _lf_values WHERE key='p2'),
    'NORMAL', (SELECT value::UUID FROM _lf_values WHERE key='unit_kg'),
    NULL, 2100, 'Fixture harga P2'));
SELECT pg_temp.catat_rpc(26, 'ADMIN menonaktifkan produk P4', 'ok=true',
  public.master_product_set_active((SELECT value::UUID FROM _lf_values WHERE key='p4'), false));

-- 4. Filter status supplier.
SELECT pg_temp.catat(
  27, 'Supplier status ACTIVE hanya mengembalikan yang aktif',
  'total=1 dan item aktif',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '1'
    AND (r #>> '{data,items,0,id}')::UUID =
      (SELECT value::UUID FROM _lf_values WHERE key='supplier_active')
)
FROM (SELECT public.master_supplier_list(
  (SELECT value FROM _lf_values WHERE key='prefix'), 'ACTIVE', 50, 0
) AS r) q;
SELECT pg_temp.catat(
  28, 'Supplier status INACTIVE hanya mengembalikan yang nonaktif',
  'total=1 dan item nonaktif',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '1'
    AND (r #>> '{data,items,0,id}')::UUID =
      (SELECT value::UUID FROM _lf_values WHERE key='supplier_inactive')
)
FROM (SELECT public.master_supplier_list(
  (SELECT value FROM _lf_values WHERE key='prefix'), 'INACTIVE', 50, 0
) AS r) q;
SELECT pg_temp.catat(
  29, 'Supplier status ALL mengembalikan keduanya',
  'total=2',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '2'
)
FROM (SELECT public.master_supplier_list(
  (SELECT value FROM _lf_values WHERE key='prefix'), 'ALL', 50, 0
) AS r) q;
SELECT pg_temp.catat_rpc(30, 'Supplier status tidak valid -> MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_supplier_list(NULL, 'active', 50, 0) AS r) q;
SELECT pg_temp.catat_rpc(31, 'Supplier limit 0 -> MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_supplier_list(NULL, 'ACTIVE', 0, 0) AS r) q;
SELECT pg_temp.catat_rpc(32, 'Supplier limit 201 -> MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_supplier_list(NULL, 'ACTIVE', 201, 0) AS r) q;

-- 5. Filter status pelanggan.
SELECT pg_temp.catat(
  33, 'Pelanggan status ACTIVE hanya mengembalikan yang aktif',
  'total=1',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '1'
    AND (r #>> '{data,items,0,id}')::UUID =
      (SELECT value::UUID FROM _lf_values WHERE key='customer_active')
)
FROM (SELECT public.master_customer_list(
  (SELECT value FROM _lf_values WHERE key='prefix'), NULL, 'ACTIVE', 50, 0
) AS r) q;
SELECT pg_temp.catat(
  34, 'Pelanggan status INACTIVE hanya mengembalikan yang nonaktif',
  'total=1',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '1'
    AND (r #>> '{data,items,0,id}')::UUID =
      (SELECT value::UUID FROM _lf_values WHERE key='customer_inactive')
)
FROM (SELECT public.master_customer_list(
  (SELECT value FROM _lf_values WHERE key='prefix'), NULL, 'INACTIVE', 50, 0
) AS r) q;
SELECT pg_temp.catat(
  35, 'Pelanggan status ALL mengembalikan keduanya',
  'total=2',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '2'
)
FROM (SELECT public.master_customer_list(
  (SELECT value FROM _lf_values WHERE key='prefix'), NULL, 'ALL', 50, 0
) AS r) q;
SELECT pg_temp.catat_rpc(36, 'Pelanggan status tidak valid -> MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_customer_list(NULL, NULL, 'SEMUA', 50, 0) AS r) q;

-- 6. master_product_list: pencarian nama, alias, SKU, dan escape literal.
SELECT pg_temp.catat(
  37, 'Cari produk lewat nama (case-insensitive)',
  'total=1 dan id P1',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '1'
    AND (r #>> '{data,items,0,id}')::UUID =
      (SELECT value::UUID FROM _lf_values WHERE key='p1')
)
FROM (SELECT public.master_product_list(
  upper((SELECT value FROM _lf_values WHERE key='prefix') || '-Beras'), NULL, 'ALL', 50, 0
) AS r) q;
SELECT pg_temp.catat(
  38, 'Cari produk lewat alias (huruf besar, spasi dirapatkan)',
  'total=1 dan id P1',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '1'
    AND (r #>> '{data,items,0,id}')::UUID =
      (SELECT value::UUID FROM _lf_values WHERE key='p1')
)
FROM (SELECT public.master_product_list(
  '  ALIAS   ' || upper((SELECT value FROM _lf_values WHERE key='prefix')) || '   KHUSUS  ',
  NULL, 'ALL', 50, 0
) AS r) q;
SELECT pg_temp.catat(
  39, 'Cari produk lewat SKU',
  'total=1 dan id P1',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '1'
    AND (r #>> '{data,items,0,id}')::UUID =
      (SELECT value::UUID FROM _lf_values WHERE key='p1')
)
FROM (SELECT public.master_product_list(
  (SELECT sku FROM public.products WHERE id =
    (SELECT value::UUID FROM _lf_values WHERE key='p1')),
  NULL, 'ALL', 50, 0
) AS r) q;
SELECT pg_temp.catat(
  40, 'Persen pada pencarian diperlakukan literal',
  'total=1 (hanya P5)',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '1'
    AND (r #>> '{data,items,0,id}')::UUID =
      (SELECT value::UUID FROM _lf_values WHERE key='p5')
)
FROM (SELECT public.master_product_list(
  (SELECT value FROM _lf_values WHERE key='prefix') || '-Diskon 50%', NULL, 'ALL', 50, 0
) AS r) q;
SELECT pg_temp.catat(
  41, 'Garis bawah pada pencarian diperlakukan literal',
  'total=1 (hanya P7)',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '1'
    AND (r #>> '{data,items,0,id}')::UUID =
      (SELECT value::UUID FROM _lf_values WHERE key='p7')
)
FROM (SELECT public.master_product_list(
  (SELECT value FROM _lf_values WHERE key='prefix') || '-Roti_Tawar', NULL, 'ALL', 50, 0
) AS r) q;

-- 7. Filter status dan kategori produk.
SELECT pg_temp.catat(
  42, 'Produk status ACTIVE mengembalikan 7 produk fixture',
  'total=7',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '7'
)
FROM (SELECT public.master_product_list(
  (SELECT value FROM _lf_values WHERE key='prefix'), NULL, 'ACTIVE', 200, 0
) AS r) q;
SELECT pg_temp.catat(
  43, 'Produk status INACTIVE hanya P4',
  'total=1 dan id P4',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '1'
    AND (r #>> '{data,items,0,id}')::UUID =
      (SELECT value::UUID FROM _lf_values WHERE key='p4')
)
FROM (SELECT public.master_product_list(
  (SELECT value FROM _lf_values WHERE key='prefix'), NULL, 'INACTIVE', 50, 0
) AS r) q;
SELECT pg_temp.catat(
  44, 'Produk status ALL mengembalikan 8 produk fixture',
  'total=8',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '8'
)
FROM (SELECT public.master_product_list(
  (SELECT value FROM _lf_values WHERE key='prefix'), NULL, 'ALL', 200, 0
) AS r) q;
SELECT pg_temp.catat_rpc(45, 'Produk status tidak valid -> MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_list(NULL, NULL, 'active', 50, 0) AS r) q;
SELECT pg_temp.catat_rpc(46, 'Produk limit 0 -> MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_list(NULL, NULL, 'ALL', 0, 0) AS r) q;
SELECT pg_temp.catat_rpc(47, 'Produk limit 201 -> MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_list(NULL, NULL, 'ALL', 201, 0) AS r) q;
SELECT pg_temp.catat(
  48, 'Filter kategori produk',
  'total=1 dan id P2',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '1'
    AND (r #>> '{data,items,0,id}')::UUID =
      (SELECT value::UUID FROM _lf_values WHERE key='p2')
)
FROM (SELECT public.master_product_list(
  (SELECT value FROM _lf_values WHERE key='prefix'),
  (SELECT value::UUID FROM _lf_values WHERE key='cat_b'), 'ALL', 50, 0
) AS r) q;

-- 8. Paginasi dan urutan SKU.
SELECT pg_temp.catat(
  49, 'Paginasi limit/offset dan total konsisten',
  'items=3, total=7, limit=3, offset=1',
  format('items=%s total=%s limit=%s offset=%s',
    jsonb_array_length(r #> '{data,items}'),
    r #>> '{data,total}', r #>> '{data,limit}', r #>> '{data,offset}'),
  r->>'ok' = 'true'
    AND jsonb_array_length(r #> '{data,items}') = 3
    AND r #>> '{data,total}' = '7'
    AND r #>> '{data,limit}' = '3'
    AND r #>> '{data,offset}' = '1'
)
FROM (SELECT public.master_product_list(
  (SELECT value FROM _lf_values WHERE key='prefix'), NULL, 'ACTIVE', 3, 1
) AS r) q;
SELECT pg_temp.catat(
  50, 'Urutan hasil produk berdasarkan SKU',
  'daftar SKU terurut naik',
  COALESCE((
    SELECT string_agg(x->>'sku', ',' ORDER BY ord)
    FROM jsonb_array_elements(r #> '{data,items}') WITH ORDINALITY AS t(x, ord)
  ), '[]'),
  r->>'ok' = 'true'
    AND (
      SELECT array_agg(x->>'sku' ORDER BY ord)
      FROM jsonb_array_elements(r #> '{data,items}') WITH ORDINALITY AS t(x, ord)
    ) = (
      SELECT array_agg(x->>'sku' ORDER BY x->>'sku')
      FROM jsonb_array_elements(r #> '{data,items}') AS t(x)
    )
)
FROM (SELECT public.master_product_list(
  (SELECT value FROM _lf_values WHERE key='prefix'), NULL, 'ACTIVE', 200, 0
) AS r) q;

-- 9. HPP, normal_price, dan price_below_cost.
SELECT pg_temp.catat(
  51, 'P1: normal_price dan reference_cost terisi, tidak di bawah modal',
  'normal_price=1200, reference_cost=1200, below=false',
  format('normal=%s cost=%s below=%s',
    (r #>> '{data,items,0,normal_price}'),
    (r #>> '{data,items,0,reference_cost}'),
    (r #>> '{data,items,0,price_below_cost}')),
  r->>'ok' = 'true'
    AND (r #>> '{data,items,0,normal_price}')::NUMERIC = 1200
    AND (r #>> '{data,items,0,reference_cost}')::NUMERIC = 1200
    AND (r #>> '{data,items,0,price_below_cost}')::BOOLEAN = false
)
FROM (SELECT public.master_product_list(
  (SELECT value FROM _lf_values WHERE key='prefix') || '-Beras', NULL, 'ALL', 50, 0
) AS r) q;
SELECT pg_temp.catat(
  52, 'P2 satuan non-dasar: harga 2100 masih di atas lantai 2000',
  'normal_price=2100, reference_cost=1000, below=false',
  format('normal=%s cost=%s below=%s',
    (r #>> '{data,items,0,normal_price}'),
    (r #>> '{data,items,0,reference_cost}'),
    (r #>> '{data,items,0,price_below_cost}')),
  r->>'ok' = 'true'
    AND (r #>> '{data,items,0,normal_price}')::NUMERIC = 2100
    AND (r #>> '{data,items,0,reference_cost}')::NUMERIC = 1000
    AND (r #>> '{data,items,0,price_below_cost}')::BOOLEAN = false
)
FROM (SELECT public.master_product_list(
  (SELECT value FROM _lf_values WHERE key='prefix') || '-Gula', NULL, 'ALL', 50, 0
) AS r) q;
SELECT pg_temp.catat(
  53, 'P3 tanpa HPP: reference_cost null, below=false',
  'normal=null, cost=null, below=false',
  format('normal=%s cost=%s below=%s',
    COALESCE(r #>> '{data,items,0,normal_price}', 'null'),
    COALESCE(r #>> '{data,items,0,reference_cost}', 'null'),
    (r #>> '{data,items,0,price_below_cost}')),
  r->>'ok' = 'true'
    AND (r #>> '{data,items,0,normal_price}') IS NULL
    AND (r #>> '{data,items,0,reference_cost}') IS NULL
    AND (r #>> '{data,items,0,price_below_cost}')::BOOLEAN = false
)
FROM (SELECT public.master_product_list(
  (SELECT value FROM _lf_values WHERE key='prefix') || '-TanpaHpp', NULL, 'ALL', 50, 0
) AS r) q;
SELECT pg_temp.catat_rpc(54, 'ADMIN menaikkan HPP P2 melewati harga', 'ok=true',
  public.master_cost_set((SELECT value::UUID FROM _lf_values WHERE key='p2'),
    1500, 'Fixture HPP P2 dinaikkan'));
SELECT pg_temp.catat(
  55, 'P2 price_below_cost true setelah HPP dinaikkan (faktor KG=2)',
  'below=true (2100 < 1500 x 2)',
  r #>> '{data,items,0,price_below_cost}',
  r->>'ok' = 'true'
    AND (r #>> '{data,items,0,price_below_cost}')::BOOLEAN = true
)
FROM (SELECT public.master_product_list(
  (SELECT value FROM _lf_values WHERE key='prefix') || '-Gula', NULL, 'ALL', 50, 0
) AS r) q;

-- 10. Otorisasi OWNER, CASHIER, dan tanpa login.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _lf_fixture WHERE role_code='OWNER'))::TEXT, true);
SELECT pg_temp.catat_rpc(56, 'OWNER boleh memakai master_product_list', 'ok=true',
  public.master_product_list((SELECT value FROM _lf_values WHERE key='prefix'), NULL, 'ALL', 10, 0));

SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _lf_fixture WHERE role_code='CASHIER'))::TEXT, true);
SELECT pg_temp.catat_rpc(57, 'CASHIER supplier list ditolak AUTH2', '{ok:false, AUTH2}', r, 'AUTH2')
FROM (SELECT public.master_supplier_list(NULL, 'ACTIVE', 50, 0) AS r) q;
SELECT pg_temp.catat_rpc(58, 'CASHIER product list ditolak AUTH2', '{ok:false, AUTH2}', r, 'AUTH2')
FROM (SELECT public.master_product_list(NULL, NULL, 'ALL', 50, 0) AS r) q;
SELECT pg_temp.catat(
  59, 'CASHIER customer list ALL tetap hanya pelanggan aktif',
  'total=1 (pelanggan aktif)',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '1'
    AND (r #>> '{data,items,0,id}')::UUID =
      (SELECT value::UUID FROM _lf_values WHERE key='customer_active')
)
FROM (SELECT public.master_customer_list(
  (SELECT value FROM _lf_values WHERE key='prefix'), NULL, 'ALL', 50, 0
) AS r) q;
SELECT pg_temp.catat(
  60, 'CASHIER customer list INACTIVE diabaikan menjadi aktif',
  'total=1 (pelanggan aktif)',
  r #>> '{data,total}',
  r->>'ok' = 'true' AND r #>> '{data,total}' = '1'
    AND (r #>> '{data,items,0,id}')::UUID =
      (SELECT value::UUID FROM _lf_values WHERE key='customer_active')
)
FROM (SELECT public.master_customer_list(
  (SELECT value FROM _lf_values WHERE key='prefix'), NULL, 'INACTIVE', 50, 0
) AS r) q;

SELECT set_config('request.jwt.claims', '', true);
SELECT pg_temp.catat_rpc(61, 'Tanpa login customer list -> AUTH1', '{ok:false, AUTH1}',
  public.master_customer_list(NULL, NULL, 'ALL', 50, 0), 'AUTH1');
SELECT pg_temp.catat_rpc(62, 'Tanpa login product list -> AUTH1', '{ok:false, AUTH1}',
  public.master_product_list(NULL, NULL, 'ALL', 50, 0), 'AUTH1');

RESET ROLE;
INSERT INTO _verifikasi
SELECT 63, 'Audit DENIED tercatat untuk CASHIER supplier dan produk',
  'dua audit AUTH2 oleh user CASHIER',
  format('supplier=%s product=%s',
    EXISTS (SELECT 1 FROM public.audit_logs
      WHERE actor_user_id=(SELECT user_id FROM _lf_fixture WHERE role_code='CASHIER')
        AND action='master_supplier_list' AND outcome='DENIED'
        AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp()),
    EXISTS (SELECT 1 FROM public.audit_logs
      WHERE actor_user_id=(SELECT user_id FROM _lf_fixture WHERE role_code='CASHIER')
        AND action='master_product_list' AND outcome='DENIED'
        AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp())),
  EXISTS (SELECT 1 FROM public.audit_logs
    WHERE actor_user_id=(SELECT user_id FROM _lf_fixture WHERE role_code='CASHIER')
      AND action='master_supplier_list' AND outcome='DENIED'
      AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp())
  AND EXISTS (SELECT 1 FROM public.audit_logs
    WHERE actor_user_id=(SELECT user_id FROM _lf_fixture WHERE role_code='CASHIER')
      AND action='master_product_list' AND outcome='DENIED'
      AND metadata->>'error_code'='AUTH2' AND created_at >= transaction_timestamp());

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
