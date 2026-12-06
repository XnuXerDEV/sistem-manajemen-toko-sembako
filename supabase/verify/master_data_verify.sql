-- ============================================================================
-- supabase/verify/master_data_verify.sql
-- Verifikasi Tahap 4a master data inti di SQL Editor.
-- Seluruh fixture dan pengujian berada dalam satu transaksi lalu di-ROLLBACK.
-- Hasil akhir: pemeriksaan | hasil_diharapkan | hasil_aktual | lulus.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut INTEGER PRIMARY KEY,
  pemeriksaan TEXT NOT NULL,
  hasil_diharapkan TEXT NOT NULL,
  hasil_aktual TEXT,
  lulus BOOLEAN
) ON COMMIT DROP;

CREATE TEMP TABLE _md_fixture (
  role_code TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;

CREATE TEMP TABLE _md_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

INSERT INTO _md_values (key, value)
VALUES ('prefix', 'mdv-' || replace(gen_random_uuid()::TEXT, '-', ''));

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _md_fixture, _md_values TO authenticated;

CREATE OR REPLACE FUNCTION pg_temp.catat(
  p_urut INTEGER,
  p_nama TEXT,
  p_harap TEXT,
  p_aktual TEXT,
  p_lulus BOOLEAN
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
  INSERT INTO _verifikasi VALUES (p_urut, p_nama, p_harap, p_aktual, p_lulus);
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp.catat_rpc(
  p_urut INTEGER,
  p_nama TEXT,
  p_harap TEXT,
  p_hasil JSONB,
  p_kode TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
  v_lulus BOOLEAN;
BEGIN
  IF p_kode IS NULL THEN
    v_lulus := p_hasil->>'ok' = 'true';
  ELSE
    v_lulus := p_hasil->>'ok' = 'false'
      AND COALESCE(p_hasil->>'code', p_hasil->'error'->>'code') = p_kode;
  END IF;

  INSERT INTO _verifikasi
  VALUES (p_urut, p_nama, p_harap, COALESCE(p_hasil::TEXT, 'NULL'), v_lulus);
END;
$$;

GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;

-- Fixture user/profile per role. Existing profiles are reused and restored by
-- the final ROLLBACK; missing profiles are created only within this transaction.
DO $fixtures$
DECLARE
  v_role TEXT;
  v_uid UUID;
  v_role_id UUID;
BEGIN
  FOREACH v_role IN ARRAY ARRAY['OWNER', 'ADMIN', 'CASHIER'] LOOP
    SELECT user_id INTO v_uid
    FROM public.profiles
    WHERE role_code = v_role
    ORDER BY user_id
    LIMIT 1;

    IF v_uid IS NULL THEN
      v_uid := gen_random_uuid();
      INSERT INTO auth.users (id, email, created_at, updated_at)
      VALUES (
        v_uid,
        'master-data-' || lower(v_role) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid',
        now(), now()
      );

      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Fixture ' || v_role, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;

    INSERT INTO _md_fixture (role_code, user_id) VALUES (v_role, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

-- RLS enable + force untuk seluruh tabel baru.
INSERT INTO _verifikasi
SELECT 1, 'RLS ENABLE dan FORCE pada lima tabel master',
  'semua relrowsecurity=true dan relforcerowsecurity=true',
  string_agg(format('%s:%s/%s', c.relname, c.relrowsecurity, c.relforcerowsecurity), ', ' ORDER BY c.relname),
  count(*) = 5
    AND bool_and(c.relrowsecurity AND c.relforcerowsecurity)
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relname IN ('categories','units','products','product_aliases','product_costs')
  AND c.relkind = 'r';

-- Hak tabel: authenticated hanya SELECT pada empat tabel baca; product_costs
-- tidak dapat di-SELECT langsung oleh authenticated maupun role lain.
INSERT INTO _verifikasi
SELECT 2, 'Privilege tabel baca untuk anon/authenticated/service_role',
  'anon=false, authenticated SELECT saja, service_role=false',
  string_agg(format('%s anon=%s auth(sel/ins/upd/del)=%s/%s/%s/%s service=%s',
    t.relname,
    has_table_privilege('anon', t.oid, 'SELECT'),
    has_table_privilege('authenticated', t.oid, 'SELECT'),
    has_table_privilege('authenticated', t.oid, 'INSERT'),
    has_table_privilege('authenticated', t.oid, 'UPDATE'),
    has_table_privilege('authenticated', t.oid, 'DELETE'),
    has_table_privilege('service_role', t.oid, 'SELECT')), '; ' ORDER BY t.relname),
  bool_and(
    NOT has_table_privilege('anon', t.oid, 'SELECT')
    AND NOT has_table_privilege('anon', t.oid, 'INSERT')
    AND NOT has_table_privilege('anon', t.oid, 'UPDATE')
    AND NOT has_table_privilege('anon', t.oid, 'DELETE')
    AND has_table_privilege('authenticated', t.oid, 'SELECT')
    AND NOT has_table_privilege('authenticated', t.oid, 'INSERT')
    AND NOT has_table_privilege('authenticated', t.oid, 'UPDATE')
    AND NOT has_table_privilege('authenticated', t.oid, 'DELETE')
    AND NOT has_table_privilege('service_role', t.oid, 'SELECT')
    AND NOT has_table_privilege('service_role', t.oid, 'INSERT')
    AND NOT has_table_privilege('service_role', t.oid, 'UPDATE')
    AND NOT has_table_privilege('service_role', t.oid, 'DELETE')
  )
FROM pg_class t
JOIN pg_namespace n ON n.oid = t.relnamespace
WHERE n.nspname = 'public'
  AND t.relname IN ('categories','units','products','product_aliases');

INSERT INTO _verifikasi
SELECT 3, 'product_costs tidak memberi SELECT ke anon/authenticated/service_role',
  'semua has_table_privilege(SELECT)=false',
  format('anon=%s authenticated=%s service_role=%s',
    has_table_privilege('anon', 'public.product_costs', 'SELECT'),
    has_table_privilege('authenticated', 'public.product_costs', 'SELECT'),
    has_table_privilege('service_role', 'public.product_costs', 'SELECT')),
  NOT has_table_privilege('anon', 'public.product_costs', 'SELECT')
  AND NOT has_table_privilege('authenticated', 'public.product_costs', 'SELECT')
  AND NOT has_table_privilege('service_role', 'public.product_costs', 'SELECT');

INSERT INTO _verifikasi
SELECT 4, 'product_costs FORCE RLS tanpa policy',
  'RLS enabled/forced dan 0 policy',
  format('enabled=%s forced=%s policies=%s',
    c.relrowsecurity, c.relforcerowsecurity,
    (SELECT count(*) FROM pg_policies p
     WHERE p.schemaname = 'public' AND p.tablename = 'product_costs')),
  c.relrowsecurity AND c.relforcerowsecurity
  AND NOT EXISTS (
    SELECT 1 FROM pg_policies p
    WHERE p.schemaname = 'public' AND p.tablename = 'product_costs'
  )
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relname = 'product_costs' AND c.relkind = 'r';

-- Privilege EXECUTE semua RPC user-facing hanya authenticated.
INSERT INTO _verifikasi
SELECT 5, 'Privilege RPC master data untuk anon/authenticated/service_role',
  'authenticated=true, anon=false, service_role=false untuk semua RPC',
  string_agg(format('%s auth=%s anon=%s service=%s', p.proname,
    has_function_privilege('authenticated', p.oid, 'EXECUTE'),
    has_function_privilege('anon', p.oid, 'EXECUTE'),
    has_function_privilege('service_role', p.oid, 'EXECUTE')), '; ' ORDER BY p.proname),
  count(*) = 10
  AND bool_and(
    has_function_privilege('authenticated', p.oid, 'EXECUTE')
    AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
    AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')
  )
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
    'master_category_upsert','master_unit_upsert','master_product_create',
    'master_product_update','master_product_set_active','master_alias_add',
    'master_alias_remove','master_cost_set','master_cost_get','master_cost_list'
  );

INSERT INTO _verifikasi
SELECT 6, 'Constraint unique SKU, alias normalized, dan nama kategori',
  'SKU UNIQUE; alias_normalized UNIQUE global; dua index kategori case-insensitive',
  format('sku=%s alias=%s root=%s child=%s',
    EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public' AND tablename='products'
      AND indexdef ILIKE '%UNIQUE%' AND indexdef ILIKE '%(sku)%'),
    EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public' AND tablename='product_aliases'
      AND indexdef ILIKE '%UNIQUE%' AND indexdef ILIKE '%alias_normalized%'),
    EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public' AND indexname='uq_categories_root_name_ci'),
    EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public' AND indexname='uq_categories_child_name_ci')),
  EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public' AND tablename='products'
      AND indexdef ILIKE '%UNIQUE%' AND indexdef ILIKE '%(sku)%')
  AND EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public' AND tablename='product_aliases'
      AND indexdef ILIKE '%UNIQUE%' AND indexdef ILIKE '%alias_normalized%')
  AND EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public' AND indexname='uq_categories_root_name_ci')
  AND EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public' AND indexname='uq_categories_child_name_ci');

-- ADMIN membuat fixture root/child dan satuan.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _md_fixture WHERE role_code='ADMIN'))::TEXT, true);

SELECT pg_temp.catat_rpc(10, 'ADMIN membuat kategori root', '{ok:true}', r, NULL)
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-Root', NULL, true, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(11, 'ADMIN membuat kategori child', '{ok:true}', r, NULL)
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-Child',
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Root'),
  true, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(12, 'ADMIN duplicate kategori beda huruf besar-kecil ditolak', '{ok:false, MD01}', r, 'MD01')
FROM (SELECT public.master_category_upsert(
  upper((SELECT value FROM _md_values WHERE key='prefix') || '-root'), NULL, true, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(13, 'ADMIN kedalaman kategori ketiga ditolak', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-Grandchild',
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Child'),
  true, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(14, 'ADMIN membuat kategori inactive', '{ok:true}', r, NULL)
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-Inactive', NULL, false, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(15, 'ADMIN membuat satuan dasar integer', '{ok:true}', r, NULL)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-EA',
  'Each', false, true, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(16, 'ADMIN membuat satuan pecahan', '{ok:true}', r, NULL)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-KG',
  'Kilogram', true, true, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(17, 'ADMIN membuat satuan inactive', '{ok:true}', r, NULL)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-OFF',
  'Inactive unit', false, false, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(18, 'ADMIN duplicate kode satuan ditolak', '{ok:false, MD01}', r, 'MD01')
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-EA',
  'Duplicate', false, true, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(19, 'Kategori dengan child aktif tidak dapat dinonaktifkan', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-Root',
  NULL, false,
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Root')
) AS r) q;

SELECT pg_temp.catat_rpc(84, 'ADMIN membuat satuan aktif yang tidak dipakai', '{ok:true}', r, NULL)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-UNUSED',
  'Unused unit', false, true, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(85, 'ADMIN membuat satuan pecahan yang tidak dipakai', '{ok:true}', r, NULL)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-FRACEMPTY',
  'Unused fractional unit', true, true, NULL
) AS r) q;

-- ADMIN membuat produk, menguji SKU, satuan pecahan, update, active, dan alias.
SELECT pg_temp.catat_rpc(20, 'ADMIN membuat produk pertama dengan SKU otomatis', '{ok:true}', r, NULL)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _md_values WHERE key='prefix') || '-Product-A',
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Child'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  2, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(21, 'ADMIN membuat produk kedua dengan SKU berbeda', '{ok:true}', r, NULL)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _md_values WHERE key='prefix') || '-Product-B',
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Root'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(86, 'Kategori dengan produk aktif tidak dapat dinonaktifkan', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-Child',
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Root'),
  false,
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Child')
) AS r) q;

SELECT pg_temp.catat_rpc(87, 'ADMIN membuat kategori aktif tanpa referensi', '{ok:true}', r, NULL)
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-Safe-Deactivate',
  NULL, true, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(88, 'Kategori tanpa child/produk aktif dapat dinonaktifkan', '{ok:true}', r, NULL)
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-Safe-Deactivate',
  NULL, false,
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Safe-Deactivate')
) AS r) q;

SELECT pg_temp.catat_rpc(89, 'Satuan yang dipakai produk aktif tidak dapat dinonaktifkan', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-EA',
  'Each', false, false,
  (SELECT id FROM public.units
   WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA')
) AS r) q;

SELECT pg_temp.catat(
  22, 'SKU otomatis berformat SKU-000001 dan unik',
  'kedua SKU sesuai ^SKU-[0-9]{6,}$ dan berbeda',
  string_agg(sku, ', ' ORDER BY sku),
  count(*) = 2 AND count(DISTINCT sku) = 2
    AND bool_and(sku ~ '^SKU-[0-9]{6,}$')
)
FROM public.products
WHERE name IN (
  (SELECT value FROM _md_values WHERE key='prefix') || '-Product-A',
  (SELECT value FROM _md_values WHERE key='prefix') || '-Product-B'
);

SELECT pg_temp.catat_rpc(23, 'ADMIN menolak min_stock pecahan untuk unit integer', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_create(
  (SELECT value FROM _md_values WHERE key='prefix') || '-Fraction-Reject',
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Root'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  1.5, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(24, 'ADMIN menerima min_stock pecahan untuk unit fractional', '{ok:true}', r, NULL)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _md_values WHERE key='prefix') || '-Fraction-Allow',
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Root'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-KG'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-KG'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-KG'),
  1.5, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(90, 'Satuan pecahan dengan produk min_stock pecahan tidak dapat diubah ke integer', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-KG',
  'Kilogram', false, true,
  (SELECT id FROM public.units
   WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-KG')
) AS r) q;

SELECT pg_temp.catat_rpc(91, 'Satuan aktif yang tidak dipakai dapat dinonaktifkan', '{ok:true}', r, NULL)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-UNUSED',
  'Unused unit', false, false,
  (SELECT id FROM public.units
   WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-UNUSED')
) AS r) q;

SELECT pg_temp.catat_rpc(92, 'Satuan pecahan tanpa produk pecahan dapat diubah ke integer', '{ok:true}', r, NULL)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _md_values WHERE key='prefix') || '-FRACEMPTY',
  'Unused fractional unit', false, true,
  (SELECT id FROM public.units
   WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-FRACEMPTY')
) AS r) q;

SELECT pg_temp.catat_rpc(93, 'Produk dengan kategori inactive ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_create(
  (SELECT value FROM _md_values WHERE key='prefix') || '-InactiveRef-Category',
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Inactive'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(94, 'Produk dengan satuan dasar inactive ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_create(
  (SELECT value FROM _md_values WHERE key='prefix') || '-InactiveRef-Base',
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Root'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-OFF'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(95, 'Produk dengan satuan pembelian inactive ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_create(
  (SELECT value FROM _md_values WHERE key='prefix') || '-InactiveRef-Purchase',
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Root'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-OFF'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(96, 'Produk dengan satuan penjualan inactive ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_create(
  (SELECT value FROM _md_values WHERE key='prefix') || '-InactiveRef-Sale',
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Root'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-OFF'),
  0, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(106, 'Update produk dengan satuan inactive ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_update(
  (SELECT id FROM public.products
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Product-A'),
  (SELECT value FROM _md_values WHERE key='prefix') || '-InactiveRef-Update',
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Root'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-OFF'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  2, NULL, true
) AS r) q;

SELECT pg_temp.catat_rpc(25, 'ADMIN memperbarui produk tanpa mengubah SKU', '{ok:true}', r, NULL)
FROM (SELECT public.master_product_update(
  (SELECT id FROM public.products
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Product-A'),
  (SELECT value FROM _md_values WHERE key='prefix') || '-Product-A-Updated',
  (SELECT id FROM public.categories
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Child'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _md_values WHERE key='prefix') || '-EA'),
  2, NULL, true
) AS r) q;

SELECT pg_temp.catat_rpc(26, 'ADMIN menonaktifkan produk', '{ok:true}', r, NULL)
FROM (SELECT public.master_product_set_active(
  (SELECT id FROM public.products
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Product-B'),
  false
) AS r) q;

SELECT pg_temp.catat_rpc(27, 'ADMIN menambah alias yang dinormalisasi', '{ok:true}', r, NULL)
FROM (SELECT public.master_alias_add(
  (SELECT id FROM public.products
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Product-A-Updated'),
  '  ' || upper((SELECT value FROM _md_values WHERE key='prefix')) || '   Premium  '
) AS r) q;

SELECT pg_temp.catat(
  28, 'Alias dinormalisasi lowercase dan spasi tunggal',
  lower((SELECT value FROM _md_values WHERE key='prefix') || ' premium'),
  (SELECT alias_normalized FROM public.product_aliases
   WHERE alias_normalized=lower((SELECT value FROM _md_values WHERE key='prefix') || ' premium')),
  EXISTS (SELECT 1 FROM public.product_aliases
    WHERE alias_normalized=lower((SELECT value FROM _md_values WHERE key='prefix') || ' premium'))
);

SELECT pg_temp.catat_rpc(29, 'Alias duplikat global setelah normalisasi ditolak', '{ok:false, MD01}', r, 'MD01')
FROM (SELECT public.master_alias_add(
  (SELECT id FROM public.products
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Product-B'),
  upper((SELECT value FROM _md_values WHERE key='prefix') || ' premium')
) AS r) q;

SELECT pg_temp.catat_rpc(30, 'ADMIN menghapus alias melalui RPC', '{ok:true}', r, NULL)
FROM (SELECT public.master_alias_remove(
  (SELECT id FROM public.product_aliases
   WHERE alias_normalized=lower((SELECT value FROM _md_values WHERE key='prefix') || ' premium'))
) AS r) q;

SELECT pg_temp.catat(
  31, 'Alias terhapus setelah master_alias_remove',
  '0 baris',
  count(*)::TEXT,
  count(*) = 0
)
FROM public.product_aliases
WHERE alias_normalized=lower((SELECT value FROM _md_values WHERE key='prefix') || ' premium');

SELECT pg_temp.catat_rpc(32, 'ADMIN menambah alias inactive untuk uji RLS', '{ok:true}', r, NULL)
FROM (SELECT public.master_alias_add(
  (SELECT id FROM public.products
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Product-A-Updated'),
  (SELECT value FROM _md_values WHERE key='prefix') || '-Hidden-Alias'
) AS r) q;

-- Seed alias inactive secara langsung hanya sebagai fixture transaksi verifikasi.
RESET ROLE;
UPDATE public.product_aliases
SET is_active = false
WHERE alias_normalized = (
  SELECT lower(value || '-hidden-alias') FROM _md_values WHERE key='prefix'
);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _md_fixture WHERE role_code='ADMIN'))::TEXT, true);

SELECT pg_temp.catat_rpc(33, 'ADMIN menetapkan HPP referensi dengan alasan', '{ok:true}', r, NULL)
FROM (SELECT public.master_cost_set(
  (SELECT id FROM public.products
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Product-A-Updated'),
  12500, 'Harga invoice terbaru untuk acuan margin'
) AS r) q;

SELECT pg_temp.catat_rpc(34, 'master_cost_set tanpa alasan ditolak MD02', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_cost_set(
  (SELECT id FROM public.products
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Product-A-Updated'),
  13000, '   '
) AS r) q;

SELECT pg_temp.catat_rpc(35, 'ADMIN membaca HPP produk melalui RPC', '{ok:true}', r, NULL)
FROM (SELECT public.master_cost_get(
  (SELECT id FROM public.products
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Product-A-Updated')
) AS r) q;

SELECT pg_temp.catat_rpc(36, 'ADMIN membaca daftar HPP dengan filter dan paginasi', '{ok:true}', r, NULL)
FROM (SELECT public.master_cost_list(
  (SELECT value FROM _md_values WHERE key='prefix'), NULL, true, 1, 0
) AS r) q;

SELECT pg_temp.catat(
  97, 'master_cost_get menampilkan produk yang belum memiliki HPP',
  'ok=true; reference_cost=null',
  r::TEXT,
  r->>'ok' = 'true'
    AND r#>'{data,reference_cost}' = 'null'::JSONB
)
FROM (SELECT public.master_cost_get(
  (SELECT id FROM public.products
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Product-B')
) AS r) q;

SELECT pg_temp.catat(
  98, 'master_cost_get produk yang tidak ada tetap MD03',
  'ok=false; code=MD03',
  r::TEXT,
  r->>'ok' = 'false' AND r->>'code' = 'MD03'
)
FROM (SELECT public.master_cost_get(gen_random_uuid()) AS r) q;

SELECT pg_temp.catat(
  100, 'master_cost_list mencakup produk tanpa HPP',
  'produk ditemukan; reference_cost=null; has_cost=false; total=1',
  r::TEXT,
  r->>'ok' = 'true'
    AND r #>> '{data,total}' = '1'
    AND r #> '{data,items,0,reference_cost}' = 'null'::JSONB
    AND r #> '{data,items,0,has_cost}' = 'false'::JSONB
)
FROM (SELECT public.master_cost_list(
  (SELECT value FROM _md_values WHERE key='prefix') || '-Product-B',
  NULL, NULL, 10, 0
) AS r) q;

SELECT pg_temp.catat(
  101, 'master_cost_list menandai produk ber-HPP',
  'reference_cost=12500; has_cost=true; total=1',
  r::TEXT,
  r->>'ok' = 'true'
    AND r #>> '{data,total}' = '1'
    AND r #>> '{data,items,0,reference_cost}' = '12500'
    AND r #> '{data,items,0,has_cost}' = 'true'::JSONB
)
FROM (SELECT public.master_cost_list(
  (SELECT value FROM _md_values WHERE key='prefix') || '-Product-A-Updated',
  NULL, NULL, 10, 0
) AS r) q;

-- Tanpa login: AUTH1 pada setiap RPC tulis dan baca.
SELECT set_config('request.jwt.claims', '', true);
SELECT pg_temp.catat_rpc(40, 'Tanpa login master_category_upsert -> AUTH1', '{ok:false, AUTH1}',
  public.master_category_upsert((SELECT value FROM _md_values WHERE key='prefix') || '-NoAuth', NULL, true, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(41, 'Tanpa login master_unit_upsert -> AUTH1', '{ok:false, AUTH1}',
  public.master_unit_upsert((SELECT value FROM _md_values WHERE key='prefix') || '-NOAUTH', 'NoAuth', false, true, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(42, 'Tanpa login master_product_create -> AUTH1', '{ok:false, AUTH1}',
  public.master_product_create((SELECT value FROM _md_values WHERE key='prefix') || '-NoAuth', NULL, NULL, NULL, NULL, 0, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(43, 'Tanpa login master_product_update -> AUTH1', '{ok:false, AUTH1}',
  public.master_product_update(NULL, 'NoAuth', NULL, NULL, NULL, NULL, 0, NULL, true), 'AUTH1');
SELECT pg_temp.catat_rpc(44, 'Tanpa login master_product_set_active -> AUTH1', '{ok:false, AUTH1}',
  public.master_product_set_active(NULL, true), 'AUTH1');
SELECT pg_temp.catat_rpc(45, 'Tanpa login master_alias_add -> AUTH1', '{ok:false, AUTH1}',
  public.master_alias_add(NULL, (SELECT value FROM _md_values WHERE key='prefix') || '-NoAuth'), 'AUTH1');
SELECT pg_temp.catat_rpc(46, 'Tanpa login master_alias_remove -> AUTH1', '{ok:false, AUTH1}',
  public.master_alias_remove(NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(47, 'Tanpa login master_cost_set -> AUTH1', '{ok:false, AUTH1}',
  public.master_cost_set(NULL, 0, 'tanpa login'), 'AUTH1');
SELECT pg_temp.catat_rpc(48, 'Tanpa login master_cost_get -> AUTH1', '{ok:false, AUTH1}',
  public.master_cost_get(NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(49, 'Tanpa login master_cost_list -> AUTH1', '{ok:false, AUTH1}',
  public.master_cost_list((SELECT value FROM _md_values WHERE key='prefix'), NULL, NULL, 10, 0), 'AUTH1');

-- OWNER ditolak pada semua RPC tulis dan diizinkan pada kedua RPC baca biaya.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _md_fixture WHERE role_code='OWNER'))::TEXT, true);
SELECT pg_temp.catat_rpc(50, 'OWNER master_category_upsert -> AUTH2', '{ok:false, AUTH2}',
  public.master_category_upsert((SELECT value FROM _md_values WHERE key='prefix') || '-Owner-Denied', NULL, true, NULL), 'AUTH2');
SELECT pg_temp.catat_rpc(51, 'OWNER master_unit_upsert -> AUTH2', '{ok:false, AUTH2}',
  public.master_unit_upsert((SELECT value FROM _md_values WHERE key='prefix') || '-OWNER', 'Owner', false, true, NULL), 'AUTH2');
SELECT pg_temp.catat_rpc(52, 'OWNER master_product_create -> AUTH2', '{ok:false, AUTH2}',
  public.master_product_create((SELECT value FROM _md_values WHERE key='prefix') || '-Owner', NULL, NULL, NULL, NULL, 0, NULL), 'AUTH2');
SELECT pg_temp.catat_rpc(53, 'OWNER master_product_update -> AUTH2', '{ok:false, AUTH2}',
  public.master_product_update(NULL, 'Owner', NULL, NULL, NULL, NULL, 0, NULL, true), 'AUTH2');
SELECT pg_temp.catat_rpc(54, 'OWNER master_product_set_active -> AUTH2', '{ok:false, AUTH2}',
  public.master_product_set_active(NULL, true), 'AUTH2');
SELECT pg_temp.catat_rpc(55, 'OWNER master_alias_add -> AUTH2', '{ok:false, AUTH2}',
  public.master_alias_add(NULL, (SELECT value FROM _md_values WHERE key='prefix') || '-Owner'), 'AUTH2');
SELECT pg_temp.catat_rpc(56, 'OWNER master_alias_remove -> AUTH2', '{ok:false, AUTH2}',
  public.master_alias_remove(NULL), 'AUTH2');
SELECT pg_temp.catat_rpc(57, 'OWNER master_cost_set -> AUTH2', '{ok:false, AUTH2}',
  public.master_cost_set(NULL, 0, 'owner ditolak'), 'AUTH2');
SELECT pg_temp.catat_rpc(58, 'OWNER membaca HPP produk melalui RPC', '{ok:true}', r, NULL)
FROM (SELECT public.master_cost_get(
  (SELECT id FROM public.products
   WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Product-A-Updated')
) AS r) q;
SELECT pg_temp.catat_rpc(59, 'OWNER membaca daftar HPP melalui RPC', '{ok:true}', r, NULL)
FROM (SELECT public.master_cost_list(
  (SELECT value FROM _md_values WHERE key='prefix'), NULL, NULL, 10, 0
) AS r) q;
-- Ulangi penolakan yang sama untuk memastikan audit tanpa deduplikasi.
SELECT pg_temp.catat_rpc(60, 'OWNER mengulang penolakan kategori tetap AUTH2', '{ok:false, AUTH2}',
  public.master_category_upsert((SELECT value FROM _md_values WHERE key='prefix') || '-Owner-Denied', NULL, true, NULL), 'AUTH2');

-- CASHIER ditolak pada seluruh RPC tulis dan kedua RPC baca HPP.
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _md_fixture WHERE role_code='CASHIER'))::TEXT, true);
SELECT pg_temp.catat_rpc(61, 'CASHIER master_category_upsert -> AUTH2', '{ok:false, AUTH2}',
  public.master_category_upsert((SELECT value FROM _md_values WHERE key='prefix') || '-Cashier', NULL, true, NULL), 'AUTH2');
SELECT pg_temp.catat_rpc(62, 'CASHIER master_unit_upsert -> AUTH2', '{ok:false, AUTH2}',
  public.master_unit_upsert((SELECT value FROM _md_values WHERE key='prefix') || '-CASHIER', 'Cashier', false, true, NULL), 'AUTH2');
SELECT pg_temp.catat_rpc(63, 'CASHIER master_product_create -> AUTH2', '{ok:false, AUTH2}',
  public.master_product_create((SELECT value FROM _md_values WHERE key='prefix') || '-Cashier', NULL, NULL, NULL, NULL, 0, NULL), 'AUTH2');
SELECT pg_temp.catat_rpc(64, 'CASHIER master_product_update -> AUTH2', '{ok:false, AUTH2}',
  public.master_product_update(NULL, 'Cashier', NULL, NULL, NULL, NULL, 0, NULL, true), 'AUTH2');
SELECT pg_temp.catat_rpc(65, 'CASHIER master_product_set_active -> AUTH2', '{ok:false, AUTH2}',
  public.master_product_set_active(NULL, true), 'AUTH2');
SELECT pg_temp.catat_rpc(66, 'CASHIER master_alias_add -> AUTH2', '{ok:false, AUTH2}',
  public.master_alias_add(NULL, (SELECT value FROM _md_values WHERE key='prefix') || '-Cashier'), 'AUTH2');
SELECT pg_temp.catat_rpc(67, 'CASHIER master_alias_remove -> AUTH2', '{ok:false, AUTH2}',
  public.master_alias_remove(NULL), 'AUTH2');
SELECT pg_temp.catat_rpc(68, 'CASHIER master_cost_set -> AUTH2', '{ok:false, AUTH2}',
  public.master_cost_set(NULL, 0, 'cashier ditolak'), 'AUTH2');
SELECT pg_temp.catat_rpc(69, 'CASHIER master_cost_get -> AUTH2', '{ok:false, AUTH2}',
  public.master_cost_get(NULL), 'AUTH2');
SELECT pg_temp.catat_rpc(70, 'CASHIER master_cost_list -> AUTH2', '{ok:false, AUTH2}',
  public.master_cost_list((SELECT value FROM _md_values WHERE key='prefix'), NULL, NULL, 10, 0), 'AUTH2');

SELECT pg_temp.catat(
  71, 'CASHIER hanya melihat row aktif pada tabel master',
  '0 row inactive terlihat pada categories/units/products/aliases',
  format('categories=%s units=%s products=%s aliases=%s',
    (SELECT count(*) FROM public.categories
     WHERE NOT is_active AND name LIKE (SELECT value FROM _md_values WHERE key='prefix') || '%'),
    (SELECT count(*) FROM public.units
     WHERE NOT is_active AND code LIKE (SELECT value FROM _md_values WHERE key='prefix') || '%'),
    (SELECT count(*) FROM public.products
     WHERE NOT is_active AND name LIKE (SELECT value FROM _md_values WHERE key='prefix') || '%'),
    (SELECT count(*) FROM public.product_aliases
     WHERE NOT is_active AND alias_normalized LIKE (SELECT value FROM _md_values WHERE key='prefix') || '%')),
  (SELECT count(*) FROM public.categories
   WHERE NOT is_active AND name LIKE (SELECT value FROM _md_values WHERE key='prefix') || '%') = 0
  AND (SELECT count(*) FROM public.units
   WHERE NOT is_active AND code LIKE (SELECT value FROM _md_values WHERE key='prefix') || '%') = 0
  AND (SELECT count(*) FROM public.products
   WHERE NOT is_active AND name LIKE (SELECT value FROM _md_values WHERE key='prefix') || '%') = 0
  AND (SELECT count(*) FROM public.product_aliases
   WHERE NOT is_active AND alias_normalized LIKE (SELECT value FROM _md_values WHERE key='prefix') || '%') = 0
);

RESET ROLE;

-- Keunikan dan perlindungan audit pada data hasil fixture.
DO $sku_immutable$
DECLARE
  v_id UUID;
  v_sku TEXT;
BEGIN
  SELECT id, sku INTO v_id, v_sku
  FROM public.products
  WHERE name=(SELECT value FROM _md_values WHERE key='prefix') || '-Product-A-Updated';

  IF v_id IS NULL THEN
    PERFORM pg_temp.catat(72, 'SKU tidak dapat diubah', 'check_violation', 'fixture produk tidak ditemukan', false);
  ELSE
    BEGIN
      UPDATE public.products SET sku = v_sku || '-changed' WHERE id = v_id;
      PERFORM pg_temp.catat(72, 'SKU tidak dapat diubah', 'check_violation', 'UPDATE lolos', false);
    EXCEPTION WHEN check_violation THEN
      PERFORM pg_temp.catat(72, 'SKU tidak dapat diubah', 'check_violation', SQLERRM, true);
    END;
  END IF;
END;
$sku_immutable$;

INSERT INTO _verifikasi
SELECT 80, 'Audit SUCCESS untuk seluruh delapan RPC mutasi ADMIN',
  '8 action tercatat SUCCESS',
  string_agg(action || '=' || action_count, ', ' ORDER BY action),
  count(*) = 8 AND bool_and(action_count >= 1)
FROM (
  SELECT action, count(*) AS action_count
  FROM public.audit_logs
  WHERE actor_user_id = (SELECT user_id FROM _md_fixture WHERE role_code='ADMIN')
    AND outcome = 'SUCCESS'
    AND created_at >= transaction_timestamp()
    AND action IN (
      'master_category_upsert','master_unit_upsert','master_product_create',
      'master_product_update','master_product_set_active','master_alias_add',
      'master_alias_remove','master_cost_set'
    )
  GROUP BY action
) s;

INSERT INTO _verifikasi
SELECT 81, 'Audit AUTH2 tercatat tanpa deduplikasi',
  'OWNER mengulang action yang sama menghasilkan >=2 audit DENIED',
  count(*)::TEXT,
  count(*) >= 2
FROM public.audit_logs
WHERE actor_user_id = (SELECT user_id FROM _md_fixture WHERE role_code='OWNER')
  AND action = 'master_category_upsert'
  AND outcome = 'DENIED'
  AND created_at >= transaction_timestamp()
  AND new_values->>'name' = (SELECT value FROM _md_values WHERE key='prefix') || '-Owner-Denied';

INSERT INTO _verifikasi
SELECT 82, 'Audit DENIED dicatat untuk penolakan tanpa login',
  '>=10 baris DENIED dengan actor_user_id NULL',
  count(*)::TEXT,
  count(*) >= 10
FROM public.audit_logs
WHERE actor_user_id IS NULL AND outcome = 'DENIED'
  AND action IN (
    'master_category_upsert','master_unit_upsert','master_product_create',
    'master_product_update','master_product_set_active','master_alias_add',
    'master_alias_remove','master_cost_set','master_cost_get','master_cost_list'
  )
  AND created_at >= transaction_timestamp();

INSERT INTO _verifikasi
SELECT 83, 'Setiap mutator mencatat penolakan OWNER dan CASHIER',
  'masing-masing delapan action mempunyai >=2 audit DENIED',
  string_agg(action || '=' || action_count, ', ' ORDER BY action),
  count(*) = 8 AND bool_and(action_count >= 2)
FROM (
  SELECT action, count(*) AS action_count
  FROM public.audit_logs
  WHERE actor_user_id IN (
      SELECT user_id FROM _md_fixture WHERE role_code IN ('OWNER', 'CASHIER')
    )
    AND outcome = 'DENIED'
    AND created_at >= transaction_timestamp()
    AND action IN (
      'master_category_upsert','master_unit_upsert','master_product_create',
      'master_product_update','master_product_set_active','master_alias_add',
      'master_alias_remove','master_cost_set'
    )
  GROUP BY action
) denied;

INSERT INTO _verifikasi
SELECT 102, 'Audit DENIED untuk kategori dengan child/produk aktif',
'2 audit master_category_upsert/DENIED dengan is_active=false',
count(*)::TEXT,
count(*) = 2
FROM public.audit_logs
WHERE actor_user_id = (SELECT user_id FROM _md_fixture WHERE role_code='ADMIN')
AND action = 'master_category_upsert'
AND outcome = 'DENIED'
AND created_at >= transaction_timestamp()
AND new_values->>'is_active' = 'false'
AND new_values->>'name' IN (
  (SELECT value FROM _md_values WHERE key='prefix') || '-Root',
  (SELECT value FROM _md_values WHERE key='prefix') || '-Child'
);

INSERT INTO _verifikasi
SELECT 103, 'Audit DENIED untuk satuan dipakai/pecahan',
'2 audit master_unit_upsert/DENIED',
count(*)::TEXT,
count(*) = 2
FROM public.audit_logs
WHERE actor_user_id = (SELECT user_id FROM _md_fixture WHERE role_code='ADMIN')
AND action = 'master_unit_upsert'
AND outcome = 'DENIED'
AND created_at >= transaction_timestamp()
AND (
  (new_values->>'code' = (SELECT value FROM _md_values WHERE key='prefix') || '-EA'
    AND new_values->>'is_active' = 'false')
  OR
  (new_values->>'code' = (SELECT value FROM _md_values WHERE key='prefix') || '-KG'
    AND new_values->>'allow_fraction' = 'false')
);

INSERT INTO _verifikasi
SELECT 104, 'Audit DENIED untuk referensi produk inactive',
'4 audit master_product_create dan 1 master_product_update',
count(*)::TEXT,
count(*) = 5
FROM public.audit_logs
WHERE actor_user_id = (SELECT user_id FROM _md_fixture WHERE role_code='ADMIN')
AND action IN ('master_product_create', 'master_product_update')
AND outcome = 'DENIED'
AND created_at >= transaction_timestamp()
AND new_values->>'name' LIKE (SELECT value FROM _md_values WHERE key='prefix') || '-InactiveRef-%';

INSERT INTO _verifikasi
SELECT 105, 'Denial create kategori/satuan memiliki old_values NULL',
'2 audit denial p_id NULL dengan old_values NULL',
count(*)::TEXT,
count(*) = 2
FROM public.audit_logs
WHERE actor_user_id = (SELECT user_id FROM _md_fixture WHERE role_code='ADMIN')
AND outcome = 'DENIED'
AND created_at >= transaction_timestamp()
AND old_values IS NULL
AND (
  (action = 'master_category_upsert'
    AND new_values->>'name' = upper((SELECT value FROM _md_values WHERE key='prefix') || '-root'))
  OR
  (action = 'master_unit_upsert'
    AND new_values->>'name' = 'Duplicate')
);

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
FROM _verifikasi
ORDER BY urut;

ROLLBACK;
