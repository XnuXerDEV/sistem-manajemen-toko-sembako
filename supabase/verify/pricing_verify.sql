-- ============================================================================
-- supabase/verify/pricing_verify.sql
-- Tahap 4b: konversi, harga, margin, RLS, dan audit.
-- Jalankan seluruh skrip sekali jalan sebagai role postgres; semua fixture
-- berada dalam satu transaksi dan dikembalikan oleh ROLLBACK.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut INTEGER PRIMARY KEY,
  pemeriksaan TEXT NOT NULL,
  hasil_diharapkan TEXT NOT NULL,
  hasil_aktual TEXT,
  lulus BOOLEAN
) ON COMMIT DROP;

CREATE TEMP TABLE _pricing_fixture (
  role_code TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;

CREATE TEMP TABLE _pricing_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

INSERT INTO _pricing_values (key, value)
VALUES ('prefix', 'pv-' || replace(gen_random_uuid()::TEXT, '-', ''));

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _pricing_fixture, _pricing_values TO authenticated;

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
        'pricing-' || lower(v_role) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid',
        now(), now()
      );
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Pricing fixture ' || v_role, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;

    INSERT INTO _pricing_fixture VALUES (v_role, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

INSERT INTO _verifikasi
SELECT 1, 'RLS ENABLE dan FORCE pada empat tabel harga/konversi',
  'semua relrowsecurity=true dan relforcerowsecurity=true',
  string_agg(format('%s:%s/%s', c.relname, c.relrowsecurity, c.relforcerowsecurity),
    ', ' ORDER BY c.relname),
  count(*) = 4 AND bool_and(c.relrowsecurity AND c.relforcerowsecurity)
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relname IN (
    'product_unit_conversions','product_prices','price_histories','pricing_settings'
  )
  AND c.relkind = 'r';

INSERT INTO _verifikasi
SELECT 2, 'Privilege tabel harga/konversi',
  'authenticated SELECT saja pada conversions/prices/histories; pricing_settings tanpa hak; anon/service_role tanpa hak',
  string_agg(format('%s auth(sel/ins/upd/del)=%s/%s/%s/%s anon_sel=%s service_sel=%s',
    t.relname,
    has_table_privilege('authenticated', t.oid, 'SELECT'),
    has_table_privilege('authenticated', t.oid, 'INSERT'),
    has_table_privilege('authenticated', t.oid, 'UPDATE'),
    has_table_privilege('authenticated', t.oid, 'DELETE'),
    has_table_privilege('anon', t.oid, 'SELECT'),
    has_table_privilege('service_role', t.oid, 'SELECT')), '; ' ORDER BY t.relname),
  count(*) = 4 AND bool_and(
    NOT has_table_privilege('anon', t.oid, 'SELECT')
    AND NOT has_table_privilege('service_role', t.oid, 'SELECT')
    AND NOT has_table_privilege('authenticated', t.oid, 'INSERT')
    AND NOT has_table_privilege('authenticated', t.oid, 'UPDATE')
    AND NOT has_table_privilege('authenticated', t.oid, 'DELETE')
    AND CASE WHEN t.relname = 'pricing_settings'
      THEN NOT has_table_privilege('authenticated', t.oid, 'SELECT')
      ELSE has_table_privilege('authenticated', t.oid, 'SELECT')
    END
  )
FROM pg_class t
JOIN pg_namespace n ON n.oid = t.relnamespace
WHERE n.nspname = 'public'
  AND t.relname IN (
    'product_unit_conversions','product_prices','price_histories','pricing_settings'
  )
  AND t.relkind = 'r';

INSERT INTO _verifikasi
SELECT 3, 'RLS pricing_settings default-deny tanpa policy',
  'FORCE RLS dan tidak ada policy',
  format('enabled=%s forced=%s policies=%s',
    c.relrowsecurity, c.relforcerowsecurity,
    (SELECT count(*) FROM pg_policies
     WHERE schemaname='public' AND tablename='pricing_settings')),
  c.relrowsecurity AND c.relforcerowsecurity
    AND NOT EXISTS (
      SELECT 1 FROM pg_policies
      WHERE schemaname='public' AND tablename='pricing_settings'
    )
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname='public' AND c.relname='pricing_settings' AND c.relkind='r';

INSERT INTO _verifikasi
SELECT 4, 'Privilege RPC baru',
  'authenticated EXECUTE; anon dan service_role tidak',
  string_agg(format('%s auth=%s anon=%s service=%s', p.proname,
    has_function_privilege('authenticated', p.oid, 'EXECUTE'),
    has_function_privilege('anon', p.oid, 'EXECUTE'),
    has_function_privilege('service_role', p.oid, 'EXECUTE')), '; ' ORDER BY p.proname),
  count(*) = 6 AND bool_and(
    has_function_privilege('authenticated', p.oid, 'EXECUTE')
    AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
    AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')
  )
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname='public'
  AND p.proname IN (
    'master_conversion_set','master_conversion_remove','master_price_set',
    'master_price_deactivate','master_pricing_settings_get','master_pricing_margin_set'
  );

WITH trigram_indexes AS (
  SELECT index_class.relname AS index_name, table_class.relname AS table_name
  FROM pg_index index_meta
  JOIN pg_class index_class ON index_class.oid = index_meta.indexrelid
  JOIN pg_namespace index_schema ON index_schema.oid = index_class.relnamespace
  JOIN pg_class table_class ON table_class.oid = index_meta.indrelid
  JOIN pg_namespace table_schema ON table_schema.oid = table_class.relnamespace
  JOIN pg_am access_method ON access_method.oid = index_class.relam
  JOIN pg_opclass operator_class ON operator_class.oid = ANY(index_meta.indclass)
  WHERE index_schema.nspname = 'public'
    AND table_schema.nspname = 'public'
    AND access_method.amname = 'gin'
    AND operator_class.opcname = 'gin_trgm_ops'
)
INSERT INTO _verifikasi
SELECT 5, 'Indeks harga dan pencarian SKU',
  'GIN trigram produk/nama dan alias; btree lower(sku)',
  format('product_name=%s alias=%s sku=%s',
    EXISTS (SELECT 1 FROM trigram_indexes
      WHERE index_name='idx_products_name_trgm' AND table_name='products'),
    EXISTS (SELECT 1 FROM trigram_indexes
      WHERE index_name='idx_product_aliases_alias_trgm' AND table_name='product_aliases'),
    EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public'
      AND indexname='idx_products_sku_lower'
      AND indexdef ILIKE '%lower(sku)%')),
  EXISTS (SELECT 1 FROM trigram_indexes
      WHERE index_name='idx_products_name_trgm' AND table_name='products')
    AND EXISTS (SELECT 1 FROM trigram_indexes
      WHERE index_name='idx_product_aliases_alias_trgm' AND table_name='product_aliases')
    AND EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public'
      AND indexname='idx_products_sku_lower' AND indexdef ILIKE '%lower(sku)%');

INSERT INTO _verifikasi
SELECT 6, 'Indeks unik harga aktif dan konversi produk/satuan',
  'unique aktif NORMAL per produk/unit; unique WHOLESALE per quantity; unique conversion pair',
  format('normal=%s wholesale=%s conversion=%s',
    EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public'
      AND indexname='uq_product_prices_active_normal'),
    EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public'
      AND indexname='uq_product_prices_active_wholesale'),
    EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public'
      AND tablename='product_unit_conversions' AND indexdef ILIKE '%UNIQUE%'
      AND indexdef ILIKE '%product_id, unit_id%')),
  EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public'
      AND indexname='uq_product_prices_active_normal')
    AND EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public'
      AND indexname='uq_product_prices_active_wholesale')
    AND EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='public'
      AND tablename='product_unit_conversions' AND indexdef ILIKE '%UNIQUE%'
      AND indexdef ILIKE '%product_id, unit_id%');

-- Fixtures are created through the ADMIN RPCs so their audit and validation
-- paths are exercised without retaining any records after ROLLBACK.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _pricing_fixture WHERE role_code='ADMIN'))::TEXT, true);

SELECT pg_temp.catat_rpc(10, 'ADMIN membuat kategori utama', 'ok=true', r)
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-Category', NULL, true, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(11, 'ADMIN membuat kategori target nonaktif', 'ok=true', r)
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-CategoryTarget', NULL, true, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(12, 'ADMIN membuat satuan dasar integer', 'ok=true', r)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-EA', 'Each', false, true, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(13, 'ADMIN membuat satuan pecahan', 'ok=true', r)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-KG', 'Kilogram', true, true, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(14, 'ADMIN membuat satuan non-pecahan tambahan', 'ok=true', r)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-BOX', 'Box', false, true, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(15, 'ADMIN membuat satuan konversi lepas', 'ok=true', r)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-PACK', 'Pack', false, true, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(16, 'ADMIN membuat satuan untuk uji inactive', 'ok=true', r)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-OFF', 'Inactive unit', false, false, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(17, 'ADMIN membuat satuan dasar khusus inactive', 'ok=true', r)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-BASEOFF', 'Base unit target', false, true, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(18, 'ADMIN membuat produk utama', 'ok=true', r)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-Main',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(19, 'ADMIN membuat produk tanpa HPP', 'ok=true', r)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-NoCost',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(20, 'ADMIN membuat produk lock biaya', 'ok=true', r)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-CostLock',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(21, 'ADMIN membuat produk lock harga', 'ok=true', r)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-PriceLock',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(22, 'ADMIN membuat produk lock konversi', 'ok=true', r)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-ConversionLock',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(23, 'ADMIN membuat produk untuk kategori inactive', 'ok=true', r)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-CategoryInactiveProduct',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CategoryTarget'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(24, 'ADMIN membuat produk untuk satuan inactive', 'ok=true', r)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-UnitInactiveProduct',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-BASEOFF'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-BASEOFF'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-BASEOFF'),
  0, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(120, 'ADMIN membuat produk uji peringatan HPP NORMAL', 'ok=true', r)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningNormal',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(121, 'ADMIN membuat produk uji peringatan HPP WHOLESALE', 'ok=true', r)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningWholesale',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(122, 'ADMIN membuat produk uji HPP di atas semua harga', 'ok=true', r)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningAbove',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(123, 'ADMIN membuat produk uji tanpa harga', 'ok=true', r)
FROM (SELECT public.master_product_create(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningNoPrice',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  0, NULL
) AS r) q;

SELECT pg_temp.catat_rpc(25, 'ADMIN menetapkan HPP produk utama', 'ok=true', r)
FROM (SELECT public.master_cost_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  1000, 'Fixture HPP utama'
) AS r) q;
SELECT pg_temp.catat_rpc(26, 'ADMIN menetapkan HPP lock biaya', 'ok=true', r)
FROM (SELECT public.master_cost_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostLock'),
  1000, 'Fixture HPP lock biaya'
) AS r) q;
SELECT pg_temp.catat_rpc(27, 'ADMIN menetapkan HPP lock harga', 'ok=true', r)
FROM (SELECT public.master_cost_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-PriceLock'),
  1000, 'Fixture HPP lock harga'
) AS r) q;
SELECT pg_temp.catat_rpc(124, 'ADMIN menetapkan HPP awal untuk uji harga NORMAL', 'ok=true', r)
FROM (SELECT public.master_cost_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningNormal'),
  1000, 'Fixture HPP awal NORMAL'
) AS r) q;
SELECT pg_temp.catat_rpc(125, 'ADMIN menetapkan HPP awal untuk uji harga WHOLESALE', 'ok=true', r)
FROM (SELECT public.master_cost_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningWholesale'),
  900, 'Fixture HPP awal WHOLESALE'
) AS r) q;
SELECT pg_temp.catat_rpc(126, 'ADMIN menetapkan HPP awal untuk uji harga di atas lantai', 'ok=true', r)
FROM (SELECT public.master_cost_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningAbove'),
  1000, 'Fixture HPP awal harga di atas lantai'
) AS r) q;
SELECT pg_temp.catat_rpc(127, 'ADMIN menetapkan HPP awal untuk produk tanpa harga', 'ok=true', r)
FROM (SELECT public.master_cost_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningNoPrice'),
  100, 'Fixture HPP tanpa harga'
) AS r) q;

SELECT pg_temp.catat_rpc(28, 'ADMIN menetapkan margin minimum', 'ok=true', r)
FROM (SELECT public.master_pricing_margin_set(20, 'Fixture batas margin') AS r) q;
SELECT pg_temp.catat_rpc(29, 'ADMIN membaca pengaturan margin', 'ok=true', r)
FROM (SELECT public.master_pricing_settings_get() AS r) q;

SELECT pg_temp.catat_rpc(30, 'ADMIN membuat konversi kilogram', 'ok=true', r)
FROM (SELECT public.master_conversion_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  2, 'Fixture faktor kilogram'
) AS r) q;
SELECT pg_temp.catat_rpc(31, 'ADMIN membuat konversi box', 'ok=true', r)
FROM (SELECT public.master_conversion_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-BOX'),
  12, 'Fixture faktor box'
) AS r) q;
SELECT pg_temp.catat_rpc(32, 'ADMIN membuat konversi lepas', 'ok=true', r)
FROM (SELECT public.master_conversion_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-PACK'),
  6, 'Fixture faktor pack'
) AS r) q;
SELECT pg_temp.catat_rpc(33, 'ADMIN membuat konversi untuk lock', 'ok=true', r)
FROM (SELECT public.master_conversion_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-ConversionLock'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-PACK'),
  3, 'Fixture faktor lock'
) AS r) q;
SELECT pg_temp.catat_rpc(128, 'ADMIN membuat konversi untuk uji HPP WHOLESALE', 'ok=true', r)
FROM (SELECT public.master_conversion_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningWholesale'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  2, 'Fixture faktor HPP WHOLESALE'
) AS r) q;

SELECT pg_temp.catat_rpc(34, 'ADMIN memperbarui satuan beli/jual ke box', 'ok=true', r)
FROM (SELECT public.master_product_update(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-Main',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-BOX'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-BOX'),
  0, NULL, true
) AS r) q;
SELECT pg_temp.catat_rpc(77, 'Nonaktifkan produk lock konversi setelah uji', 'ok=true', r)
FROM (SELECT public.master_product_set_active(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-ConversionLock'),
  false
) AS r) q;

SELECT pg_temp.catat_rpc(35, 'Konversi tidak dapat dihapus bila dipakai sebagai satuan beli/jual', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_conversion_remove(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-BOX'),
  'Uji satuan beli/jual'
) AS r) q;
SELECT pg_temp.catat_rpc(36, 'ADMIN menghapus konversi tanpa harga/referensi beli-jual', 'ok=true', r)
FROM (SELECT public.master_conversion_remove(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-PACK'),
  'Uji hapus konversi lepas'
) AS r) q;

SELECT pg_temp.catat_rpc(37, 'Harga NORMAL dasar tepat HPP diterima', 'ok=true', r)
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  'NORMAL',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  NULL, 1000, 'Harga dasar tepat HPP'
) AS r) q;

SELECT pg_temp.catat(
  38, 'master_price_set menyertakan peringatan margin rendah tanpa menolak',
  'ok=true; warnings berisi MARGIN_LOW',
  r::TEXT,
  r->>'ok' = 'true'
    AND EXISTS (
      SELECT 1 FROM jsonb_array_elements(r #> '{data,warnings}') w
      WHERE w->>'code' = 'MARGIN_LOW'
    )
)
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  'NORMAL',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  NULL, 1100, 'Perubahan harga untuk uji margin'
) AS r) q;

SELECT pg_temp.catat_rpc(39, 'Harga dasar 1 rupiah di bawah HPP ditolak', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  'NORMAL',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  NULL, 999, 'Harga di bawah HPP'
) AS r) q;

SELECT pg_temp.catat_rpc(40, 'Harga turunan tepat HPP dikali faktor diterima', 'ok=true', r)
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  'NORMAL',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  NULL, 2000, 'Harga kilogram tepat lantai'
) AS r) q;
SELECT pg_temp.catat_rpc(41, 'Harga turunan 1 rupiah di bawah lantai ditolak', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  'NORMAL',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  NULL, 1999, 'Harga kilogram di bawah lantai'
) AS r) q;
SELECT pg_temp.catat_rpc(113, 'Harga NORMAL konversi di atas lantai diterima', 'ok=true', r)
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  'NORMAL',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  NULL, 2500, 'Harga kilogram untuk grosir'
) AS r) q;

SELECT pg_temp.catat_rpc(42, 'Harga ditolak bila HPP referensi tidak ada', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-NoCost'),
  'NORMAL',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  NULL, 1000, 'Uji tanpa HPP'
) AS r) q;

SELECT pg_temp.catat_rpc(43, 'Faktor konversi tidak dapat diubah saat ada harga aktif', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_conversion_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  3, 'Uji perubahan faktor tertahan'
) AS r) q;
SELECT pg_temp.catat_rpc(44, 'Konversi tidak dapat dihapus selama memiliki harga', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_conversion_remove(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  'Uji hapus konversi bertarif'
) AS r) q;

SELECT pg_temp.catat_rpc(45, 'Harga WHOLESALE lebih rendah dari NORMAL diterima', 'ok=true', r)
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  'WHOLESALE',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  10, 1090, 'Harga grosir quantity 10'
) AS r) q;
SELECT pg_temp.catat_rpc(46, 'Harga WHOLESALE tier lebih besar dengan harga lebih rendah diterima', 'ok=true', r)
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  'WHOLESALE',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  20, 1080, 'Harga grosir quantity 20'
) AS r) q;
SELECT pg_temp.catat_rpc(47, 'Harga WHOLESALE sama/lebih tinggi dari NORMAL ditolak', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  'WHOLESALE',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  5, 1100, 'Harga grosir tidak lebih rendah'
) AS r) q;
SELECT pg_temp.catat_rpc(48, 'Harga tier quantity lebih besar tidak boleh lebih mahal', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  'WHOLESALE',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  20, 1095, 'Harga tier lebih besar lebih mahal'
) AS r) q;
SELECT pg_temp.catat_rpc(49, 'Quantity grosir pecahan diterima untuk satuan pecahan', 'ok=true', r)
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  'WHOLESALE',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  1.5, 2200, 'Quantity pecahan untuk kilogram'
) AS r) q;
SELECT pg_temp.catat_rpc(50, 'Quantity grosir pecahan ditolak untuk satuan integer', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  'WHOLESALE',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  0.5, 900, 'Quantity pecahan untuk each'
) AS r) q;
SELECT pg_temp.catat_rpc(51, 'Harga NORMAL tidak boleh diturunkan sampai harga grosir', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  'NORMAL',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  NULL, 1000, 'Uji lantai grosir'
) AS r) q;

SELECT pg_temp.catat_rpc(52, 'Harga NORMAL tidak dapat dinonaktifkan saat wholesale aktif', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_price_deactivate(
  (SELECT id FROM public.product_prices
   WHERE product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main')
     AND price_type='NORMAL'
     AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA')
     AND is_active),
  'Uji penonaktifan normal tertahan'
) AS r) q;

SELECT pg_temp.catat_rpc(129, 'ADMIN menetapkan harga NORMAL untuk uji peringatan HPP', 'ok=true', r)
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningNormal'),
  'NORMAL',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  NULL, 1100, 'Fixture harga normal untuk peringatan HPP'
) AS r) q;
SELECT pg_temp.catat_rpc(130, 'ADMIN menetapkan harga NORMAL turunan untuk uji HPP', 'ok=true', r)
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningWholesale'),
  'NORMAL',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  NULL, 2300, 'Fixture harga normal turunan untuk peringatan HPP'
) AS r) q;
SELECT pg_temp.catat_rpc(131, 'ADMIN menetapkan harga WHOLESALE turunan untuk uji HPP', 'ok=true', r)
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningWholesale'),
  'WHOLESALE',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  2, 1900, 'Fixture harga wholesale turunan untuk peringatan HPP'
) AS r) q;
SELECT pg_temp.catat_rpc(132, 'ADMIN menetapkan harga untuk uji tanpa peringatan', 'ok=true', r)
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningAbove'),
  'NORMAL',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  NULL, 1200, 'Fixture harga tetap di atas HPP'
) AS r) q;

WITH changed AS MATERIALIZED (
  SELECT public.master_cost_set(
    (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningNormal'),
    1200, 'Naikkan HPP melewati harga NORMAL'
  ) AS result
)
SELECT pg_temp.catat(
  133, 'HPP di atas NORMAL memberi satu PRICE_BELOW_COST dan tersimpan',
  'ok=true; reference_cost=1200; satu warning NORMAL floor_price=1200',
  result::TEXT,
  result->>'ok' = 'true'
    AND (result #>> '{data,reference_cost}')::NUMERIC = 1200
    AND jsonb_array_length(result #> '{data,warnings}') = 1
    AND result #>> '{data,warnings,0,code}' = 'PRICE_BELOW_COST'
    AND result #>> '{data,warnings,0,price_type}' = 'NORMAL'
    AND result #>> '{data,warnings,0,unit_id}' = (
      SELECT id::TEXT FROM public.units
      WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'
    )
    AND result #> '{data,warnings,0,min_quantity}' = 'null'::JSONB
    AND (result #>> '{data,warnings,0,price}')::NUMERIC = 1100
    AND (result #>> '{data,warnings,0,floor_price}')::NUMERIC = 1200
    AND result #>> '{data,warnings,0,price_id}' IS NOT NULL
    AND (public.master_cost_get(
      (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningNormal')
    ) #>> '{data,reference_cost}')::NUMERIC = 1200
)
FROM changed;

WITH changed AS MATERIALIZED (
  SELECT public.master_cost_set(
    (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningWholesale'),
    1000, 'Naikkan HPP hingga melewati harga WHOLESALE'
  ) AS result
)
SELECT pg_temp.catat(
  134, 'HPP melewati WHOLESALE turunan saja dengan lantai faktor tepat',
  'ok=true; satu warning WHOLESALE; floor_price=1000 x 2 = 2000',
  result::TEXT,
  result->>'ok' = 'true'
    AND (result #>> '{data,reference_cost}')::NUMERIC = 1000
    AND jsonb_array_length(result #> '{data,warnings}') = 1
    AND result #>> '{data,warnings,0,code}' = 'PRICE_BELOW_COST'
    AND result #>> '{data,warnings,0,price_type}' = 'WHOLESALE'
    AND result #>> '{data,warnings,0,unit_id}' = (
      SELECT id::TEXT FROM public.units
      WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'
    )
    AND (result #>> '{data,warnings,0,min_quantity}')::NUMERIC = 2
    AND (result #>> '{data,warnings,0,price}')::NUMERIC = 1900
    AND (result #>> '{data,warnings,0,floor_price}')::NUMERIC = 2000
    AND result #>> '{data,warnings,0,price_id}' IS NOT NULL
    AND (public.master_cost_get(
      (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningWholesale')
    ) #>> '{data,reference_cost}')::NUMERIC = 1000
)
FROM changed;

WITH changed AS MATERIALIZED (
  SELECT public.master_cost_set(
    (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningAbove'),
    1050, 'Naikkan HPP dengan harga tetap di atas lantai'
  ) AS result
)
SELECT pg_temp.catat(
  135, 'HPP naik tetapi semua harga tetap di atas lantai',
  'ok=true; warnings=[]; reference_cost=1050',
  result::TEXT,
  result->>'ok' = 'true'
    AND (result #>> '{data,reference_cost}')::NUMERIC = 1050
    AND jsonb_typeof(result #> '{data,warnings}') = 'array'
    AND jsonb_array_length(result #> '{data,warnings}') = 0
    AND (public.master_cost_get(
      (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningAbove')
    ) #>> '{data,reference_cost}')::NUMERIC = 1050
)
FROM changed;

WITH changed AS MATERIALIZED (
  SELECT public.master_cost_set(
    (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningAbove'),
    1200, 'Samakan HPP dengan harga NORMAL'
  ) AS result
)
SELECT pg_temp.catat(
  136, 'Harga persis sama dengan lantai tidak memberi warning',
  'ok=true; warnings=[]; floor_price=reference_cost=price=1200',
  result::TEXT,
  result->>'ok' = 'true'
    AND (result #>> '{data,reference_cost}')::NUMERIC = 1200
    AND jsonb_typeof(result #> '{data,warnings}') = 'array'
    AND jsonb_array_length(result #> '{data,warnings}') = 0
)
FROM changed;

WITH changed AS MATERIALIZED (
  SELECT public.master_cost_set(
    (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningNoPrice'),
    500, 'Naikkan HPP produk tanpa harga'
  ) AS result
)
SELECT pg_temp.catat(
  137, 'Produk tanpa harga mengembalikan warnings kosong',
  'ok=true; warnings=[]; reference_cost=500',
  result::TEXT,
  result->>'ok' = 'true'
    AND (result #>> '{data,reference_cost}')::NUMERIC = 500
    AND jsonb_typeof(result #> '{data,warnings}') = 'array'
    AND jsonb_array_length(result #> '{data,warnings}') = 0
    AND (public.master_cost_get(
      (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningNoPrice')
    ) #>> '{data,reference_cost}')::NUMERIC = 500
)
FROM changed;
SELECT pg_temp.catat_rpc(115, 'master_conversion_set mewajibkan alasan', '{ok:false, MD02}',
  public.master_conversion_set(
    (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
    (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
    2, '  '
  ), 'MD02');
SELECT pg_temp.catat_rpc(116, 'master_conversion_remove mewajibkan alasan', '{ok:false, MD02}',
  public.master_conversion_remove(
    (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
    (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-PACK'),
    NULL
  ), 'MD02');
SELECT pg_temp.catat_rpc(117, 'master_price_set mewajibkan alasan', '{ok:false, MD02}',
  public.master_price_set(
    (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
    'NORMAL',
    (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
    NULL, 1200, '  '
  ), 'MD02');
SELECT pg_temp.catat_rpc(118, 'master_price_deactivate mewajibkan alasan', '{ok:false, MD02}',
  public.master_price_deactivate(
    (SELECT id FROM public.product_prices
     WHERE product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main')
       AND price_type='NORMAL'
       AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA')
       AND is_active),
    '  '
  ), 'MD02');
SELECT pg_temp.catat_rpc(119, 'master_pricing_margin_set mewajibkan alasan', '{ok:false, MD02}',
  public.master_pricing_margin_set(20, NULL), 'MD02');

-- Base unit lock dependency: isolate cost, price, and conversion cases.
SELECT pg_temp.catat_rpc(53, 'Harga dasar untuk lock harga dibuat', 'ok=true', r)
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-PriceLock'),
  'NORMAL',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  NULL, 1000, 'Fixture harga lock'
) AS r) q;

RESET ROLE;
DELETE FROM public.product_costs
WHERE product_id=(SELECT id FROM public.products
  WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-PriceLock');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _pricing_fixture WHERE role_code='ADMIN'))::TEXT, true);

SELECT pg_temp.catat_rpc(54, 'Base unit tidak dapat diubah setelah memiliki HPP', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_update(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostLock'),
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-CostLock',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  0, NULL, true
) AS r) q;
SELECT pg_temp.catat_rpc(55, 'Base unit tidak dapat diubah setelah memiliki harga', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_update(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-PriceLock'),
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-PriceLock',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  0, NULL, true
) AS r) q;
SELECT pg_temp.catat_rpc(56, 'Base unit tidak dapat diubah setelah memiliki konversi', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_update(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-ConversionLock'),
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-ConversionLock',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  0, NULL, true
) AS r) q;

SELECT pg_temp.catat_rpc(57, 'Produk dengan min_stock empat desimal ditolak saat create', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_create(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-MinStockFourDecimals',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG'),
  0.0001, NULL
) AS r) q;
SELECT pg_temp.catat_rpc(58, 'Produk dengan min_stock empat desimal ditolak saat update', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_update(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-Main',
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Category'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-BOX'),
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-BOX'),
  0.0001, NULL, true
) AS r) q;

-- Activation fails when a category or any product unit is inactive.
SELECT pg_temp.catat_rpc(59, 'Nonaktifkan produk kategori target', 'ok=true', r)
FROM (SELECT public.master_product_set_active(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CategoryInactiveProduct'),
  false
) AS r) q;
SELECT pg_temp.catat_rpc(60, 'Nonaktifkan kategori setelah produk target nonaktif', 'ok=true', r)
FROM (SELECT public.master_category_upsert(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-CategoryTarget',
  NULL, false,
  (SELECT id FROM public.categories WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CategoryTarget')
) AS r) q;
SELECT pg_temp.catat_rpc(61, 'Produk tidak dapat diaktifkan dengan kategori inactive', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_set_active(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CategoryInactiveProduct'),
  true
) AS r) q;

SELECT pg_temp.catat_rpc(62, 'Nonaktifkan produk dengan satuan khusus', 'ok=true', r)
FROM (SELECT public.master_product_set_active(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-UnitInactiveProduct'),
  false
) AS r) q;
SELECT pg_temp.catat_rpc(63, 'Nonaktifkan satuan khusus tanpa produk aktif', 'ok=true', r)
FROM (SELECT public.master_unit_upsert(
  (SELECT value FROM _pricing_values WHERE key='prefix') || '-BASEOFF',
  'Base unit target', false, false,
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-BASEOFF')
) AS r) q;
SELECT pg_temp.catat_rpc(64, 'Produk tidak dapat diaktifkan dengan satuan inactive', '{ok:false, MD02}', r, 'MD02')
FROM (SELECT public.master_product_set_active(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-UnitInactiveProduct'),
  true
) AS r) q;

-- Deactivate all wholesales first; then both NORMAL rows can be deactivated.
SELECT pg_temp.catat_rpc(65, 'Nonaktifkan wholesale quantity 10', 'ok=true', r)
FROM (SELECT public.master_price_deactivate(
  (SELECT id FROM public.product_prices
   WHERE product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main')
     AND price_type='WHOLESALE'
     AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA')
     AND min_quantity=10 AND is_active),
  'Nonaktifkan wholesale 10'
) AS r) q;
SELECT pg_temp.catat_rpc(66, 'Nonaktifkan wholesale quantity 20', 'ok=true', r)
FROM (SELECT public.master_price_deactivate(
  (SELECT id FROM public.product_prices
   WHERE product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main')
     AND price_type='WHOLESALE'
     AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA')
     AND min_quantity=20 AND is_active),
  'Nonaktifkan wholesale 20'
) AS r) q;
SELECT pg_temp.catat_rpc(67, 'Nonaktifkan wholesale fractional', 'ok=true', r)
FROM (SELECT public.master_price_deactivate(
  (SELECT id FROM public.product_prices
   WHERE product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main')
     AND price_type='WHOLESALE'
     AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG')
     AND min_quantity=1.5 AND is_active),
  'Nonaktifkan wholesale fractional'
) AS r) q;

SELECT pg_temp.catat_rpc(68, 'Nonaktifkan NORMAL unit dasar setelah grosir nonaktif', 'ok=true', r)
FROM (SELECT public.master_price_deactivate(
  (SELECT id FROM public.product_prices
   WHERE product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main')
     AND price_type='NORMAL'
     AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA')
     AND is_active),
  'Nonaktifkan normal dasar'
) AS r) q;
SELECT pg_temp.catat_rpc(69, 'Nonaktifkan NORMAL unit konversi', 'ok=true', r)
FROM (SELECT public.master_price_deactivate(
  (SELECT id FROM public.product_prices
   WHERE product_id=(SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main')
     AND price_type='NORMAL'
     AND unit_id=(SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-KG')
     AND is_active),
  'Nonaktifkan normal kilogram'
) AS r) q;

SELECT pg_temp.catat_rpc(76, 'Aktifkan kembali NORMAL untuk uji baca kasir', 'ok=true', r)
FROM (SELECT public.master_price_set(
  (SELECT id FROM public.products WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'),
  'NORMAL',
  (SELECT id FROM public.units WHERE code=(SELECT value FROM _pricing_values WHERE key='prefix') || '-EA'),
  NULL, 1100, 'Aktifkan kembali harga normal'
) AS r) q;

SELECT pg_temp.catat(
  70, 'price_histories mencatat set, perubahan harga, dan deactivate',
  '13 perubahan/set/deactivate untuk produk utama; semua alasan terisi',
  format('count=%s empty_reason=%s',
    count(*), count(*) FILTER (WHERE length(btrim(reason)) = 0)),
  count(*) = 13 AND count(*) FILTER (WHERE length(btrim(reason)) = 0) = 0
)
FROM public.price_histories
WHERE product_id=(SELECT id FROM public.products
  WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main');

RESET ROLE;

DO $history_immutable$
DECLARE
  v_history_id UUID;
BEGIN
  SELECT id INTO v_history_id FROM public.price_histories
  WHERE product_id=(SELECT id FROM public.products
    WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main')
  ORDER BY changed_at LIMIT 1;

  BEGIN
    UPDATE public.price_histories SET reason='Tidak boleh diubah' WHERE id=v_history_id;
    PERFORM pg_temp.catat(71, 'price_histories menolak UPDATE', 'SQLSTATE 42501', 'UPDATE lolos', false);
  EXCEPTION WHEN insufficient_privilege THEN
    PERFORM pg_temp.catat(71, 'price_histories menolak UPDATE', 'SQLSTATE 42501', SQLSTATE, true);
  END;

  BEGIN
    DELETE FROM public.price_histories WHERE id=v_history_id;
    PERFORM pg_temp.catat(72, 'price_histories menolak DELETE', 'SQLSTATE 42501', 'DELETE lolos', false);
  EXCEPTION WHEN insufficient_privilege THEN
    PERFORM pg_temp.catat(72, 'price_histories menolak DELETE', 'SQLSTATE 42501', SQLSTATE, true);
  END;
END;
$history_immutable$;

-- Cashiers see only active prices for active products; histories and settings
-- remain unavailable to them.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _pricing_fixture WHERE role_code='CASHIER'))::TEXT, true);
SELECT pg_temp.catat(
  73, 'CASHIER hanya melihat harga aktif pada produk aktif',
  'ada harga aktif Main; tidak ada harga inactive atau produk inactive',
  format('visible=%s violating=%s',
    (SELECT count(*) FROM public.product_prices pp
     WHERE pp.product_id IN (
       SELECT id FROM public.products WHERE name LIKE (SELECT value FROM _pricing_values WHERE key='prefix') || '%'
     )),
    (SELECT count(*) FROM public.product_prices pp
     JOIN public.products p ON p.id=pp.product_id
     WHERE pp.product_id IN (
       SELECT id FROM public.products WHERE name LIKE (SELECT value FROM _pricing_values WHERE key='prefix') || '%'
     )
       AND (NOT pp.is_active OR NOT p.is_active))),
  EXISTS (SELECT 1 FROM public.product_prices pp
    WHERE pp.product_id=(SELECT id FROM public.products
      WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main'))
  AND NOT EXISTS (SELECT 1 FROM public.product_prices pp
    JOIN public.products p ON p.id=pp.product_id
    WHERE pp.product_id IN (
      SELECT id FROM public.products WHERE name LIKE (SELECT value FROM _pricing_values WHERE key='prefix') || '%'
    )
      AND (NOT pp.is_active OR NOT p.is_active))
);
SELECT pg_temp.catat(
  78, 'CASHIER hanya melihat konversi milik produk aktif',
  'Main terlihat; konversi ConversionLock tersembunyi setelah produk nonaktif',
  format('main=%s inactive_product=%s',
    (SELECT count(*) FROM public.product_unit_conversions
     WHERE product_id=(SELECT id FROM public.products
       WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main')),
    (SELECT count(*) FROM public.product_unit_conversions
     WHERE product_id=(SELECT id FROM public.products
       WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-ConversionLock'))),
  (SELECT count(*) FROM public.product_unit_conversions
   WHERE product_id=(SELECT id FROM public.products
     WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main')) = 2
  AND (SELECT count(*) FROM public.product_unit_conversions
   WHERE product_id=(SELECT id FROM public.products
     WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-ConversionLock')) = 0
);
SELECT pg_temp.catat(
  74, 'CASHIER tidak membaca price_histories',
  '0 fixture rows terlihat',
  (SELECT count(*)::TEXT FROM public.price_histories
   WHERE product_id=(SELECT id FROM public.products
     WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main')),
  (SELECT count(*) FROM public.price_histories
   WHERE product_id=(SELECT id FROM public.products
     WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main')) = 0
);
SELECT pg_temp.catat(
  75, 'CASHIER tidak memiliki privilege SELECT pricing_settings',
  'has_table_privilege=false',
  has_table_privilege('authenticated', 'public.pricing_settings', 'SELECT')::TEXT,
  NOT has_table_privilege('authenticated', 'public.pricing_settings', 'SELECT')
);

RESET ROLE;

-- Role matrix: write RPCs require ADMIN; settings getter allows OWNER/ADMIN.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _pricing_fixture WHERE role_code='OWNER'))::TEXT, true);
SELECT pg_temp.catat_rpc(80, 'OWNER master_conversion_set -> AUTH2', '{ok:false, AUTH2}',
  public.master_conversion_set(NULL, NULL, NULL, 'uji owner'), 'AUTH2');
SELECT pg_temp.catat_rpc(81, 'OWNER master_conversion_remove -> AUTH2', '{ok:false, AUTH2}',
  public.master_conversion_remove(NULL, NULL, 'uji owner'), 'AUTH2');
SELECT pg_temp.catat_rpc(82, 'OWNER master_price_set -> AUTH2', '{ok:false, AUTH2}',
  public.master_price_set(NULL, NULL, NULL, NULL, NULL, 'uji owner'), 'AUTH2');
SELECT pg_temp.catat_rpc(83, 'OWNER master_price_deactivate -> AUTH2', '{ok:false, AUTH2}',
  public.master_price_deactivate(NULL, 'uji owner'), 'AUTH2');
SELECT pg_temp.catat_rpc(84, 'OWNER master_pricing_margin_set -> AUTH2', '{ok:false, AUTH2}',
  public.master_pricing_margin_set(10, 'uji owner'), 'AUTH2');
SELECT pg_temp.catat_rpc(138, 'OWNER master_cost_set -> AUTH2', '{ok:false, AUTH2}',
  public.master_cost_set(NULL, 0, 'uji owner'), 'AUTH2');
SELECT pg_temp.catat_rpc(85, 'OWNER membaca pengaturan margin', 'ok=true',
  public.master_pricing_settings_get());
SELECT pg_temp.catat(
  114, 'OWNER dapat membaca price_histories',
  'fixture history terlihat',
  (SELECT count(*)::TEXT FROM public.price_histories
   WHERE product_id=(SELECT id FROM public.products
     WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main')),
  (SELECT count(*) FROM public.price_histories
   WHERE product_id=(SELECT id FROM public.products
     WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-Main')) > 0
);
SELECT pg_temp.catat_rpc(98, 'OWNER mengulang master_conversion_set -> AUTH2', '{ok:false, AUTH2}',
  public.master_conversion_set(NULL, NULL, NULL, 'uji owner'), 'AUTH2');
SELECT pg_temp.catat_rpc(99, 'OWNER mengulang master_conversion_remove -> AUTH2', '{ok:false, AUTH2}',
  public.master_conversion_remove(NULL, NULL, 'uji owner'), 'AUTH2');
SELECT pg_temp.catat_rpc(100, 'OWNER mengulang master_price_set -> AUTH2', '{ok:false, AUTH2}',
  public.master_price_set(NULL, NULL, NULL, NULL, NULL, 'uji owner'), 'AUTH2');
SELECT pg_temp.catat_rpc(101, 'OWNER mengulang master_price_deactivate -> AUTH2', '{ok:false, AUTH2}',
  public.master_price_deactivate(NULL, 'uji owner'), 'AUTH2');
SELECT pg_temp.catat_rpc(102, 'OWNER mengulang master_pricing_margin_set -> AUTH2', '{ok:false, AUTH2}',
  public.master_pricing_margin_set(10, 'uji owner'), 'AUTH2');

SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', (SELECT user_id FROM _pricing_fixture WHERE role_code='CASHIER'))::TEXT, true);
SELECT pg_temp.catat_rpc(86, 'CASHIER master_conversion_set -> AUTH2', '{ok:false, AUTH2}',
  public.master_conversion_set(NULL, NULL, NULL, 'uji cashier'), 'AUTH2');
SELECT pg_temp.catat_rpc(87, 'CASHIER master_conversion_remove -> AUTH2', '{ok:false, AUTH2}',
  public.master_conversion_remove(NULL, NULL, 'uji cashier'), 'AUTH2');
SELECT pg_temp.catat_rpc(88, 'CASHIER master_price_set -> AUTH2', '{ok:false, AUTH2}',
  public.master_price_set(NULL, NULL, NULL, NULL, NULL, 'uji cashier'), 'AUTH2');
SELECT pg_temp.catat_rpc(89, 'CASHIER master_price_deactivate -> AUTH2', '{ok:false, AUTH2}',
  public.master_price_deactivate(NULL, 'uji cashier'), 'AUTH2');
SELECT pg_temp.catat_rpc(90, 'CASHIER master_pricing_settings_get -> AUTH2', '{ok:false, AUTH2}',
  public.master_pricing_settings_get(), 'AUTH2');
SELECT pg_temp.catat_rpc(103, 'CASHIER mengulang master_pricing_settings_get -> AUTH2', '{ok:false, AUTH2}',
  public.master_pricing_settings_get(), 'AUTH2');
SELECT pg_temp.catat_rpc(91, 'CASHIER master_pricing_margin_set -> AUTH2', '{ok:false, AUTH2}',
  public.master_pricing_margin_set(10, 'uji cashier'), 'AUTH2');
SELECT pg_temp.catat_rpc(139, 'CASHIER master_cost_set -> AUTH2', '{ok:false, AUTH2}',
  public.master_cost_set(NULL, 0, 'uji cashier'), 'AUTH2');

SELECT set_config('request.jwt.claims', '', true);
SELECT pg_temp.catat_rpc(92, 'Tanpa login master_conversion_set -> AUTH1', '{ok:false, AUTH1}',
  public.master_conversion_set(NULL, NULL, NULL, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(93, 'Tanpa login master_conversion_remove -> AUTH1', '{ok:false, AUTH1}',
  public.master_conversion_remove(NULL, NULL, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(94, 'Tanpa login master_price_set -> AUTH1', '{ok:false, AUTH1}',
  public.master_price_set(NULL, NULL, NULL, NULL, NULL, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(95, 'Tanpa login master_price_deactivate -> AUTH1', '{ok:false, AUTH1}',
  public.master_price_deactivate(NULL, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(96, 'Tanpa login master_pricing_settings_get -> AUTH1', '{ok:false, AUTH1}',
  public.master_pricing_settings_get(), 'AUTH1');
SELECT pg_temp.catat_rpc(97, 'Tanpa login master_pricing_margin_set -> AUTH1', '{ok:false, AUTH1}',
  public.master_pricing_margin_set(NULL, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(104, 'Tanpa login mengulang master_conversion_set -> AUTH1', '{ok:false, AUTH1}',
  public.master_conversion_set(NULL, NULL, NULL, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(105, 'Tanpa login mengulang master_conversion_remove -> AUTH1', '{ok:false, AUTH1}',
  public.master_conversion_remove(NULL, NULL, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(106, 'Tanpa login mengulang master_price_set -> AUTH1', '{ok:false, AUTH1}',
  public.master_price_set(NULL, NULL, NULL, NULL, NULL, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(107, 'Tanpa login mengulang master_price_deactivate -> AUTH1', '{ok:false, AUTH1}',
  public.master_price_deactivate(NULL, NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(108, 'Tanpa login mengulang master_pricing_settings_get -> AUTH1', '{ok:false, AUTH1}',
  public.master_pricing_settings_get(), 'AUTH1');
SELECT pg_temp.catat_rpc(109, 'Tanpa login mengulang master_pricing_margin_set -> AUTH1', '{ok:false, AUTH1}',
  public.master_pricing_margin_set(NULL, NULL), 'AUTH1');

RESET ROLE;

INSERT INTO _verifikasi
SELECT 110, 'Audit DENIED tanpa deduplikasi untuk semua RPC baru',
  'setiap action mutasi menerima >=3 AUTH2; settings_get menerima >=2 AUTH2',
  string_agg(action || '=' || n, ', ' ORDER BY action),
  count(*) = 6 AND bool_and(n >= CASE WHEN action='master_pricing_settings_get' THEN 2 ELSE 3 END)
FROM (
  SELECT action, count(*) AS n
  FROM public.audit_logs
  WHERE outcome='DENIED'
    AND created_at >= transaction_timestamp()
    AND action IN (
      'master_conversion_set','master_conversion_remove','master_price_set',
      'master_price_deactivate','master_pricing_settings_get','master_pricing_margin_set'
    )
    AND metadata->>'error_code'='AUTH2'
  GROUP BY action
) s;

INSERT INTO _verifikasi
SELECT 111, 'Audit AUTH1 untuk setiap RPC baru tanpa login',
  '6 action menerima >=2 AUTH1',
  string_agg(action || '=' || n, ', ' ORDER BY action),
  count(*) = 6 AND bool_and(n >= 2)
FROM (
  SELECT action, count(*) AS n
  FROM public.audit_logs
  WHERE actor_user_id IS NULL AND outcome='DENIED'
    AND created_at >= transaction_timestamp()
    AND action IN (
      'master_conversion_set','master_conversion_remove','master_price_set',
      'master_price_deactivate','master_pricing_settings_get','master_pricing_margin_set'
    )
  GROUP BY action
) s;

INSERT INTO _verifikasi
SELECT 112, 'Audit SUCCESS untuk mutasi harga/konversi/settings oleh ADMIN',
  '6 action mutasi yang berhasil memiliki audit SUCCESS',
  string_agg(action || '=' || n, ', ' ORDER BY action),
  count(*) = 6 AND bool_and(n >= 1)
FROM (
  SELECT action, count(*) AS n
  FROM public.audit_logs
  WHERE actor_user_id=(SELECT user_id FROM _pricing_fixture WHERE role_code='ADMIN')
    AND outcome='SUCCESS' AND created_at >= transaction_timestamp()
    AND action IN (
      'master_conversion_set','master_conversion_remove','master_price_set',
      'master_price_deactivate','master_pricing_margin_set','master_cost_set'
    )
  GROUP BY action
) s;

INSERT INTO _verifikasi
SELECT 140, 'Audit master_cost_set menyimpan jumlah harga di bawah HPP',
  'warning yang dicatat memiliki metadata price_below_cost_count=1',
  COALESCE((
    SELECT metadata->>'price_below_cost_count'
    FROM public.audit_logs
    WHERE actor_user_id=(SELECT user_id FROM _pricing_fixture WHERE role_code='ADMIN')
      AND action='master_cost_set' AND outcome='SUCCESS'
      AND entity_id=(SELECT id::TEXT FROM public.products
        WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningNormal')
      AND metadata->>'price_below_cost_count'='1'
    ORDER BY created_at DESC
    LIMIT 1
  ), 'not found'),
  EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE actor_user_id=(SELECT user_id FROM _pricing_fixture WHERE role_code='ADMIN')
      AND action='master_cost_set' AND outcome='SUCCESS'
      AND entity_id=(SELECT id::TEXT FROM public.products
        WHERE name=(SELECT value FROM _pricing_values WHERE key='prefix') || '-CostWarningNormal')
      AND metadata->>'price_below_cost_count'='1'
  );

INSERT INTO _verifikasi
SELECT 141, 'OWNER dan CASHIER master_cost_set ditolak dan diaudit AUTH2',
  'kedua role mendapat DENIED AUTH2',
  format('owner=%s cashier=%s',
    EXISTS (
      SELECT 1 FROM public.audit_logs
      WHERE actor_user_id=(SELECT user_id FROM _pricing_fixture WHERE role_code='OWNER')
        AND action='master_cost_set' AND outcome='DENIED'
        AND metadata->>'error_code'='AUTH2'
    ),
    EXISTS (
      SELECT 1 FROM public.audit_logs
      WHERE actor_user_id=(SELECT user_id FROM _pricing_fixture WHERE role_code='CASHIER')
        AND action='master_cost_set' AND outcome='DENIED'
        AND metadata->>'error_code'='AUTH2'
    )),
  EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE actor_user_id=(SELECT user_id FROM _pricing_fixture WHERE role_code='OWNER')
      AND action='master_cost_set' AND outcome='DENIED'
      AND metadata->>'error_code'='AUTH2'
  )
  AND EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE actor_user_id=(SELECT user_id FROM _pricing_fixture WHERE role_code='CASHIER')
      AND action='master_cost_set' AND outcome='DENIED'
      AND metadata->>'error_code'='AUTH2'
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
