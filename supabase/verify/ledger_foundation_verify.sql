-- ============================================================================
-- supabase/verify/ledger_foundation_verify.sql
-- Tahap 9a-1: verifikasi fondasi buku besar (accounts, journal_entries,
-- journal_lines, fn_journal_post, fn_journal_reverse, 5 RPC baca).
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- Reuse profil OWNER/ADMIN/CASHIER yang sudah ada (JANGAN membuat OWNER baru
-- bila sudah ada); data lama dihitung baseline sebelum fixture dan wajib utuh.
-- Semua fixture ledger memakai akun uji berawalan unik sehingga tahan data
-- lama/database berisi. Hasil akhir: satu tabel pemeriksaan | diharapkan |
-- aktual | lulus.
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
  label TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _lf_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _lf_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE, DELETE ON _lf_values TO authenticated, anon;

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
  SELECT pg_temp.catat(p_urut, p_nama, COALESCE(p_aktual, ''),
    COALESCE(p_aktual, ''), p_lulus = 'true');
$$;
CREATE OR REPLACE FUNCTION pg_temp.catat(
  p_urut INTEGER, p_nama TEXT, p_aktual TEXT, p_lulus BOOLEAN
) RETURNS VOID LANGUAGE sql AS $$
  SELECT pg_temp.catat(p_urut, p_nama, COALESCE(p_aktual, ''),
    COALESCE(p_aktual, ''), p_lulus);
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

-- SECURITY INVOKER: menjalankan SQL dinamis dengan hak pemanggil saat ini.
CREATE OR REPLACE FUNCTION pg_temp.lf_try(p_sql TEXT)
RETURNS TEXT LANGUAGE plpgsql SET search_path = public, pg_temp AS $$
BEGIN
  EXECUTE p_sql;
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE || '|' || SQLERRM;
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp.lf_count(p_table TEXT)
RETURNS INTEGER LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp AS $$
DECLARE
  v_count INTEGER;
BEGIN
  EXECUTE format('SELECT count(*)::INT FROM public.%I', p_table) INTO v_count;
  RETURN v_count;
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp.lf_err_code(p_result TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE AS $$
  SELECT split_part(COALESCE(p_result, ''), '|', 1)
$$;
CREATE OR REPLACE FUNCTION pg_temp.lf_err_msg(p_result TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE AS $$
  SELECT COALESCE(substr(p_result, position('|' IN p_result) + 1), '')
$$;

CREATE OR REPLACE FUNCTION pg_temp.lf_balance_probe(
  p_entry UUID, p_account UUID
)
RETURNS TEXT LANGUAGE plpgsql SET search_path = public, pg_temp AS $$
BEGIN
  INSERT INTO public.journal_lines (
    entry_id, line_no, account_id, debit, credit, memo
  ) VALUES (p_entry, 999, p_account, 1, 0, 'probe-tidak-seimbang');
  SET CONSTRAINTS public.trg_journal_lines_balance IMMEDIATE;
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE || '|' || SQLERRM;
END;
$$;

GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.set_claims(UUID) TO authenticated, anon;
GRANT EXECUTE ON FUNCTION pg_temp.lf_try(TEXT) TO authenticated, anon;
GRANT EXECUTE ON FUNCTION pg_temp.lf_count(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.lf_err_code(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.lf_err_msg(TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Fixture pengguna: pakai ulang OWNER/ADMIN/CASHIER yang ada.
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
      VALUES (v_uid,
        'lf9a1-' || lower(v_label) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid',
        now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_label;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_label, 'Verifikasi 9a-1 ' || v_label, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _lf_fixture VALUES (v_label, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

INSERT INTO _lf_values (key, value) VALUES
  ('today', ((now() AT TIME ZONE 'Asia/Jakarta')::DATE)::TEXT),
  ('d5', ((now() AT TIME ZONE 'Asia/Jakarta')::DATE - 5)::TEXT),
  ('d3', ((now() AT TIME ZONE 'Asia/Jakarta')::DATE - 3)::TEXT),
  ('d2', ((now() AT TIME ZONE 'Asia/Jakarta')::DATE - 2)::TEXT),
  ('d1', ((now() AT TIME ZONE 'Asia/Jakarta')::DATE - 1)::TEXT),
  ('tomorrow', ((now() AT TIME ZONE 'Asia/Jakarta')::DATE + 1)::TEXT),
  ('src_e1', gen_random_uuid()::TEXT),
  ('src_e2', gen_random_uuid()::TEXT),
  ('src_e3', gen_random_uuid()::TEXT),
  ('src_e4', gen_random_uuid()::TEXT),
  ('src_e5', gen_random_uuid()::TEXT),
  ('prefix', 'LF' || upper(substr(replace(gen_random_uuid()::TEXT, '-', ''), 1, 12)));

-- Baseline tabel lama (setelah profil fixture, sebelum fixture ledger).
INSERT INTO _lf_values (key, value)
SELECT 'base_' || t, pg_temp.lf_count(t)::TEXT
FROM unnest(ARRAY[
  'accounts','sales','sale_items','purchases','purchase_items',
  'stock_movements','receivables','cash_movements','audit_logs','profiles',
  'journal_entries','journal_lines','products','suppliers','customers',
  'sale_returns','inventory_batches'
]) AS t;

-- ---------------------------------------------------------------------------
-- (a) Seed 17 akun bawaan: kode/tipe/normal balance benar, kode unik.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(
  1,
  '17 akun bawaan ada dengan kode/tipe/normal_balance benar dan is_system',
  'cocok=17',
  format('cocok=%s',
    (SELECT count(*)::INT
     FROM (VALUES
       ('1100','ASSET','DEBIT'),
       ('1110','ASSET','DEBIT'),
       ('1120','ASSET','DEBIT'),
       ('1200','ASSET','DEBIT'),
       ('1300','ASSET','DEBIT'),
       ('2100','LIABILITY','CREDIT'),
       ('2200','LIABILITY','CREDIT'),
       ('3100','EQUITY','CREDIT'),
       ('3200','EQUITY','DEBIT'),
       ('4100','REVENUE','CREDIT'),
       ('4200','CONTRA_REVENUE','DEBIT'),
       ('4300','REVENUE','CREDIT'),
       ('5100','COGS','DEBIT'),
       ('5200','EXPENSE','DEBIT'),
       ('5300','EXPENSE','DEBIT'),
       ('6100','EXPENSE','DEBIT'),
       ('6900','EXPENSE','DEBIT')
     ) AS e(code, account_type, normal_balance)
     JOIN public.accounts a
       ON a.code = e.code
      AND a.account_type = e.account_type
      AND a.normal_balance = e.normal_balance
      AND a.is_system = true
      AND a.is_active = true)),
  (SELECT count(*)::INT
     FROM (VALUES
       ('1100','ASSET','DEBIT'),('1110','ASSET','DEBIT'),
       ('1120','ASSET','DEBIT'),('1200','ASSET','DEBIT'),
       ('1300','ASSET','DEBIT'),('2100','LIABILITY','CREDIT'),
       ('2200','LIABILITY','CREDIT'),('3100','EQUITY','CREDIT'),
       ('3200','EQUITY','DEBIT'),('4100','REVENUE','CREDIT'),
       ('4200','CONTRA_REVENUE','DEBIT'),('4300','REVENUE','CREDIT'),
       ('5100','COGS','DEBIT'),('5200','EXPENSE','DEBIT'),
       ('5300','EXPENSE','DEBIT'),('6100','EXPENSE','DEBIT'),
       ('6900','EXPENSE','DEBIT')
     ) AS e(code, account_type, normal_balance)
     JOIN public.accounts a
       ON a.code = e.code
      AND a.account_type = e.account_type
      AND a.normal_balance = e.normal_balance
      AND a.is_system = true
      AND a.is_active = true) = 17
);

SELECT pg_temp.catat(
  2,
  'Kode akun unik (constraint UNIQUE) dan CHECK normal_balance terpasang',
  'unik=1; check_nb=1',
  format('unik=%s; check_nb=%s',
    (SELECT count(*)::INT FROM pg_constraint c
     WHERE c.conrelid = 'public.accounts'::regclass AND c.contype = 'u'
       AND pg_get_constraintdef(c.oid) LIKE '%(code)%'),
    (SELECT count(*)::INT FROM pg_constraint c
     WHERE c.conrelid = 'public.accounts'::regclass
       AND c.conname = 'chk_accounts_normal_balance')),
  (SELECT count(*)::INT FROM pg_constraint c
   WHERE c.conrelid = 'public.accounts'::regclass AND c.contype = 'u'
     AND pg_get_constraintdef(c.oid) LIKE '%(code)%') = 1
  AND (SELECT count(*)::INT FROM pg_constraint c
   WHERE c.conrelid = 'public.accounts'::regclass
     AND c.conname = 'chk_accounts_normal_balance') = 1
);

-- Fixture akun uji unik (aktif + nonaktif) untuk isolasi data lama.
INSERT INTO _lf_values (key, value)
SELECT 'test_code', value || '-A' FROM _lf_values WHERE key = 'prefix';
INSERT INTO _lf_values (key, value)
SELECT 'inactive_code', value || '-I' FROM _lf_values WHERE key = 'prefix';

WITH ins AS (
  INSERT INTO public.accounts (code, name, account_type, normal_balance, is_system, is_active)
  SELECT value || '-A', 'Akun Uji Ledger 9a-1', 'ASSET', 'DEBIT', false, true
  FROM _lf_values WHERE key = 'prefix'
  RETURNING account_id
)
INSERT INTO _lf_values (key, value)
SELECT 'test_acc', account_id::TEXT FROM ins;

WITH ins AS (
  INSERT INTO public.accounts (code, name, account_type, normal_balance, is_system, is_active)
  SELECT value || '-I', 'Akun Uji Nonaktif 9a-1', 'ASSET', 'DEBIT', false, false
  FROM _lf_values WHERE key = 'prefix'
  RETURNING account_id
)
INSERT INTO _lf_values (key, value)
SELECT 'inactive_acc', account_id::TEXT FROM ins;

INSERT INTO _lf_values (key, value)
SELECT 'rev_code', value || '-R' FROM _lf_values WHERE key = 'prefix';
WITH ins AS (
  INSERT INTO public.accounts (code, name, account_type, normal_balance, is_system, is_active)
  SELECT value || '-R', 'Akun Uji Pendapatan 9a-1', 'REVENUE', 'CREDIT', false, true
  FROM _lf_values WHERE key = 'prefix'
  RETURNING account_id
)
INSERT INTO _lf_values (key, value)
SELECT 'rev_acc', account_id::TEXT FROM ins;

INSERT INTO _lf_values (key, value)
SELECT 'owner_id', user_id::TEXT FROM _lf_fixture WHERE label = 'OWNER';
INSERT INTO _lf_values (key, value)
SELECT 'admin_id', user_id::TEXT FROM _lf_fixture WHERE label = 'ADMIN';
INSERT INTO _lf_values (key, value)
SELECT 'cashier_id', user_id::TEXT FROM _lf_fixture WHERE label = 'CASHIER';

-- ---------------------------------------------------------------------------
-- (b) Posting jurnal: 2 baris, 4 baris, dan fixture buku besar.
-- ---------------------------------------------------------------------------
INSERT INTO _lf_values (key, value)
SELECT 'post_e1', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd5'),
  'Penjualan tunai uji 9a-1', 'MANUAL',
  (SELECT value::UUID FROM _lf_values WHERE key = 'src_e1'),
  'POST',
  '[{"account_code":"1100","debit":50000,"credit":0,"memo":"kas masuk"},{"account_code":"4100","debit":0,"credit":50000}]'::JSONB,
  (SELECT value::UUID FROM _lf_values WHERE key = 'owner_id')
)::TEXT;

INSERT INTO _lf_values (key, value)
SELECT 'post_e2', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd3'),
  'Pembelian tunai uji 9a-1', 'MANUAL',
  (SELECT value::UUID FROM _lf_values WHERE key = 'src_e2'),
  'POST',
  '[{"account_code":"1100","debit":30000,"credit":0},{"account_code":"1200","debit":20000,"credit":0},{"account_code":"2100","debit":0,"credit":40000},{"account_code":"4100","debit":0,"credit":10000}]'::JSONB,
  NULL
)::TEXT;

INSERT INTO _lf_values (key, value)
SELECT 'post_l1', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd5'),
  'Setoran modal uji 9a-1', 'MANUAL',
  (SELECT value::UUID FROM _lf_values WHERE key = 'src_e3'),
  'POST',
  jsonb_build_array(
    jsonb_build_object(
      'account_code', (SELECT value FROM _lf_values WHERE key = 'test_code'),
      'debit', 100000, 'credit', 0
    ),
    jsonb_build_object(
      'account_code', (SELECT value FROM _lf_values WHERE key = 'rev_code'),
      'debit', 0, 'credit', 100000
    )
  ),
  NULL
)::TEXT;

INSERT INTO _lf_values (key, value)
SELECT 'post_l2', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd2'),
  'Koreksi pendapatan uji 9a-1', 'MANUAL',
  (SELECT value::UUID FROM _lf_values WHERE key = 'src_e4'),
  'POST',
  jsonb_build_array(
    jsonb_build_object(
      'account_code', (SELECT value FROM _lf_values WHERE key = 'rev_code'),
      'debit', 25000, 'credit', 0
    ),
    jsonb_build_object(
      'account_code', (SELECT value FROM _lf_values WHERE key = 'test_code'),
      'debit', 0, 'credit', 25000
    )
  ),
  NULL
)::TEXT;

INSERT INTO _lf_values (key, value)
SELECT 'post_l3', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  'Tambahan pendapatan uji 9a-1', 'MANUAL',
  (SELECT value::UUID FROM _lf_values WHERE key = 'src_e5'),
  'POST',
  jsonb_build_array(
    jsonb_build_object(
      'account_code', (SELECT value FROM _lf_values WHERE key = 'test_code'),
      'debit', 10000, 'credit', 0
    ),
    jsonb_build_object(
      'account_code', (SELECT value FROM _lf_values WHERE key = 'rev_code'),
      'debit', 0, 'credit', 10000
    )
  ),
  NULL
)::TEXT;

INSERT INTO _lf_values (key, value)
SELECT 'e1_id', value::JSONB #>> '{data,entry_id}' FROM _lf_values WHERE key = 'post_e1';
INSERT INTO _lf_values (key, value)
SELECT 'e1_num', value::JSONB #>> '{data,journal_number}' FROM _lf_values WHERE key = 'post_e1';
INSERT INTO _lf_values (key, value)
SELECT 'e2_id', value::JSONB #>> '{data,entry_id}' FROM _lf_values WHERE key = 'post_e2';
INSERT INTO _lf_values (key, value)
SELECT 'e2_num', value::JSONB #>> '{data,journal_number}' FROM _lf_values WHERE key = 'post_e2';
INSERT INTO _lf_values (key, value)
SELECT 'l1_id', value::JSONB #>> '{data,entry_id}' FROM _lf_values WHERE key = 'post_l1';
INSERT INTO _lf_values (key, value)
SELECT 'l1_num', value::JSONB #>> '{data,journal_number}' FROM _lf_values WHERE key = 'post_l1';
INSERT INTO _lf_values (key, value)
SELECT 'l2_id', value::JSONB #>> '{data,entry_id}' FROM _lf_values WHERE key = 'post_l2';
INSERT INTO _lf_values (key, value)
SELECT 'l2_num', value::JSONB #>> '{data,journal_number}' FROM _lf_values WHERE key = 'post_l2';
INSERT INTO _lf_values (key, value)
SELECT 'l3_id', value::JSONB #>> '{data,entry_id}' FROM _lf_values WHERE key = 'post_l3';
INSERT INTO _lf_values (key, value)
SELECT 'l3_num', value::JSONB #>> '{data,journal_number}' FROM _lf_values WHERE key = 'post_l3';

SELECT pg_temp.catat(
  3,
  'Posting 2 baris berhasil: JRN-YYYYMM-NNNNNN, total 50000, hash SHA-256 terisi',
  'ok=true; lines=2; total=50000; format=true; hash=true',
  format('ok=%s; lines=%s; total=%s; format=%s; hash=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'post_e1'),
    (SELECT value::JSONB #>> '{data,line_count}' FROM _lf_values WHERE key = 'post_e1'),
    (SELECT value::JSONB #>> '{data,total}' FROM _lf_values WHERE key = 'post_e1'),
    (SELECT value::JSONB #>> '{data,journal_number}' FROM _lf_values WHERE key = 'post_e1')
      ~ '^JRN-[0-9]{6}-[0-9]{6}$',
    COALESCE((SELECT value::JSONB #>> '{data,content_hash}' FROM _lf_values WHERE key = 'post_e1')
      ~ '^[0-9a-f]{64}$', false)),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'post_e1') = 'true'
  AND (SELECT value::JSONB #>> '{data,line_count}' FROM _lf_values WHERE key = 'post_e1') = '2'
  AND (SELECT (value::JSONB #>> '{data,total}')::BIGINT FROM _lf_values WHERE key = 'post_e1') = 50000
  AND (SELECT value::JSONB #>> '{data,journal_number}' FROM _lf_values WHERE key = 'post_e1')
      ~ '^JRN-[0-9]{6}-[0-9]{6}$'
  AND (SELECT value::JSONB #>> '{data,content_hash}' FROM _lf_values WHERE key = 'post_e1')
      ~ '^[0-9a-f]{64}$'
);

SELECT pg_temp.catat(
  4,
  'Posting 4 baris berhasil, nomor jurnal berurutan (3 posting fixture)',
  'ok=true; lines=4; total=50000; urut=true',
  format('ok=%s; lines=%s; total=%s; urut=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'post_e2'),
    (SELECT value::JSONB #>> '{data,line_count}' FROM _lf_values WHERE key = 'post_e2'),
    (SELECT value::JSONB #>> '{data,total}' FROM _lf_values WHERE key = 'post_e2'),
    (SELECT split_part(value, '-', 3)::INT
       FROM _lf_values WHERE key = 'e2_num')
      = (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'e1_num') + 1
    AND (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'l1_num')
      = (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'e2_num') + 1
    AND (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'l2_num')
      = (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'l1_num') + 1
    AND (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'l3_num')
      = (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'l2_num') + 1),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'post_e2') = 'true'
  AND (SELECT value::JSONB #>> '{data,line_count}' FROM _lf_values WHERE key = 'post_e2') = '4'
  AND (SELECT (value::JSONB #>> '{data,total}')::BIGINT FROM _lf_values WHERE key = 'post_e2') = 50000
  AND (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'e2_num')
      = (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'e1_num') + 1
  AND (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'l1_num')
      = (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'e2_num') + 1
  AND (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'l2_num')
      = (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'l1_num') + 1
  AND (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'l3_num')
      = (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'l2_num') + 1
);

SELECT pg_temp.catat(
  5,
  'Tiga posting buku besar fixture berhasil dan hash terisi',
  'ok=3; lines=6',
  format('ok=%s; lines=%s',
    (SELECT count(*)::INT FROM _lf_values
     WHERE key IN ('post_l1','post_l2','post_l3')
       AND value::JSONB ->> 'ok' = 'true'),
    (SELECT count(*)::INT FROM public.journal_lines l
     WHERE l.entry_id IN (
       (SELECT value::UUID FROM _lf_values WHERE key = 'l1_id'),
       (SELECT value::UUID FROM _lf_values WHERE key = 'l2_id'),
       (SELECT value::UUID FROM _lf_values WHERE key = 'l3_id')
     ))),
  (SELECT count(*)::INT FROM _lf_values
   WHERE key IN ('post_l1','post_l2','post_l3')
     AND value::JSONB ->> 'ok' = 'true'
     AND value::JSONB #>> '{data,content_hash}' ~ '^[0-9a-f]{64}$') = 3
);

-- ---------------------------------------------------------------------------
-- (c) Validasi posting gagal: JRN01, JRN02, JRN03 + tidak ada baris tertinggal.
-- ---------------------------------------------------------------------------
INSERT INTO _lf_values (key, value) VALUES
  ('src_bad', gen_random_uuid()::TEXT),
  ('pre_bad_entries', (SELECT count(*)::TEXT FROM public.journal_entries)),
  ('pre_bad_lines', (SELECT count(*)::TEXT FROM public.journal_lines));

INSERT INTO _lf_values (key, value)
SELECT 'bad_unbal', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  'Jurnal tidak seimbang 9a-1', 'MANUAL',
  (SELECT value::UUID FROM _lf_values WHERE key = 'src_bad'),
  'UNBAL',
  '[{"account_code":"1100","debit":10000,"credit":0},{"account_code":"4100","debit":0,"credit":9000}]'::JSONB
)::TEXT;

SELECT pg_temp.catat(
  6,
  'JRN01: debit <> kredit ditolak',
  'ok=false; code=JRN01',
  format('ok=%s; code=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'bad_unbal'),
    (SELECT COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}')
       FROM _lf_values WHERE key = 'bad_unbal')),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'bad_unbal') = 'false'
  AND (SELECT COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}')
       FROM _lf_values WHERE key = 'bad_unbal') = 'JRN01'
);

-- JRN02: dua sisi, nol, negatif, pecahan, akun tidak ada, akun nonaktif,
-- baris kurang dari 2, dan p_lines bukan array.
INSERT INTO _lf_values (key, value)
SELECT 'bad_both', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  'Dua sisi 9a-1', 'MANUAL', gen_random_uuid(), 'BAD',
  '[{"account_code":"1100","debit":100,"credit":100},{"account_code":"4100","debit":0,"credit":100}]'::JSONB
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'bad_zero', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  'Nilai nol 9a-1', 'MANUAL', gen_random_uuid(), 'BAD',
  '[{"account_code":"1100","debit":0,"credit":0},{"account_code":"4100","debit":0,"credit":100}]'::JSONB
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'bad_negative', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  'Nilai negatif 9a-1', 'MANUAL', gen_random_uuid(), 'BAD',
  '[{"account_code":"1100","debit":-100,"credit":0},{"account_code":"4100","debit":0,"credit":-100}]'::JSONB
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'bad_fraction', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  'Nilai pecahan 9a-1', 'MANUAL', gen_random_uuid(), 'BAD',
  '[{"account_code":"1100","debit":100.5,"credit":0},{"account_code":"4100","debit":0,"credit":100.5}]'::JSONB
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'bad_missing', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  'Akun tidak ada 9a-1', 'MANUAL', gen_random_uuid(), 'BAD',
  '[{"account_code":"9999-TIDAK-ADA","debit":100,"credit":0},{"account_code":"4100","debit":0,"credit":100}]'::JSONB
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'bad_inactive', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  'Akun nonaktif 9a-1', 'MANUAL', gen_random_uuid(), 'BAD',
  jsonb_build_array(
    jsonb_build_object(
      'account_code', (SELECT value FROM _lf_values WHERE key = 'inactive_code'),
      'debit', 100, 'credit', 0
    ),
    jsonb_build_object('account_code', '4100', 'debit', 0, 'credit', 100)
  )
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'bad_short', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  'Satu baris 9a-1', 'MANUAL', gen_random_uuid(), 'BAD',
  '[{"account_code":"1100","debit":100,"credit":0}]'::JSONB
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'bad_not_array', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  'Bukan array 9a-1', 'MANUAL', gen_random_uuid(), 'BAD',
  '{"account_code":"1100"}'::JSONB
)::TEXT;

SELECT pg_temp.catat(
  7,
  'JRN02: dua sisi, nol, negatif, pecahan, akun hilang/nonaktif, baris <2, bukan array',
  '8 dari 8 berkode JRN02',
  format('%s dari 8: %s',
    (SELECT count(*)::INT FROM _lf_values
     WHERE key IN ('bad_both','bad_zero','bad_negative','bad_fraction',
                   'bad_missing','bad_inactive','bad_short','bad_not_array')
       AND value::JSONB ->> 'ok' = 'false'
       AND COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}') = 'JRN02'),
    (SELECT string_agg(key || '=' || COALESCE(
         value::JSONB ->> 'code', value::JSONB #>> '{error,code}', '?'
       ), ',' ORDER BY key)
     FROM _lf_values
     WHERE key IN ('bad_both','bad_zero','bad_negative','bad_fraction',
                   'bad_missing','bad_inactive','bad_short','bad_not_array'))),
  (SELECT count(*)::INT FROM _lf_values
   WHERE key IN ('bad_both','bad_zero','bad_negative','bad_fraction',
                 'bad_missing','bad_inactive','bad_short','bad_not_array')
     AND value::JSONB ->> 'ok' = 'false'
     AND COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}') = 'JRN02') = 8
);

-- JRN03: tanggal masa depan, source_event kosong, source_type salah, deskripsi kosong.
INSERT INTO _lf_values (key, value)
SELECT 'bad_future', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'tomorrow'),
  'Tanggal masa depan 9a-1', 'MANUAL', gen_random_uuid(), 'BAD',
  '[{"account_code":"1100","debit":100,"credit":0},{"account_code":"4100","debit":0,"credit":100}]'::JSONB
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'bad_source_empty', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  'Sumber kosong 9a-1', 'MANUAL', gen_random_uuid(), '   ',
  '[{"account_code":"1100","debit":100,"credit":0},{"account_code":"4100","debit":0,"credit":100}]'::JSONB
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'bad_source_type', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  'Tipe sumber salah 9a-1', 'TIDAK_ADA', gen_random_uuid(), 'BAD',
  '[{"account_code":"1100","debit":100,"credit":0},{"account_code":"4100","debit":0,"credit":100}]'::JSONB
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'bad_desc_empty', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  '   ', 'MANUAL', gen_random_uuid(), 'BAD',
  '[{"account_code":"1100","debit":100,"credit":0},{"account_code":"4100","debit":0,"credit":100}]'::JSONB
)::TEXT;

SELECT pg_temp.catat(
  8,
  'JRN03: tanggal masa depan, source_event kosong, source_type salah, deskripsi kosong',
  '4 dari 4 berkode JRN03',
  format('%s dari 4: %s',
    (SELECT count(*)::INT FROM _lf_values
     WHERE key IN ('bad_future','bad_source_empty','bad_source_type','bad_desc_empty')
       AND value::JSONB ->> 'ok' = 'false'
       AND COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}') = 'JRN03'),
    (SELECT string_agg(key || '=' || COALESCE(
         value::JSONB ->> 'code', value::JSONB #>> '{error,code}', '?'
       ), ',' ORDER BY key)
     FROM _lf_values
     WHERE key IN ('bad_future','bad_source_empty','bad_source_type','bad_desc_empty'))),
  (SELECT count(*)::INT FROM _lf_values
   WHERE key IN ('bad_future','bad_source_empty','bad_source_type','bad_desc_empty')
     AND value::JSONB ->> 'ok' = 'false'
     AND COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}') = 'JRN03') = 4
);

INSERT INTO _lf_values (key, value)
SELECT 'bad_leftover', format(
  'entries=%s->%s; lines=%s->%s; entry_src=%s',
  (SELECT value FROM _lf_values WHERE key = 'pre_bad_entries'),
  (SELECT count(*)::TEXT FROM public.journal_entries),
  (SELECT value FROM _lf_values WHERE key = 'pre_bad_lines'),
  (SELECT count(*)::TEXT FROM public.journal_lines),
  (SELECT count(*)::TEXT FROM public.journal_entries e
   WHERE e.source_id = (SELECT value::UUID FROM _lf_values WHERE key = 'src_bad'))
);

SELECT pg_temp.catat(
  9,
  'Posting gagal tidak meninggalkan entri/baris jurnal',
  'entries tetap; lines tetap; entry_src=0',
  (SELECT value FROM _lf_values WHERE key = 'bad_leftover'),
  (SELECT count(*)::INT FROM public.journal_entries)
    = (SELECT value::INT FROM _lf_values WHERE key = 'pre_bad_entries')
  AND (SELECT count(*)::INT FROM public.journal_lines)
    = (SELECT value::INT FROM _lf_values WHERE key = 'pre_bad_lines')
  AND (SELECT count(*)::INT FROM public.journal_entries e
       WHERE e.source_id = (SELECT value::UUID FROM _lf_values WHERE key = 'src_bad')) = 0
);

-- ---------------------------------------------------------------------------
-- (d) Idempotensi kunci sumber: isi sama -> already_posted, isi beda -> JRN05.
-- ---------------------------------------------------------------------------
INSERT INTO _lf_values (key, value) VALUES
  ('pre_idem_entries', (SELECT count(*)::TEXT FROM public.journal_entries)),
  ('pre_idem_lines', (SELECT count(*)::TEXT FROM public.journal_lines));

INSERT INTO _lf_values (key, value)
SELECT 'post_e1_again', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd5'),
  'Penjualan tunai uji 9a-1', 'MANUAL',
  (SELECT value::UUID FROM _lf_values WHERE key = 'src_e1'),
  'POST',
  '[{"account_code":"1100","debit":50000,"credit":0,"memo":"kas masuk"},{"account_code":"4100","debit":0,"credit":50000}]'::JSONB,
  (SELECT value::UUID FROM _lf_values WHERE key = 'owner_id')
)::TEXT;

SELECT pg_temp.catat(
  10,
  'Idempotensi isi sama: already_posted=true, entry_id sama, tanpa duplikat',
  'ok=true; already=true; id_sama=true; jumlah_entri_tetap=true; jumlah_baris_tetap=true; sumber=1',
  format('ok=%s; already=%s; id_sama=%s; entri=%s->%s; baris=%s->%s; sumber=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'post_e1_again'),
    (SELECT value::JSONB #>> '{data,already_posted}' FROM _lf_values WHERE key = 'post_e1_again'),
    (SELECT value::JSONB #>> '{data,entry_id}' FROM _lf_values WHERE key = 'post_e1_again')
      = (SELECT value FROM _lf_values WHERE key = 'e1_id'),
    (SELECT value FROM _lf_values WHERE key = 'pre_idem_entries'),
    (SELECT count(*)::TEXT FROM public.journal_entries),
    (SELECT value FROM _lf_values WHERE key = 'pre_idem_lines'),
    (SELECT count(*)::TEXT FROM public.journal_lines),
    (SELECT count(*)::TEXT FROM public.journal_entries e
     WHERE e.source_type = 'MANUAL'
       AND e.source_id = (SELECT value::UUID FROM _lf_values WHERE key = 'src_e1')
       AND e.source_event = 'POST')),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'post_e1_again') = 'true'
  AND (SELECT value::JSONB #>> '{data,already_posted}' FROM _lf_values WHERE key = 'post_e1_again') = 'true'
  AND (SELECT value::JSONB #>> '{data,entry_id}' FROM _lf_values WHERE key = 'post_e1_again')
    = (SELECT value FROM _lf_values WHERE key = 'e1_id')
  AND (SELECT value::JSONB #>> '{data,journal_number}' FROM _lf_values WHERE key = 'post_e1_again')
    = (SELECT value FROM _lf_values WHERE key = 'e1_num')
  AND (SELECT count(*)::INT FROM public.journal_entries)
    = (SELECT value::INT FROM _lf_values WHERE key = 'pre_idem_entries')
  AND (SELECT count(*)::INT FROM public.journal_lines)
    = (SELECT value::INT FROM _lf_values WHERE key = 'pre_idem_lines')
  AND (SELECT count(*)::INT FROM public.journal_entries e
       WHERE e.source_type = 'MANUAL'
         AND e.source_id = (SELECT value::UUID FROM _lf_values WHERE key = 'src_e1')
         AND e.source_event = 'POST') = 1
);

INSERT INTO _lf_values (key, value)
SELECT 'post_e1_conflict', public.fn_journal_post(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd5'),
  'Penjualan tunai uji 9a-1', 'MANUAL',
  (SELECT value::UUID FROM _lf_values WHERE key = 'src_e1'),
  'POST',
  '[{"account_code":"1100","debit":60000,"credit":0,"memo":"kas masuk"},{"account_code":"4100","debit":0,"credit":60000}]'::JSONB,
  (SELECT value::UUID FROM _lf_values WHERE key = 'owner_id')
)::TEXT;

SELECT pg_temp.catat(
  11,
  'Konflik kunci sumber dengan isi berbeda ditolak JRN05; data lama tetap',
  'ok=false; code=JRN05; hash_sama=true; entri=1',
  format('ok=%s; code=%s; hash_sama=%s; entri=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'post_e1_conflict'),
    (SELECT COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}')
       FROM _lf_values WHERE key = 'post_e1_conflict'),
    (SELECT e.content_hash FROM public.journal_entries e
     WHERE e.entry_id = (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id'))
      = (SELECT value::JSONB #>> '{data,content_hash}' FROM _lf_values WHERE key = 'post_e1'),
    (SELECT count(*)::INT FROM public.journal_entries e
     WHERE e.source_type = 'MANUAL'
       AND e.source_id = (SELECT value::UUID FROM _lf_values WHERE key = 'src_e1')
       AND e.source_event = 'POST')),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'post_e1_conflict') = 'false'
  AND (SELECT COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}')
       FROM _lf_values WHERE key = 'post_e1_conflict') = 'JRN05'
  AND (SELECT e.content_hash FROM public.journal_entries e
       WHERE e.entry_id = (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id'))
    = (SELECT value::JSONB #>> '{data,content_hash}' FROM _lf_values WHERE key = 'post_e1')
  AND (SELECT count(*)::INT FROM public.journal_entries e
       WHERE e.source_type = 'MANUAL'
         AND e.source_id = (SELECT value::UUID FROM _lf_values WHERE key = 'src_e1')
         AND e.source_event = 'POST') = 1
);

-- ---------------------------------------------------------------------------
-- (e) Pembalikan jurnal: mirror debit/kredit, sekali saja, pembalik tidak
--     dapat dibalik, netto pasangan 0.
-- ---------------------------------------------------------------------------
INSERT INTO _lf_values (key, value)
SELECT 'post_rev', public.fn_journal_reverse(
  (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id'),
  'Koreksi uji 9a-1',
  (SELECT value::DATE FROM _lf_values WHERE key = 'today'),
  (SELECT value::UUID FROM _lf_values WHERE key = 'owner_id')
)::TEXT;

INSERT INTO _lf_values (key, value)
SELECT 'rev_id', value::JSONB #>> '{data,entry_id}' FROM _lf_values WHERE key = 'post_rev';
INSERT INTO _lf_values (key, value)
SELECT 'rev_num', value::JSONB #>> '{data,journal_number}' FROM _lf_values WHERE key = 'post_rev';

SELECT pg_temp.catat(
  12,
  'Pembalikan berhasil: REVERSAL, reverses_entry_id benar, deskripsi memuat alasan, nomor urut',
  'ok=true; tipe=REVERSAL; reverses=e1; alasan=true; nomor_urut=true; total=50000',
  format('ok=%s; tipe=%s; reverses_sama=%s; alasan=%s; nomor_urut=%s; total=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'post_rev'),
    (SELECT value::JSONB #>> '{data,source_type}' FROM _lf_values WHERE key = 'post_rev'),
    (SELECT value::JSONB #>> '{data,reverses_entry_id}' FROM _lf_values WHERE key = 'post_rev')
      = (SELECT value FROM _lf_values WHERE key = 'e1_id'),
    (SELECT value::JSONB #>> '{data,description}' FROM _lf_values WHERE key = 'post_rev')
      LIKE '%Koreksi uji 9a-1%',
    (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'rev_num')
      = (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'l3_num') + 1,
    (SELECT value::JSONB #>> '{data,total}' FROM _lf_values WHERE key = 'post_rev')),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'post_rev') = 'true'
  AND (SELECT value::JSONB #>> '{data,source_type}' FROM _lf_values WHERE key = 'post_rev') = 'REVERSAL'
  AND (SELECT value::JSONB #>> '{data,reverses_entry_id}' FROM _lf_values WHERE key = 'post_rev')
    = (SELECT value FROM _lf_values WHERE key = 'e1_id')
  AND (SELECT value::JSONB #>> '{data,reversal_entry_id}' FROM _lf_values WHERE key = 'post_rev')
      IS NULL
  AND (SELECT value::JSONB #>> '{data,is_reversal}' FROM _lf_values WHERE key = 'post_rev') = 'true'
  AND (SELECT value::JSONB #>> '{data,description}' FROM _lf_values WHERE key = 'post_rev')
      LIKE '%Koreksi uji 9a-1%'
  AND (SELECT value::JSONB #>> '{data,journal_number}' FROM _lf_values WHERE key = 'post_rev')
      ~ '^JRN-[0-9]{6}-[0-9]{6}$'
  AND (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'rev_num')
    = (SELECT split_part(value, '-', 3)::INT FROM _lf_values WHERE key = 'l3_num') + 1
  AND (SELECT (value::JSONB #>> '{data,total}')::BIGINT FROM _lf_values WHERE key = 'post_rev') = 50000
);

SELECT pg_temp.catat(
  13,
  'Baris jurnal pembalik adalah cermin debit/kredit jurnal asli',
  'cocok=true',
  format('cocok=%s; aktual=%s',
    COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'code', a.code, 'debit', l.debit, 'credit', l.credit, 'memo', l.memo
      ) ORDER BY l.line_no)
      FROM public.journal_lines l
      JOIN public.accounts a ON a.account_id = l.account_id
      WHERE l.entry_id = (SELECT value::UUID FROM _lf_values WHERE key = 'rev_id')
    ) = '[{"code":"1100","debit":0,"credit":50000,"memo":"kas masuk"},{"code":"4100","debit":50000,"credit":0,"memo":null}]'::JSONB, false),
    COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'code', a.code, 'debit', l.debit, 'credit', l.credit, 'memo', l.memo
      ) ORDER BY l.line_no)::TEXT
      FROM public.journal_lines l
      JOIN public.accounts a ON a.account_id = l.account_id
      WHERE l.entry_id = (SELECT value::UUID FROM _lf_values WHERE key = 'rev_id')
    ), 'NULL')),
  (
    SELECT jsonb_agg(jsonb_build_object(
      'code', a.code, 'debit', l.debit, 'credit', l.credit, 'memo', l.memo
    ) ORDER BY l.line_no)
    FROM public.journal_lines l
    JOIN public.accounts a ON a.account_id = l.account_id
    WHERE l.entry_id = (SELECT value::UUID FROM _lf_values WHERE key = 'rev_id')
  ) = '[{"code":"1100","debit":0,"credit":50000,"memo":"kas masuk"},{"code":"4100","debit":50000,"credit":0,"memo":null}]'::JSONB
);

INSERT INTO _lf_values (key, value)
SELECT 'rev_again', public.fn_journal_reverse(
  (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id'),
  'Dua kali 9a-1', (SELECT value::DATE FROM _lf_values WHERE key = 'today')
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'rev_of_rev', public.fn_journal_reverse(
  (SELECT value::UUID FROM _lf_values WHERE key = 'rev_id'),
  'Balik pembalik 9a-1', (SELECT value::DATE FROM _lf_values WHERE key = 'today')
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'rev_missing', public.fn_journal_reverse(
  gen_random_uuid(), 'Entri tidak ada 9a-1',
  (SELECT value::DATE FROM _lf_values WHERE key = 'today')
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'rev_no_reason', public.fn_journal_reverse(
  (SELECT value::UUID FROM _lf_values WHERE key = 'e2_id'),
  '   ', (SELECT value::DATE FROM _lf_values WHERE key = 'today')
)::TEXT;

SELECT pg_temp.catat(
  14,
  'Pembalikan ganda, pembalik dibalik, entri hilang, alasan kosong ditolak JRN04',
  '4 dari 4 berkode JRN04; reversal_e1=1; reversal_e2=0',
  format('%s dari 4: %s; reversal_e1=%s; reversal_e2=%s',
    (SELECT count(*)::INT FROM _lf_values
     WHERE key IN ('rev_again','rev_of_rev','rev_missing','rev_no_reason')
       AND value::JSONB ->> 'ok' = 'false'
       AND COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}') = 'JRN04'),
    (SELECT string_agg(key || '=' || COALESCE(
         value::JSONB ->> 'code', value::JSONB #>> '{error,code}', '?'
       ), ',' ORDER BY key)
     FROM _lf_values
     WHERE key IN ('rev_again','rev_of_rev','rev_missing','rev_no_reason')),
    (SELECT count(*)::INT FROM public.journal_entries r
     WHERE r.reverses_entry_id = (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id')),
    (SELECT count(*)::INT FROM public.journal_entries r
     WHERE r.reverses_entry_id = (SELECT value::UUID FROM _lf_values WHERE key = 'e2_id'))),
  (SELECT count(*)::INT FROM _lf_values
   WHERE key IN ('rev_again','rev_of_rev','rev_missing','rev_no_reason')
     AND value::JSONB ->> 'ok' = 'false'
     AND COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}') = 'JRN04') = 4
  AND (SELECT count(*)::INT FROM public.journal_entries r
       WHERE r.reverses_entry_id = (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id')) = 1
  AND (SELECT count(*)::INT FROM public.journal_entries r
       WHERE r.reverses_entry_id = (SELECT value::UUID FROM _lf_values WHERE key = 'e2_id')) = 0
);

SELECT pg_temp.catat(
  15,
  'Pasangan jurnal asli + pembalik netto 0 per akun dan total debit=kredit',
  'akun_netto_nol=2; total_debit=100000; total_kredit=100000',
  format('akun_netto_nol=%s; total_debit=%s; total_kredit=%s',
    (SELECT count(*)::INT
     FROM (
       SELECT a.code, SUM(l.debit - l.credit) AS netto
       FROM public.journal_lines l
       JOIN public.accounts a ON a.account_id = l.account_id
       WHERE l.entry_id IN (
         (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id'),
         (SELECT value::UUID FROM _lf_values WHERE key = 'rev_id')
       )
       GROUP BY a.code
       HAVING SUM(l.debit - l.credit) = 0
     ) z),
    (SELECT COALESCE(SUM(l.debit), 0)::BIGINT
     FROM public.journal_lines l
     WHERE l.entry_id IN (
       (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id'),
       (SELECT value::UUID FROM _lf_values WHERE key = 'rev_id')
     )),
    (SELECT COALESCE(SUM(l.credit), 0)::BIGINT
     FROM public.journal_lines l
     WHERE l.entry_id IN (
       (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id'),
       (SELECT value::UUID FROM _lf_values WHERE key = 'rev_id')
     ))),
  (SELECT count(*)::INT
   FROM (
     SELECT a.code
     FROM public.journal_lines l
     JOIN public.accounts a ON a.account_id = l.account_id
     WHERE l.entry_id IN (
       (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id'),
       (SELECT value::UUID FROM _lf_values WHERE key = 'rev_id')
     )
     GROUP BY a.code
     HAVING SUM(l.debit - l.credit) <> 0
   ) z) = 0
  AND (SELECT COUNT(DISTINCT a.code)
       FROM public.journal_lines l
       JOIN public.accounts a ON a.account_id = l.account_id
       WHERE l.entry_id IN (
         (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id'),
         (SELECT value::UUID FROM _lf_values WHERE key = 'rev_id')
       )) = 2
  AND (SELECT COALESCE(SUM(l.debit), 0)::BIGINT
       FROM public.journal_lines l
       WHERE l.entry_id IN (
         (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id'),
         (SELECT value::UUID FROM _lf_values WHERE key = 'rev_id')
       )) = 100000
  AND (SELECT COALESCE(SUM(l.credit), 0)::BIGINT
       FROM public.journal_lines l
       WHERE l.entry_id IN (
         (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id'),
         (SELECT value::UUID FROM _lf_values WHERE key = 'rev_id')
       )) = 100000
);

-- ---------------------------------------------------------------------------
-- (f) Append-only jurnal dan guard akun.
-- ---------------------------------------------------------------------------
INSERT INTO _lf_values (key, value)
SELECT 'try_upd_entry', pg_temp.lf_try(format(
  'UPDATE public.journal_entries SET description = %L WHERE entry_id = %L',
  'Diubah langsung', (SELECT value FROM _lf_values WHERE key = 'e1_id')
));
INSERT INTO _lf_values (key, value)
SELECT 'try_del_entry', pg_temp.lf_try(format(
  'DELETE FROM public.journal_entries WHERE entry_id = %L',
  (SELECT value FROM _lf_values WHERE key = 'e1_id')
));
-- Selesaikan event constraint trigger yang tertunda (semua fixture seimbang)
-- agar TRUNCATE mencapai trigger append-only, lalu kembalikan mode DEFERRED.
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;
INSERT INTO _lf_values (key, value)
SELECT 'try_trunc_entry', pg_temp.lf_try('TRUNCATE public.journal_entries CASCADE');
INSERT INTO _lf_values (key, value)
SELECT 'try_upd_line', pg_temp.lf_try(format(
  'UPDATE public.journal_lines SET debit = 1 WHERE entry_id = %L AND line_no = 1',
  (SELECT value FROM _lf_values WHERE key = 'e1_id')
));
INSERT INTO _lf_values (key, value)
SELECT 'try_del_line', pg_temp.lf_try(format(
  'DELETE FROM public.journal_lines WHERE entry_id = %L AND line_no = 1',
  (SELECT value FROM _lf_values WHERE key = 'e1_id')
));
INSERT INTO _lf_values (key, value)
SELECT 'try_trunc_line', pg_temp.lf_try('TRUNCATE public.journal_lines');

SELECT pg_temp.catat(
  16,
  'Append-only: UPDATE/DELETE/TRUNCATE journal_entries dan journal_lines ditolak',
  '6 dari 6 SQLSTATE 42501 + pesan append-only; data utuh',
  format('%s dari 6 ditolak; %s; entri=%s; baris=%s',
    (SELECT count(*)::INT FROM _lf_values
     WHERE key IN ('try_upd_entry','try_del_entry','try_trunc_entry',
                   'try_upd_line','try_del_line','try_trunc_line')
       AND pg_temp.lf_err_code(value) = '42501'
       AND position('append-only' IN value) > 0),
    (SELECT string_agg(key || '=' || pg_temp.lf_err_code(value), ',' ORDER BY key)
     FROM _lf_values
     WHERE key IN ('try_upd_entry','try_del_entry','try_trunc_entry',
                   'try_upd_line','try_del_line','try_trunc_line')),
    (SELECT count(*)::TEXT FROM public.journal_entries),
    (SELECT count(*)::TEXT FROM public.journal_lines)),
  (SELECT count(*)::INT FROM _lf_values
   WHERE key IN ('try_upd_entry','try_del_entry','try_trunc_entry',
                 'try_upd_line','try_del_line','try_trunc_line')
     AND pg_temp.lf_err_code(value) = '42501'
     AND position('append-only' IN value) > 0) = 6
  AND (SELECT count(*)::INT FROM public.journal_entries)
    = (SELECT value::INT FROM _lf_values WHERE key = 'base_journal_entries') + 6
  AND (SELECT count(*)::INT FROM public.journal_lines)
    = (SELECT value::INT FROM _lf_values WHERE key = 'base_journal_lines') + 14
);

INSERT INTO _lf_values (key, value)
SELECT 'try_del_account', pg_temp.lf_try(format(
  'DELETE FROM public.accounts WHERE account_id = %L',
  (SELECT value FROM _lf_values WHERE key = 'test_acc')
));
INSERT INTO _lf_values (key, value)
SELECT 'try_trunc_accounts', pg_temp.lf_try('TRUNCATE public.accounts CASCADE');
INSERT INTO _lf_values (key, value)
SELECT 'try_chg_sys_code', pg_temp.lf_try(
  'UPDATE public.accounts SET code = ''9998'' WHERE code = ''1100'''
);
INSERT INTO _lf_values (key, value)
SELECT 'try_chg_sys_nb', pg_temp.lf_try(
  'UPDATE public.accounts SET normal_balance = ''CREDIT'' WHERE code = ''1100'''
);
INSERT INTO _lf_values (key, value)
SELECT 'try_chg_sys_flag', pg_temp.lf_try(
  'UPDATE public.accounts SET is_system = false WHERE code = ''1100'''
);
INSERT INTO _lf_values (key, value)
SELECT 'try_off_sys', pg_temp.lf_try(
  'UPDATE public.accounts SET is_active = false WHERE code = ''1100'''
);
INSERT INTO _lf_values (key, value)
SELECT 'try_off_used', pg_temp.lf_try(
  'UPDATE public.accounts SET is_active = false WHERE code = (SELECT value FROM _lf_values WHERE key = ''test_code'')'
);

SELECT pg_temp.catat(
  17,
  'Guard akun: hapus/TRUNCATE/ubah akun sistem/nonaktifkan akun sistem atau terpakai ditolak',
  'hapus=42501; truncate=42501; kode=42501; nb=42501; flag=42501; off_sys=23514; off_used=23514',
  format('hapus=%s; truncate=%s; kode=%s; nb=%s; flag=%s; off_sys=%s; off_used=%s',
    pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_del_account')),
    pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_trunc_accounts')),
    pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_chg_sys_code')),
    pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_chg_sys_nb')),
    pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_chg_sys_flag')),
    pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_off_sys')),
    pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_off_used'))),
  pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_del_account')) = '42501'
  AND pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_trunc_accounts')) = '42501'
  AND pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_chg_sys_code')) = '42501'
  AND pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_chg_sys_nb')) = '42501'
  AND pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_chg_sys_flag')) = '42501'
  AND pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_off_sys')) = '23514'
  AND pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_off_used')) = '23514'
);

-- Akun non-sistem tanpa baris jurnal boleh dinonaktifkan; kode/tipe sistem tetap.
INSERT INTO _lf_values (key, value)
SELECT 'new_account_code', value || '-D' FROM _lf_values WHERE key = 'prefix';
INSERT INTO public.accounts (code, name, account_type, normal_balance, is_system, is_active)
SELECT value || '-D', 'Akun Uji Nonaktifkan 9a-1', 'ASSET', 'DEBIT', false, true
FROM _lf_values WHERE key = 'prefix';
UPDATE public.accounts SET is_active = false
WHERE code = (SELECT value FROM _lf_values WHERE key = 'new_account_code');

INSERT INTO _lf_values (key, value)
SELECT 'try_bad_nb', pg_temp.lf_try(
  'INSERT INTO public.accounts (code, name, account_type, normal_balance) VALUES (''9997'', ''Salah NB'', ''ASSET'', ''CREDIT'')'
);

SELECT pg_temp.catat(
  18,
  'Akun non-sistem tanpa jurnal dapat dinonaktifkan; kombinasi tipe/normal_balance salah ditolak CHECK',
  'nonaktif=true; bad_nb=23514',
  format('nonaktif=%s; bad_nb=%s',
    (SELECT (NOT is_active)::TEXT FROM public.accounts
     WHERE code = (SELECT value FROM _lf_values WHERE key = 'new_account_code')),
    pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_bad_nb'))),
  (SELECT is_active = false FROM public.accounts
   WHERE code = (SELECT value FROM _lf_values WHERE key = 'new_account_code'))
  AND pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'try_bad_nb')) = '23514'
);

-- ---------------------------------------------------------------------------
-- (g) Constraint trigger DEFERRABLE INITIALLY DEFERRED: insert langsung tidak
--     seimbang / tanpa baris ditolak saat constraint dijalankan (COMMIT).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pg_temp.lf_min_lines_probe()
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp AS $$
BEGIN
  INSERT INTO public.journal_entries (
    journal_number, entry_date, description, source_type, source_event, content_hash
  ) VALUES (
    'JRN-197001-999999',
    (now() AT TIME ZONE 'Asia/Jakarta')::DATE,
    'Probe header tanpa baris', 'MANUAL', 'PROBE_MIN', repeat('0', 64)
  );
  SET CONSTRAINTS ALL IMMEDIATE;
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE || '|' || SQLERRM;
END;
$$;

INSERT INTO _lf_values (key, value)
SELECT 'probe_unbal', pg_temp.lf_balance_probe(
  (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id'),
  (SELECT value::UUID FROM _lf_values WHERE key = 'test_acc')
);
INSERT INTO _lf_values (key, value)
SELECT 'probe_min_lines', pg_temp.lf_min_lines_probe();
INSERT INTO _lf_values (key, value)
SELECT 'probe_counts', format('e1_lines=%s; entries=%s',
  (SELECT count(*)::TEXT FROM public.journal_lines
   WHERE entry_id = (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id')),
  (SELECT count(*)::TEXT FROM public.journal_entries));

SELECT pg_temp.catat(
  19,
  'Constraint deferred: insert langsung tak seimbang dan header tanpa baris ditolak',
  'unbal=23514(tidak seimbang); min=23514(minimal 2 baris); e1_lines=2; entries=6',
  format('unbal=%s (%s); min=%s; %s',
    pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'probe_unbal')),
    pg_temp.lf_err_msg((SELECT value FROM _lf_values WHERE key = 'probe_unbal')),
    (SELECT value FROM _lf_values WHERE key = 'probe_min_lines'),
    (SELECT value FROM _lf_values WHERE key = 'probe_counts')),
  pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'probe_unbal')) = '23514'
  AND position('tidak seimbang' IN (SELECT value FROM _lf_values WHERE key = 'probe_unbal')) > 0
  AND pg_temp.lf_err_code((SELECT value FROM _lf_values WHERE key = 'probe_min_lines')) = '23514'
  AND position('minimal 2 baris' IN (SELECT value FROM _lf_values WHERE key = 'probe_min_lines')) > 0
  AND (SELECT count(*)::INT FROM public.journal_lines
       WHERE entry_id = (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id')) = 2
  AND (SELECT count(*)::INT FROM public.journal_entries)
    = (SELECT value::INT FROM _lf_values WHERE key = 'base_journal_entries') + 6
);

-- ---------------------------------------------------------------------------
-- (h) ACL: RLS, tanpa grant tulis, RPC publik hanya authenticated, internal
--     tanpa GRANT, anon tidak bisa apa pun.
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(
  20,
  'Tabel baru: RLS ENABLE+FORCE, authenticated hanya SELECT, tanpa grant tulis; anon/service_role tanpa hak',
  'force=3; auth_select=3; tulis_auth=0; tulis_anon=0; select_anon=0; tulis_service=0',
  format('force=%s; auth_select=%s; tulis_auth=%s; tulis_anon=%s; select_anon=%s; tulis_service=%s',
    (SELECT count(*)::INT FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname IN ('accounts','journal_entries','journal_lines')
       AND c.relrowsecurity AND c.relforcerowsecurity),
    (SELECT count(*)::INT FROM unnest(ARRAY['accounts','journal_entries','journal_lines']) t
     WHERE has_table_privilege('authenticated', 'public.' || t, 'SELECT')),
    (SELECT count(*)::INT FROM unnest(ARRAY['accounts','journal_entries','journal_lines']) t
     CROSS JOIN unnest(ARRAY['INSERT','UPDATE','DELETE','TRUNCATE']) p
     WHERE has_table_privilege('authenticated', 'public.' || t, p)),
    (SELECT count(*)::INT FROM unnest(ARRAY['accounts','journal_entries','journal_lines']) t
     CROSS JOIN unnest(ARRAY['INSERT','UPDATE','DELETE','TRUNCATE']) p
     WHERE has_table_privilege('anon', 'public.' || t, p)),
    (SELECT count(*)::INT FROM unnest(ARRAY['accounts','journal_entries','journal_lines']) t
     WHERE has_table_privilege('anon', 'public.' || t, 'SELECT')),
    (SELECT count(*)::INT FROM unnest(ARRAY['accounts','journal_entries','journal_lines']) t
     CROSS JOIN unnest(ARRAY['INSERT','UPDATE','DELETE','TRUNCATE']) p
     WHERE has_table_privilege('service_role', 'public.' || t, p))),
  (SELECT count(*)::INT FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public'
     AND c.relname IN ('accounts','journal_entries','journal_lines')
     AND c.relrowsecurity AND c.relforcerowsecurity) = 3
  AND (SELECT count(*)::INT FROM unnest(ARRAY['accounts','journal_entries','journal_lines']) t
       WHERE has_table_privilege('authenticated', 'public.' || t, 'SELECT')) = 3
  AND (SELECT count(*)::INT FROM unnest(ARRAY['accounts','journal_entries','journal_lines']) t
       CROSS JOIN unnest(ARRAY['INSERT','UPDATE','DELETE','TRUNCATE']) p
       WHERE has_table_privilege('authenticated', 'public.' || t, p)) = 0
  AND (SELECT count(*)::INT FROM unnest(ARRAY['accounts','journal_entries','journal_lines']) t
       CROSS JOIN unnest(ARRAY['INSERT','UPDATE','DELETE','TRUNCATE']) p
       WHERE has_table_privilege('anon', 'public.' || t, p)) = 0
  AND (SELECT count(*)::INT FROM unnest(ARRAY['accounts','journal_entries','journal_lines']) t
       WHERE has_table_privilege('anon', 'public.' || t, 'SELECT')) = 0
  AND (SELECT count(*)::INT FROM unnest(ARRAY['accounts','journal_entries','journal_lines']) t
       CROSS JOIN unnest(ARRAY['INSERT','UPDATE','DELETE','TRUNCATE']) p
       WHERE has_table_privilege('service_role', 'public.' || t, p)) = 0
);

SELECT pg_temp.catat(
  21,
  '5 RPC baca: SECURITY DEFINER, STABLE, search_path tetap, signature benar, EXECUTE authenticated saja',
  'cocok=5; sig=5',
  format('cocok=%s; sig=%s',
    (WITH expected(proname, args) AS (VALUES
       ('account_list', 'p_include_inactive boolean'),
       ('journal_list', 'p_from date, p_to date, p_source_type text, p_account_code text, p_limit integer, p_offset integer'),
       ('journal_get', 'p_entry_id uuid'),
       ('account_ledger', 'p_account_code text, p_from date, p_to date, p_limit integer, p_offset integer'),
       ('trial_balance', 'p_as_of date')
     )
     SELECT count(*)::INT
     FROM expected e
     JOIN pg_proc p ON p.proname = e.proname
     JOIN pg_namespace n ON n.oid = p.pronamespace AND n.nspname = 'public'
     WHERE p.prosecdef
       AND p.provolatile = 's'
       AND p.proconfig @> ARRAY['search_path=public, pg_temp']
       AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
       AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
       AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')
       AND pg_get_function_identity_arguments(p.oid) = e.args),
    (SELECT count(*)::INT FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN ('account_list','journal_list','journal_get','account_ledger','trial_balance')
       AND p.proargtypes IS NOT NULL)),
  (WITH expected(proname, args) AS (VALUES
     ('account_list', 'p_include_inactive boolean'),
     ('journal_list', 'p_from date, p_to date, p_source_type text, p_account_code text, p_limit integer, p_offset integer'),
     ('journal_get', 'p_entry_id uuid'),
     ('account_ledger', 'p_account_code text, p_from date, p_to date, p_limit integer, p_offset integer'),
     ('trial_balance', 'p_as_of date')
   )
   SELECT count(*)::INT
   FROM expected e
   JOIN pg_proc p ON p.proname = e.proname
   JOIN pg_namespace n ON n.oid = p.pronamespace AND n.nspname = 'public'
   WHERE p.prosecdef
     AND p.provolatile = 's'
     AND p.proconfig @> ARRAY['search_path=public, pg_temp']
     AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
     AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
     AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')
     AND pg_get_function_identity_arguments(p.oid) = e.args) = 5
  AND (SELECT count(*)::INT FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public'
         AND p.proname IN ('account_list','journal_list','journal_get','account_ledger','trial_balance')) = 5
);

SELECT pg_temp.catat(
  22,
  'Fungsi internal fn_* ledger: SECURITY DEFINER, search_path tetap, tanpa GRANT/auth/anon/service_role',
  'cocok=11 dari 11',
  format('cocok=%s dari 11: %s',
    (SELECT count(*)::INT FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN (
         'fn_accounts_guard','fn_journal_append_only','fn_journal_entry_date_guard',
         'fn_journal_balance_check','fn_ledger_deny','fn_ledger_authorize',
         'fn_journal_next_number','fn_journal_entry_summary','fn_journal_post_internal',
         'fn_journal_post','fn_journal_reverse'
       )
       AND p.prosecdef
       AND p.proconfig @> ARRAY['search_path=public, pg_temp']
       AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
       AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
       AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')),
    (SELECT string_agg(p.proname || ':' || has_function_privilege('authenticated', p.oid, 'EXECUTE')::TEXT, ',')
     FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN (
         'fn_accounts_guard','fn_journal_append_only','fn_journal_entry_date_guard',
         'fn_journal_balance_check','fn_ledger_deny','fn_ledger_authorize',
         'fn_journal_next_number','fn_journal_entry_summary','fn_journal_post_internal',
         'fn_journal_post','fn_journal_reverse'
       ))),
  (SELECT count(*)::INT FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.proname IN (
       'fn_accounts_guard','fn_journal_append_only','fn_journal_entry_date_guard',
       'fn_journal_balance_check','fn_ledger_deny','fn_ledger_authorize',
       'fn_journal_next_number','fn_journal_entry_summary','fn_journal_post_internal',
       'fn_journal_post','fn_journal_reverse'
     )) = 11
  AND (SELECT count(*)::INT FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public'
         AND p.proname IN (
           'fn_accounts_guard','fn_journal_append_only','fn_journal_entry_date_guard',
           'fn_journal_balance_check','fn_ledger_deny','fn_ledger_authorize',
           'fn_journal_next_number','fn_journal_entry_summary','fn_journal_post_internal',
           'fn_journal_post','fn_journal_reverse'
         )
         AND p.prosecdef
         AND p.proconfig @> ARRAY['search_path=public, pg_temp']
         AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
         AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
         AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 11
);

-- Pengguna authenticated (OWNER) tetap tidak boleh memanggil fungsi internal
-- maupun menulis langsung ke tabel baru.
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT value::UUID FROM _lf_values WHERE key = 'owner_id'));

INSERT INTO _lf_values (key, value) VALUES
  ('try_fn_post', pg_temp.lf_try(
    'SELECT public.fn_journal_post(NULL::date, NULL::text, NULL::text, NULL::uuid, NULL::text, NULL::jsonb, NULL::uuid)'
  )),
  ('try_fn_reverse', pg_temp.lf_try(
    'SELECT public.fn_journal_reverse(NULL::uuid, NULL::text, NULL::date, NULL::uuid)'
  ));

INSERT INTO _lf_values (key, value) VALUES
  ('try_auth_ins_acc', pg_temp.lf_try(
    'INSERT INTO public.accounts (code, name, account_type, normal_balance) VALUES (''AUTHX'', ''Auth X'', ''ASSET'', ''DEBIT'')'
  )),
  ('try_auth_upd_acc', pg_temp.lf_try(
    'UPDATE public.accounts SET name = ''Diubah Auth'' WHERE code = ''1100'''
  )),
  ('try_auth_del_acc', pg_temp.lf_try(
    'DELETE FROM public.accounts WHERE code = ''1100'''
  ));

INSERT INTO _lf_values (key, value)
SELECT 'try_auth_ins_entry', pg_temp.lf_try(
  'INSERT INTO public.journal_entries (journal_number, entry_date, description, source_type, source_event, content_hash) '
  || 'VALUES (''JRN-209912-000001'', CURRENT_DATE, ''Auth'', ''MANUAL'', ''AUTH'', ''x'')'
);
INSERT INTO _lf_values (key, value)
SELECT 'try_auth_upd_entry', pg_temp.lf_try(format(
  'UPDATE public.journal_entries SET description = %L WHERE entry_id = %L',
  'Diubah Auth', (SELECT value FROM _lf_values WHERE key = 'e1_id')
));
INSERT INTO _lf_values (key, value)
SELECT 'try_auth_del_entry', pg_temp.lf_try(format(
  'DELETE FROM public.journal_entries WHERE entry_id = %L',
  (SELECT value FROM _lf_values WHERE key = 'e1_id')
));

INSERT INTO _lf_values (key, value)
SELECT 'try_auth_ins_line', pg_temp.lf_try(format(
  'INSERT INTO public.journal_lines (entry_id, line_no, account_id, debit, credit) VALUES (%L, 99, %L, 1, 0)',
  (SELECT value FROM _lf_values WHERE key = 'e1_id'),
  (SELECT value FROM _lf_values WHERE key = 'test_acc')
));
INSERT INTO _lf_values (key, value)
SELECT 'try_auth_upd_line', pg_temp.lf_try(format(
  'UPDATE public.journal_lines SET debit = 1 WHERE entry_id = %L AND line_no = 1',
  (SELECT value FROM _lf_values WHERE key = 'e1_id')
));
INSERT INTO _lf_values (key, value)
SELECT 'try_auth_del_line', pg_temp.lf_try(format(
  'DELETE FROM public.journal_lines WHERE entry_id = %L AND line_no = 1',
  (SELECT value FROM _lf_values WHERE key = 'e1_id')
));

SELECT pg_temp.catat(
  23,
  'Authenticated tidak bisa EXECUTE fn_journal_post/fn_journal_reverse (tanpa GRANT)',
  '2 dari 2 SQLSTATE 42501',
  format('%s dari 2: %s',
    (SELECT count(*)::INT FROM _lf_values
     WHERE key IN ('try_fn_post','try_fn_reverse')
       AND pg_temp.lf_err_code(value) = '42501'),
    (SELECT string_agg(key || '=' || pg_temp.lf_err_code(value), ',' ORDER BY key)
     FROM _lf_values WHERE key IN ('try_fn_post','try_fn_reverse'))),
  (SELECT count(*)::INT FROM _lf_values
   WHERE key IN ('try_fn_post','try_fn_reverse')
     AND pg_temp.lf_err_code(value) = '42501') = 2
);

SELECT pg_temp.catat(
  24,
  'Authenticated tidak bisa INSERT/UPDATE/DELETE langsung ke accounts/journal_entries/journal_lines',
  '9 dari 9 ditolak 42501; data tetap',
  format('%s dari 9 ditolak: %s',
    (SELECT count(*)::INT FROM _lf_values
     WHERE key IN ('try_auth_ins_acc','try_auth_upd_acc','try_auth_del_acc',
                   'try_auth_ins_entry','try_auth_upd_entry','try_auth_del_entry',
                   'try_auth_ins_line','try_auth_upd_line','try_auth_del_line')
       AND pg_temp.lf_err_code(value) = '42501'),
    (SELECT string_agg(key || '=' || pg_temp.lf_err_code(value), ',' ORDER BY key)
     FROM _lf_values
     WHERE key IN ('try_auth_ins_acc','try_auth_upd_acc','try_auth_del_acc',
                   'try_auth_ins_entry','try_auth_upd_entry','try_auth_del_entry',
                   'try_auth_ins_line','try_auth_upd_line','try_auth_del_line'))),
  (SELECT count(*)::INT FROM _lf_values
   WHERE key IN ('try_auth_ins_acc','try_auth_upd_acc','try_auth_del_acc',
                 'try_auth_ins_entry','try_auth_upd_entry','try_auth_del_entry',
                 'try_auth_ins_line','try_auth_upd_line','try_auth_del_line')
     AND pg_temp.lf_err_code(value) = '42501') = 9
  AND (SELECT count(*)::INT FROM public.journal_entries)
    = (SELECT value::INT FROM _lf_values WHERE key = 'base_journal_entries') + 6
  AND (SELECT count(*)::INT FROM public.journal_lines)
    = (SELECT value::INT FROM _lf_values WHERE key = 'base_journal_lines') + 14
  AND (SELECT count(*)::INT FROM public.accounts WHERE code = 'AUTHX') = 0
);

-- Anon tidak bisa apa pun (RPC baca, SELECT tabel, tulis tabel).
RESET ROLE;
SET LOCAL ROLE anon;
SELECT pg_temp.set_claims((SELECT value::UUID FROM _lf_values WHERE key = 'owner_id'));

INSERT INTO _lf_values (key, value) VALUES
  ('anon_account_list', pg_temp.lf_try('SELECT public.account_list()')),
  ('anon_journal_list', pg_temp.lf_try('SELECT public.journal_list(NULL::date, NULL::date, NULL::text, NULL::text, 10, 0)')),
  ('anon_journal_get', pg_temp.lf_try('SELECT public.journal_get(NULL::uuid)')),
  ('anon_account_ledger', pg_temp.lf_try('SELECT public.account_ledger(NULL::text, NULL::date, NULL::date, 10, 0)')),
  ('anon_trial_balance', pg_temp.lf_try('SELECT public.trial_balance(NULL::date)')),
  ('anon_sel_accounts', pg_temp.lf_try('SELECT count(*) FROM public.accounts')),
  ('anon_sel_entries', pg_temp.lf_try('SELECT count(*) FROM public.journal_entries')),
  ('anon_sel_lines', pg_temp.lf_try('SELECT count(*) FROM public.journal_lines')),
  ('anon_ins_accounts', pg_temp.lf_try(
    'INSERT INTO public.accounts (code, name, account_type, normal_balance) VALUES (''ANONX'', ''Anon X'', ''ASSET'', ''DEBIT'')'
  ));

RESET ROLE;

SELECT pg_temp.catat(
  25,
  'Anon ditolak pada 5 RPC baca, SELECT 3 tabel, dan INSERT tabel',
  '9 dari 9 SQLSTATE 42501',
  format('%s dari 9: %s',
    (SELECT count(*)::INT FROM _lf_values WHERE key LIKE 'anon_%'
       AND key IN ('anon_account_list','anon_journal_list','anon_journal_get',
                   'anon_account_ledger','anon_trial_balance','anon_sel_accounts',
                   'anon_sel_entries','anon_sel_lines','anon_ins_accounts')
       AND pg_temp.lf_err_code(value) = '42501'),
    (SELECT string_agg(key || '=' || pg_temp.lf_err_code(value), ',' ORDER BY key)
     FROM _lf_values WHERE key IN ('anon_account_list','anon_journal_list','anon_journal_get',
                   'anon_account_ledger','anon_trial_balance','anon_sel_accounts',
                   'anon_sel_entries','anon_sel_lines','anon_ins_accounts'))),
  (SELECT count(*)::INT FROM _lf_values
   WHERE key IN ('anon_account_list','anon_journal_list','anon_journal_get',
                 'anon_account_ledger','anon_trial_balance','anon_sel_accounts',
                 'anon_sel_entries','anon_sel_lines','anon_ins_accounts')
     AND pg_temp.lf_err_code(value) = '42501') = 9
  AND (SELECT count(*)::INT FROM public.accounts WHERE code = 'ANONX') = 0
);

-- ---------------------------------------------------------------------------
-- (i)-(j) RPC baca: OWNER dan ADMIN berhasil dengan hasil sama; CASHIER AUTH2.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT value::UUID FROM _lf_values WHERE key = 'owner_id'));

INSERT INTO _lf_values (key, value)
SELECT 'owner_account_list', public.account_list()::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_account_list_all', public.account_list(true)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_jget_e1', public.journal_get(
  (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id')
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_jget_rev', public.journal_get(
  (SELECT value::UUID FROM _lf_values WHERE key = 'rev_id')
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_jlist_custom', public.journal_list(
  NULL, NULL, 'MANUAL',
  (SELECT value FROM _lf_values WHERE key = 'test_code'), 50, 0
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_jlist_date', public.journal_list(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd3'),
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  NULL, (SELECT value FROM _lf_values WHERE key = 'test_code'), 50, 0
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_jlist_limit', public.journal_list(
  NULL, NULL, NULL,
  (SELECT value FROM _lf_values WHERE key = 'test_code'), 1, 1
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_jlist_rev', public.journal_list(
  NULL, NULL, 'REVERSAL', '1100', 50, 0
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_jlist_badlim0', public.journal_list(
  NULL, NULL, NULL, (SELECT value FROM _lf_values WHERE key = 'test_code'), 0, 0
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_jlist_badlim201', public.journal_list(
  NULL, NULL, NULL, (SELECT value FROM _lf_values WHERE key = 'test_code'), 201, 0
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_jlist_badoff', public.journal_list(
  NULL, NULL, NULL, (SELECT value FROM _lf_values WHERE key = 'test_code'), 10, -1
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_jlist_badrange', public.journal_list(
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  (SELECT value::DATE FROM _lf_values WHERE key = 'd3'),
  NULL, NULL, 10, 0
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_ledger_test', public.account_ledger(
  (SELECT value FROM _lf_values WHERE key = 'test_code'),
  (SELECT value::DATE FROM _lf_values WHERE key = 'd3'),
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  50, 0
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_ledger_rev', public.account_ledger(
  (SELECT value FROM _lf_values WHERE key = 'rev_code'),
  (SELECT value::DATE FROM _lf_values WHERE key = 'd3'),
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  50, 0
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_ledger_page', public.account_ledger(
  (SELECT value FROM _lf_values WHERE key = 'test_code'),
  (SELECT value::DATE FROM _lf_values WHERE key = 'd3'),
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  1, 1
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_ledger_badlim', public.account_ledger(
  (SELECT value FROM _lf_values WHERE key = 'test_code'),
  (SELECT value::DATE FROM _lf_values WHERE key = 'd3'),
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  0, 0
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_ledger_badcode', public.account_ledger(
  '9999-TIDAK-ADA',
  (SELECT value::DATE FROM _lf_values WHERE key = 'd3'),
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  50, 0
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'owner_trial', public.trial_balance(
  (SELECT value::DATE FROM _lf_values WHERE key = 'today')
)::TEXT;

SELECT pg_temp.set_claims((SELECT value::UUID FROM _lf_values WHERE key = 'admin_id'));

INSERT INTO _lf_values (key, value)
SELECT 'admin_account_list', public.account_list()::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'admin_jget_e1', public.journal_get(
  (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id')
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'admin_jlist_custom', public.journal_list(
  NULL, NULL, 'MANUAL',
  (SELECT value FROM _lf_values WHERE key = 'test_code'), 50, 0
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'admin_ledger_test', public.account_ledger(
  (SELECT value FROM _lf_values WHERE key = 'test_code'),
  (SELECT value::DATE FROM _lf_values WHERE key = 'd3'),
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  50, 0
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'admin_trial', public.trial_balance(
  (SELECT value::DATE FROM _lf_values WHERE key = 'today')
)::TEXT;

SELECT pg_temp.set_claims((SELECT value::UUID FROM _lf_values WHERE key = 'cashier_id'));

INSERT INTO _lf_values (key, value)
SELECT 'cash_account_list', public.account_list()::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'cash_journal_list', public.journal_list(
  NULL, NULL, NULL, NULL, 10, 0
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'cash_journal_get', public.journal_get(
  (SELECT value::UUID FROM _lf_values WHERE key = 'e1_id')
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'cash_account_ledger', public.account_ledger(
  (SELECT value FROM _lf_values WHERE key = 'test_code'),
  (SELECT value::DATE FROM _lf_values WHERE key = 'd3'),
  (SELECT value::DATE FROM _lf_values WHERE key = 'd1'),
  50, 0
)::TEXT;
INSERT INTO _lf_values (key, value)
SELECT 'cash_trial_balance', public.trial_balance(
  (SELECT value::DATE FROM _lf_values WHERE key = 'today')
)::TEXT;

RESET ROLE;

SELECT pg_temp.catat(
  26,
  'OWNER account_list: aktif default, include_inactive=true memuat akun nonaktif, total=jumlah items',
  'ok=true; total=items; test_ada=true; inactive_default=false; inactive_all=true; system_true=true',
  format('ok=%s; total=%s; items=%s; test_ada=%s; inactive_default=%s; inactive_all=%s; system_true=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_account_list'),
    (SELECT value::JSONB #>> '{data,total}' FROM _lf_values WHERE key = 'owner_account_list'),
    (SELECT jsonb_array_length(value::JSONB #> '{data,items}') FROM _lf_values WHERE key = 'owner_account_list'),
    (SELECT EXISTS (
       SELECT 1 FROM jsonb_array_elements(
         (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_account_list')
       ) x WHERE x ->> 'code' = (SELECT value FROM _lf_values WHERE key = 'test_code')
     )),
    (SELECT EXISTS (
       SELECT 1 FROM jsonb_array_elements(
         (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_account_list')
       ) x WHERE x ->> 'code' = (SELECT value FROM _lf_values WHERE key = 'inactive_code')
     )),
    (SELECT EXISTS (
       SELECT 1 FROM jsonb_array_elements(
         (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_account_list_all')
       ) x WHERE x ->> 'code' = (SELECT value FROM _lf_values WHERE key = 'inactive_code')
     )),
    (SELECT EXISTS (
       SELECT 1 FROM jsonb_array_elements(
         (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_account_list')
       ) x WHERE x ->> 'code' = '1100' AND x ->> 'account_type' = 'ASSET'
         AND x ->> 'normal_balance' = 'DEBIT' AND (x ->> 'is_system')::BOOLEAN
     ))),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_account_list') = 'true'
  AND (SELECT (value::JSONB #>> '{data,total}')::INT FROM _lf_values WHERE key = 'owner_account_list')
    = (SELECT jsonb_array_length(value::JSONB #> '{data,items}') FROM _lf_values WHERE key = 'owner_account_list')
  AND (SELECT (value::JSONB #>> '{data,include_inactive}')::BOOLEAN FROM _lf_values WHERE key = 'owner_account_list') = false
  AND (SELECT (value::JSONB #>> '{data,include_inactive}')::BOOLEAN FROM _lf_values WHERE key = 'owner_account_list_all') = true
  AND (SELECT count(*)::INT FROM jsonb_array_elements(
         (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_account_list')
       ) x
       WHERE x ->> 'code' = (SELECT value FROM _lf_values WHERE key = 'inactive_code')) = 0
  AND EXISTS (
    SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_account_list')
    ) x
    WHERE x ->> 'code' = (SELECT value FROM _lf_values WHERE key = 'test_code')
      AND x ->> 'name' = 'Akun Uji Ledger 9a-1'
      AND x ->> 'account_type' = 'ASSET'
      AND x ->> 'normal_balance' = 'DEBIT'
      AND (x ->> 'is_system')::BOOLEAN = false
      AND (x ->> 'is_active')::BOOLEAN = true
  )
  AND EXISTS (
    SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_account_list_all')
    ) x
    WHERE x ->> 'code' = (SELECT value FROM _lf_values WHERE key = 'inactive_code')
      AND (x ->> 'is_active')::BOOLEAN = false
  )
  AND EXISTS (
    SELECT 1 FROM jsonb_array_elements(
      (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_account_list')
    ) x
    WHERE x ->> 'code' = '1100' AND x ->> 'account_type' = 'ASSET'
      AND x ->> 'normal_balance' = 'DEBIT' AND (x ->> 'is_system')::BOOLEAN
  )
);

SELECT pg_temp.catat(
  27,
  'OWNER journal_get(e1): ringkasan + 2 baris (kode/nama/debit/kredit/memo), status dibalik',
  'ok=true; lines=2; kas=true; penjualan=true; memo benar; is_reversed=true; reversal_id benar',
  format('ok=%s; lines=%s; kas=%s; penjualan=%s; memo=%s; no_memo2=%s; is_reversed=%s; rev_id=%s; rev_num=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_jget_e1'),
    (SELECT jsonb_array_length(value::JSONB #> '{data,lines}') FROM _lf_values WHERE key = 'owner_jget_e1'),
    (SELECT value::JSONB #>> '{data,lines,0,account_code}' FROM _lf_values WHERE key = 'owner_jget_e1'),
    (SELECT value::JSONB #>> '{data,lines,1,account_code}' FROM _lf_values WHERE key = 'owner_jget_e1'),
    (SELECT value::JSONB #>> '{data,lines,0,memo}' FROM _lf_values WHERE key = 'owner_jget_e1'),
    NOT ((SELECT value::JSONB #> '{data,lines,1}' FROM _lf_values WHERE key = 'owner_jget_e1') ? 'memo'),
    (SELECT value::JSONB #>> '{data,is_reversed}' FROM _lf_values WHERE key = 'owner_jget_e1'),
    (SELECT value::JSONB #>> '{data,reversal_entry_id}' FROM _lf_values WHERE key = 'owner_jget_e1')
      = (SELECT value FROM _lf_values WHERE key = 'rev_id'),
    (SELECT value::JSONB #>> '{data,reversal_journal_number}' FROM _lf_values WHERE key = 'owner_jget_e1')
      = (SELECT value FROM _lf_values WHERE key = 'rev_num')),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_jget_e1') = 'true'
  AND (SELECT value::JSONB #>> '{data,entry_id}' FROM _lf_values WHERE key = 'owner_jget_e1')
    = (SELECT value FROM _lf_values WHERE key = 'e1_id')
  AND (SELECT value::JSONB #>> '{data,journal_number}' FROM _lf_values WHERE key = 'owner_jget_e1')
    = (SELECT value FROM _lf_values WHERE key = 'e1_num')
  AND (SELECT value::JSONB #>> '{data,entry_date}' FROM _lf_values WHERE key = 'owner_jget_e1')
    = (SELECT value FROM _lf_values WHERE key = 'd5')
  AND (SELECT value::JSONB #>> '{data,source_type}' FROM _lf_values WHERE key = 'owner_jget_e1') = 'MANUAL'
  AND (SELECT value::JSONB #>> '{data,source_event}' FROM _lf_values WHERE key = 'owner_jget_e1') = 'POST'
  AND (SELECT (value::JSONB #>> '{data,total}')::BIGINT FROM _lf_values WHERE key = 'owner_jget_e1') = 50000
  AND (SELECT value::JSONB #>> '{data,line_count}' FROM _lf_values WHERE key = 'owner_jget_e1') = '2'
  AND (SELECT jsonb_array_length(value::JSONB #> '{data,lines}') FROM _lf_values WHERE key = 'owner_jget_e1') = 2
  AND (SELECT value::JSONB #>> '{data,lines,0,line_no}' FROM _lf_values WHERE key = 'owner_jget_e1') = '1'
  AND (SELECT value::JSONB #>> '{data,lines,0,account_code}' FROM _lf_values WHERE key = 'owner_jget_e1') = '1100'
  AND (SELECT value::JSONB #>> '{data,lines,0,account_name}' FROM _lf_values WHERE key = 'owner_jget_e1') = 'Kas Laci'
  AND (SELECT (value::JSONB #>> '{data,lines,0,debit}')::BIGINT FROM _lf_values WHERE key = 'owner_jget_e1') = 50000
  AND (SELECT (value::JSONB #>> '{data,lines,0,credit}')::BIGINT FROM _lf_values WHERE key = 'owner_jget_e1') = 0
  AND (SELECT value::JSONB #>> '{data,lines,0,memo}' FROM _lf_values WHERE key = 'owner_jget_e1') = 'kas masuk'
  AND (SELECT value::JSONB #>> '{data,lines,1,line_no}' FROM _lf_values WHERE key = 'owner_jget_e1') = '2'
  AND (SELECT value::JSONB #>> '{data,lines,1,account_code}' FROM _lf_values WHERE key = 'owner_jget_e1') = '4100'
  AND (SELECT value::JSONB #>> '{data,lines,1,account_name}' FROM _lf_values WHERE key = 'owner_jget_e1') = 'Penjualan'
  AND (SELECT (value::JSONB #>> '{data,lines,1,debit}')::BIGINT FROM _lf_values WHERE key = 'owner_jget_e1') = 0
  AND (SELECT (value::JSONB #>> '{data,lines,1,credit}')::BIGINT FROM _lf_values WHERE key = 'owner_jget_e1') = 50000
  AND NOT ((SELECT value::JSONB #> '{data,lines,1}' FROM _lf_values WHERE key = 'owner_jget_e1') ? 'memo')
  AND (SELECT value::JSONB #>> '{data,is_reversed}' FROM _lf_values WHERE key = 'owner_jget_e1') = 'true'
  AND (SELECT value::JSONB #>> '{data,is_reversal}' FROM _lf_values WHERE key = 'owner_jget_e1') = 'false'
  AND (SELECT value::JSONB #>> '{data,reversal_entry_id}' FROM _lf_values WHERE key = 'owner_jget_e1')
    = (SELECT value FROM _lf_values WHERE key = 'rev_id')
  AND (SELECT value::JSONB #>> '{data,reversal_journal_number}' FROM _lf_values WHERE key = 'owner_jget_e1')
    = (SELECT value FROM _lf_values WHERE key = 'rev_num')
);

SELECT pg_temp.catat(
  28,
  'OWNER journal_get(pembalik): is_reversal, reverses_entry_id benar, baris cermin',
  'ok=true; is_reversal=true; reverses=e1; is_reversed=false; lines=2; mirror=true',
  format('ok=%s; is_reversal=%s; reverses_sama=%s; is_reversed=%s; lines=%s; mirror=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_jget_rev'),
    (SELECT value::JSONB #>> '{data,is_reversal}' FROM _lf_values WHERE key = 'owner_jget_rev'),
    (SELECT value::JSONB #>> '{data,reverses_entry_id}' FROM _lf_values WHERE key = 'owner_jget_rev')
      = (SELECT value FROM _lf_values WHERE key = 'e1_id'),
    (SELECT value::JSONB #>> '{data,is_reversed}' FROM _lf_values WHERE key = 'owner_jget_rev'),
    (SELECT jsonb_array_length(value::JSONB #> '{data,lines}') FROM _lf_values WHERE key = 'owner_jget_rev'),
    (SELECT value::JSONB #> '{data,lines}' FROM _lf_values WHERE key = 'owner_jget_rev')
      @> '[{"account_code":"1100","debit":0,"credit":50000,"memo":"kas masuk"},{"account_code":"4100","debit":50000,"credit":0}]'::JSONB),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_jget_rev') = 'true'
  AND (SELECT value::JSONB #>> '{data,entry_id}' FROM _lf_values WHERE key = 'owner_jget_rev')
    = (SELECT value FROM _lf_values WHERE key = 'rev_id')
  AND (SELECT value::JSONB #>> '{data,source_type}' FROM _lf_values WHERE key = 'owner_jget_rev') = 'REVERSAL'
  AND (SELECT value::JSONB #>> '{data,is_reversal}' FROM _lf_values WHERE key = 'owner_jget_rev') = 'true'
  AND (SELECT value::JSONB #>> '{data,is_reversed}' FROM _lf_values WHERE key = 'owner_jget_rev') = 'false'
  AND (SELECT value::JSONB #>> '{data,reverses_entry_id}' FROM _lf_values WHERE key = 'owner_jget_rev')
    = (SELECT value FROM _lf_values WHERE key = 'e1_id')
  AND (SELECT value::JSONB #>> '{data,reversed_entry_id}' FROM _lf_values WHERE key = 'owner_jget_rev')
    = (SELECT value FROM _lf_values WHERE key = 'e1_id')
  AND (SELECT value::JSONB #>> '{data,reverses_journal_number}' FROM _lf_values WHERE key = 'owner_jget_rev')
    = (SELECT value FROM _lf_values WHERE key = 'e1_num')
  AND (SELECT value::JSONB #>> '{data,description}' FROM _lf_values WHERE key = 'owner_jget_rev')
    LIKE '%Koreksi uji 9a-1%'
  AND (SELECT (value::JSONB #>> '{data,total}')::BIGINT FROM _lf_values WHERE key = 'owner_jget_rev') = 50000
  AND (SELECT jsonb_array_length(value::JSONB #> '{data,lines}') FROM _lf_values WHERE key = 'owner_jget_rev') = 2
  AND (SELECT value::JSONB #> '{data,lines}' FROM _lf_values WHERE key = 'owner_jget_rev')
    @> '[{"account_code":"1100","debit":0,"credit":50000,"memo":"kas masuk"},{"account_code":"4100","debit":50000,"credit":0}]'::JSONB
);

SELECT pg_temp.catat(
  29,
  'ADMIN menghasilkan data sama dengan OWNER pada kelima RPC baca',
  'account_list=true; journal_get=true; journal_list=true; account_ledger=true; trial_balance=true; semua_ok=true',
  format('account_list=%s; journal_get=%s; journal_list=%s; account_ledger=%s; trial_balance=%s; semua_ok=%s',
    (SELECT value::JSONB FROM _lf_values WHERE key = 'admin_account_list')
      = (SELECT value::JSONB FROM _lf_values WHERE key = 'owner_account_list'),
    (SELECT value::JSONB FROM _lf_values WHERE key = 'admin_jget_e1')
      = (SELECT value::JSONB FROM _lf_values WHERE key = 'owner_jget_e1'),
    (SELECT value::JSONB FROM _lf_values WHERE key = 'admin_jlist_custom')
      = (SELECT value::JSONB FROM _lf_values WHERE key = 'owner_jlist_custom'),
    (SELECT value::JSONB FROM _lf_values WHERE key = 'admin_ledger_test')
      = (SELECT value::JSONB FROM _lf_values WHERE key = 'owner_ledger_test'),
    (SELECT value::JSONB FROM _lf_values WHERE key = 'admin_trial')
      = (SELECT value::JSONB FROM _lf_values WHERE key = 'owner_trial'),
    (SELECT count(*)::INT FROM _lf_values
     WHERE key IN ('admin_account_list','admin_jget_e1','admin_jlist_custom',
                   'admin_ledger_test','admin_trial')
       AND (value::JSONB ->> 'ok') = 'true')),
  (SELECT value::JSONB FROM _lf_values WHERE key = 'admin_account_list')
    = (SELECT value::JSONB FROM _lf_values WHERE key = 'owner_account_list')
  AND (SELECT value::JSONB FROM _lf_values WHERE key = 'admin_jget_e1')
    = (SELECT value::JSONB FROM _lf_values WHERE key = 'owner_jget_e1')
  AND (SELECT value::JSONB FROM _lf_values WHERE key = 'admin_jlist_custom')
    = (SELECT value::JSONB FROM _lf_values WHERE key = 'owner_jlist_custom')
  AND (SELECT value::JSONB FROM _lf_values WHERE key = 'admin_ledger_test')
    = (SELECT value::JSONB FROM _lf_values WHERE key = 'owner_ledger_test')
  AND (SELECT value::JSONB FROM _lf_values WHERE key = 'admin_trial')
    = (SELECT value::JSONB FROM _lf_values WHERE key = 'owner_trial')
  AND (SELECT count(*)::INT FROM _lf_values
       WHERE key IN ('admin_account_list','admin_jget_e1','admin_jlist_custom',
                     'admin_ledger_test','admin_trial')
         AND (value::JSONB ->> 'ok') = 'true') = 5
);

SELECT pg_temp.catat(
  30,
  'KASIR ditolak AUTH2 dengan pesan tepat pada kelima RPC baca',
  '5 dari 5: ok=false; code=AUTH2; pesan tepat',
  format('%s dari 5: %s',
    (SELECT count(*)::INT FROM _lf_values
     WHERE key IN ('cash_account_list','cash_journal_list','cash_journal_get',
                   'cash_account_ledger','cash_trial_balance')
       AND value::JSONB ->> 'ok' = 'false'
       AND COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}') = 'AUTH2'
       AND value::JSONB ->> 'message' = 'Hanya OWNER atau ADMIN yang boleh membaca data keuangan ini.'
       AND value::JSONB #>> '{error,message}' = 'Hanya OWNER atau ADMIN yang boleh membaca data keuangan ini.'),
    (SELECT string_agg(key || '=' || COALESCE(
         value::JSONB ->> 'code', value::JSONB #>> '{error,code}', '?'
       ) || ':' || COALESCE(value::JSONB ->> 'message', ''), ' | ' ORDER BY key)
     FROM _lf_values
     WHERE key IN ('cash_account_list','cash_journal_list','cash_journal_get',
                   'cash_account_ledger','cash_trial_balance'))),
  (SELECT count(*)::INT FROM _lf_values
   WHERE key IN ('cash_account_list','cash_journal_list','cash_journal_get',
                 'cash_account_ledger','cash_trial_balance')
     AND value::JSONB ->> 'ok' = 'false'
     AND COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}') = 'AUTH2'
     AND value::JSONB ->> 'message' = 'Hanya OWNER atau ADMIN yang boleh membaca data keuangan ini.'
     AND value::JSONB #>> '{error,message}' = 'Hanya OWNER atau ADMIN yang boleh membaca data keuangan ini.') = 5
);

SELECT pg_temp.catat(
  31,
  'OWNER journal_list: filter akun+source_type, urut tanggal lalu nomor menurun, total benar',
  'ok=true; total=3; items=3; urut=d1,d2,d5; total_item=10000,25000,100000; sumber=MANUAL',
  format('ok=%s; total=%s; items=%s; tanggal=%s,%s,%s; total_item=%s,%s,%s; sumber=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_jlist_custom'),
    (SELECT value::JSONB #>> '{data,total}' FROM _lf_values WHERE key = 'owner_jlist_custom'),
    (SELECT jsonb_array_length(value::JSONB #> '{data,items}') FROM _lf_values WHERE key = 'owner_jlist_custom'),
    (SELECT value::JSONB #>> '{data,items,0,entry_date}' FROM _lf_values WHERE key = 'owner_jlist_custom'),
    (SELECT value::JSONB #>> '{data,items,1,entry_date}' FROM _lf_values WHERE key = 'owner_jlist_custom'),
    (SELECT value::JSONB #>> '{data,items,2,entry_date}' FROM _lf_values WHERE key = 'owner_jlist_custom'),
    (SELECT value::JSONB #>> '{data,items,0,total}' FROM _lf_values WHERE key = 'owner_jlist_custom'),
    (SELECT value::JSONB #>> '{data,items,1,total}' FROM _lf_values WHERE key = 'owner_jlist_custom'),
    (SELECT value::JSONB #>> '{data,items,2,total}' FROM _lf_values WHERE key = 'owner_jlist_custom'),
    (SELECT value::JSONB #>> '{data,items,0,source_type}' FROM _lf_values WHERE key = 'owner_jlist_custom')),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_jlist_custom') = 'true'
  AND (SELECT (value::JSONB #>> '{data,total}')::INT FROM _lf_values WHERE key = 'owner_jlist_custom') = 3
  AND (SELECT jsonb_array_length(value::JSONB #> '{data,items}') FROM _lf_values WHERE key = 'owner_jlist_custom') = 3
  AND (SELECT value::JSONB #>> '{data,items,0,entry_date}' FROM _lf_values WHERE key = 'owner_jlist_custom')
    = (SELECT value FROM _lf_values WHERE key = 'd1')
  AND (SELECT value::JSONB #>> '{data,items,1,entry_date}' FROM _lf_values WHERE key = 'owner_jlist_custom')
    = (SELECT value FROM _lf_values WHERE key = 'd2')
  AND (SELECT value::JSONB #>> '{data,items,2,entry_date}' FROM _lf_values WHERE key = 'owner_jlist_custom')
    = (SELECT value FROM _lf_values WHERE key = 'd5')
  AND (SELECT value::JSONB #>> '{data,items,0,entry_id}' FROM _lf_values WHERE key = 'owner_jlist_custom')
    = (SELECT value FROM _lf_values WHERE key = 'l3_id')
  AND (SELECT value::JSONB #>> '{data,items,1,entry_id}' FROM _lf_values WHERE key = 'owner_jlist_custom')
    = (SELECT value FROM _lf_values WHERE key = 'l2_id')
  AND (SELECT value::JSONB #>> '{data,items,2,entry_id}' FROM _lf_values WHERE key = 'owner_jlist_custom')
    = (SELECT value FROM _lf_values WHERE key = 'l1_id')
  AND (SELECT (value::JSONB #>> '{data,items,0,total}')::BIGINT FROM _lf_values WHERE key = 'owner_jlist_custom') = 10000
  AND (SELECT (value::JSONB #>> '{data,items,1,total}')::BIGINT FROM _lf_values WHERE key = 'owner_jlist_custom') = 25000
  AND (SELECT (value::JSONB #>> '{data,items,2,total}')::BIGINT FROM _lf_values WHERE key = 'owner_jlist_custom') = 100000
  AND (SELECT value::JSONB #>> '{data,items,0,source_type}' FROM _lf_values WHERE key = 'owner_jlist_custom') = 'MANUAL'
  AND (SELECT value::JSONB #>> '{data,items,1,source_type}' FROM _lf_values WHERE key = 'owner_jlist_custom') = 'MANUAL'
  AND (SELECT value::JSONB #>> '{data,items,2,source_type}' FROM _lf_values WHERE key = 'owner_jlist_custom') = 'MANUAL'
  AND (SELECT jsonb_array_length(value::JSONB #> '{data,items}') FROM _lf_values WHERE key = 'owner_jlist_custom')
      - (SELECT count(*)::INT FROM jsonb_array_elements(
          (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_jlist_custom')
        ) x
        WHERE (x ->> 'is_reversed')::BOOLEAN = false
          AND (x ->> 'is_reversal')::BOOLEAN = false) = 0
);

SELECT pg_temp.catat(
  32,
  'OWNER journal_list: filter tanggal inklusif d3..d1 mengecualikan d5',
  'ok=true; total=2; items=2; ids=l3,l2',
  format('ok=%s; total=%s; items=%s; id0=%s; id1=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_jlist_date'),
    (SELECT value::JSONB #>> '{data,total}' FROM _lf_values WHERE key = 'owner_jlist_date'),
    (SELECT jsonb_array_length(value::JSONB #> '{data,items}') FROM _lf_values WHERE key = 'owner_jlist_date'),
    (SELECT value::JSONB #>> '{data,items,0,entry_id}' FROM _lf_values WHERE key = 'owner_jlist_date')
      = (SELECT value FROM _lf_values WHERE key = 'l3_id'),
    (SELECT value::JSONB #>> '{data,items,1,entry_id}' FROM _lf_values WHERE key = 'owner_jlist_date')
      = (SELECT value FROM _lf_values WHERE key = 'l2_id')),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_jlist_date') = 'true'
  AND (SELECT (value::JSONB #>> '{data,total}')::INT FROM _lf_values WHERE key = 'owner_jlist_date') = 2
  AND (SELECT jsonb_array_length(value::JSONB #> '{data,items}') FROM _lf_values WHERE key = 'owner_jlist_date') = 2
  AND (SELECT value::JSONB #>> '{data,items,0,entry_id}' FROM _lf_values WHERE key = 'owner_jlist_date')
    = (SELECT value FROM _lf_values WHERE key = 'l3_id')
  AND (SELECT value::JSONB #>> '{data,items,1,entry_id}' FROM _lf_values WHERE key = 'owner_jlist_date')
    = (SELECT value FROM _lf_values WHERE key = 'l2_id')
);

SELECT pg_temp.catat(
  33,
  'OWNER journal_list: limit=1 offset=1 mengembalikan baris kedua, total tetap 3',
  'ok=true; total=3; items=1; id=l2; tanggal=d2; total_item=25000',
  format('ok=%s; total=%s; items=%s; id_sama=%s; tanggal=%s; total_item=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_jlist_limit'),
    (SELECT value::JSONB #>> '{data,total}' FROM _lf_values WHERE key = 'owner_jlist_limit'),
    (SELECT jsonb_array_length(value::JSONB #> '{data,items}') FROM _lf_values WHERE key = 'owner_jlist_limit'),
    (SELECT value::JSONB #>> '{data,items,0,entry_id}' FROM _lf_values WHERE key = 'owner_jlist_limit')
      = (SELECT value FROM _lf_values WHERE key = 'l2_id'),
    (SELECT value::JSONB #>> '{data,items,0,entry_date}' FROM _lf_values WHERE key = 'owner_jlist_limit'),
    (SELECT value::JSONB #>> '{data,items,0,total}' FROM _lf_values WHERE key = 'owner_jlist_limit')),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_jlist_limit') = 'true'
  AND (SELECT (value::JSONB #>> '{data,total}')::INT FROM _lf_values WHERE key = 'owner_jlist_limit') = 3
  AND (SELECT (value::JSONB #>> '{data,limit}')::INT FROM _lf_values WHERE key = 'owner_jlist_limit') = 1
  AND (SELECT (value::JSONB #>> '{data,offset}')::INT FROM _lf_values WHERE key = 'owner_jlist_limit') = 1
  AND (SELECT jsonb_array_length(value::JSONB #> '{data,items}') FROM _lf_values WHERE key = 'owner_jlist_limit') = 1
  AND (SELECT value::JSONB #>> '{data,items,0,entry_id}' FROM _lf_values WHERE key = 'owner_jlist_limit')
    = (SELECT value FROM _lf_values WHERE key = 'l2_id')
  AND (SELECT value::JSONB #>> '{data,items,0,entry_date}' FROM _lf_values WHERE key = 'owner_jlist_limit')
    = (SELECT value FROM _lf_values WHERE key = 'd2')
  AND (SELECT (value::JSONB #>> '{data,items,0,total}')::BIGINT FROM _lf_values WHERE key = 'owner_jlist_limit') = 25000
);

SELECT pg_temp.catat(
  34,
  'OWNER journal_list: filter source_type REVERSAL menampilkan jurnal pembalik',
  'ok=true; total=1; id=rev; is_reversal=true; total_item=50000',
  format('ok=%s; total=%s; id_sama=%s; is_reversal=%s; total_item=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_jlist_rev'),
    (SELECT value::JSONB #>> '{data,total}' FROM _lf_values WHERE key = 'owner_jlist_rev'),
    (SELECT value::JSONB #>> '{data,items,0,entry_id}' FROM _lf_values WHERE key = 'owner_jlist_rev')
      = (SELECT value FROM _lf_values WHERE key = 'rev_id'),
    (SELECT value::JSONB #>> '{data,items,0,is_reversal}' FROM _lf_values WHERE key = 'owner_jlist_rev'),
    (SELECT value::JSONB #>> '{data,items,0,total}' FROM _lf_values WHERE key = 'owner_jlist_rev')),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_jlist_rev') = 'true'
  AND (SELECT (value::JSONB #>> '{data,total}')::INT FROM _lf_values WHERE key = 'owner_jlist_rev') = 1
  AND (SELECT value::JSONB #>> '{data,items,0,entry_id}' FROM _lf_values WHERE key = 'owner_jlist_rev')
    = (SELECT value FROM _lf_values WHERE key = 'rev_id')
  AND (SELECT value::JSONB #>> '{data,items,0,source_type}' FROM _lf_values WHERE key = 'owner_jlist_rev') = 'REVERSAL'
  AND (SELECT value::JSONB #>> '{data,items,0,is_reversal}' FROM _lf_values WHERE key = 'owner_jlist_rev') = 'true'
  AND (SELECT (value::JSONB #>> '{data,items,0,total}')::BIGINT FROM _lf_values WHERE key = 'owner_jlist_rev') = 50000
);

SELECT pg_temp.catat(
  35,
  'Batasan parameter MD02: journal_list limit di luar 1-200, offset negatif, rentang salah; account_ledger limit salah',
  '5 dari 5 berkode MD02',
  format('%s dari 5: %s',
    (SELECT count(*)::INT FROM _lf_values
     WHERE key IN ('owner_jlist_badlim0','owner_jlist_badlim201','owner_jlist_badoff',
                   'owner_jlist_badrange','owner_ledger_badlim')
       AND value::JSONB ->> 'ok' = 'false'
       AND COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}') = 'MD02'),
    (SELECT string_agg(key || '=' || COALESCE(
         value::JSONB ->> 'code', value::JSONB #>> '{error,code}', '?'
       ), ',' ORDER BY key)
     FROM _lf_values
     WHERE key IN ('owner_jlist_badlim0','owner_jlist_badlim201','owner_jlist_badoff',
                   'owner_jlist_badrange','owner_ledger_badlim'))),
  (SELECT count(*)::INT FROM _lf_values
   WHERE key IN ('owner_jlist_badlim0','owner_jlist_badlim201','owner_jlist_badoff',
                 'owner_jlist_badrange','owner_ledger_badlim')
     AND value::JSONB ->> 'ok' = 'false'
     AND COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}') = 'MD02') = 5
);

SELECT pg_temp.catat(
  36,
  'account_ledger akun DEBIT: saldo awal lintas tanggal, running balance, saldo akhir benar',
  'ok=true; opening=100000; closing=85000; total=2; period_debit=10000; period_credit=25000; running=75000,85000',
  format('ok=%s; opening=%s; closing=%s; total=%s; period_debit=%s; period_credit=%s; running=%s,%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_ledger_test'),
    (SELECT value::JSONB #>> '{data,opening_balance}' FROM _lf_values WHERE key = 'owner_ledger_test'),
    (SELECT value::JSONB #>> '{data,closing_balance}' FROM _lf_values WHERE key = 'owner_ledger_test'),
    (SELECT value::JSONB #>> '{data,total}' FROM _lf_values WHERE key = 'owner_ledger_test'),
    (SELECT value::JSONB #>> '{data,period_debit}' FROM _lf_values WHERE key = 'owner_ledger_test'),
    (SELECT value::JSONB #>> '{data,period_credit}' FROM _lf_values WHERE key = 'owner_ledger_test'),
    (SELECT value::JSONB #>> '{data,items,0,running_balance}' FROM _lf_values WHERE key = 'owner_ledger_test'),
    (SELECT value::JSONB #>> '{data,items,1,running_balance}' FROM _lf_values WHERE key = 'owner_ledger_test')),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_ledger_test') = 'true'
  AND (SELECT value::JSONB #>> '{data,account_code}' FROM _lf_values WHERE key = 'owner_ledger_test')
    = (SELECT value FROM _lf_values WHERE key = 'test_code')
  AND (SELECT value::JSONB #>> '{data,normal_balance}' FROM _lf_values WHERE key = 'owner_ledger_test') = 'DEBIT'
  AND (SELECT (value::JSONB #>> '{data,opening_balance}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_test') = 100000
  AND (SELECT (value::JSONB #>> '{data,closing_balance}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_test') = 85000
  AND (SELECT (value::JSONB #>> '{data,total}')::INT FROM _lf_values WHERE key = 'owner_ledger_test') = 2
  AND (SELECT (value::JSONB #>> '{data,period_debit}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_test') = 10000
  AND (SELECT (value::JSONB #>> '{data,period_credit}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_test') = 25000
  AND (SELECT jsonb_array_length(value::JSONB #> '{data,items}') FROM _lf_values WHERE key = 'owner_ledger_test') = 2
  AND (SELECT value::JSONB #>> '{data,items,0,entry_date}' FROM _lf_values WHERE key = 'owner_ledger_test')
    = (SELECT value FROM _lf_values WHERE key = 'd2')
  AND (SELECT (value::JSONB #>> '{data,items,0,debit}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_test') = 0
  AND (SELECT (value::JSONB #>> '{data,items,0,credit}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_test') = 25000
  AND (SELECT (value::JSONB #>> '{data,items,0,running_balance}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_test') = 75000
  AND (SELECT value::JSONB #>> '{data,items,1,entry_date}' FROM _lf_values WHERE key = 'owner_ledger_test')
    = (SELECT value FROM _lf_values WHERE key = 'd1')
  AND (SELECT (value::JSONB #>> '{data,items,1,debit}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_test') = 10000
  AND (SELECT (value::JSONB #>> '{data,items,1,credit}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_test') = 0
  AND (SELECT (value::JSONB #>> '{data,items,1,running_balance}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_test') = 85000
);

SELECT pg_temp.catat(
  37,
  'account_ledger akun CREDIT: saldo berjalan mengikuti normal_balance CREDIT',
  'ok=true; opening=100000; closing=85000; period_debit=25000; period_credit=10000; running=75000,85000',
  format('ok=%s; normal=%s; opening=%s; closing=%s; period_debit=%s; period_credit=%s; running=%s,%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_ledger_rev'),
    (SELECT value::JSONB #>> '{data,normal_balance}' FROM _lf_values WHERE key = 'owner_ledger_rev'),
    (SELECT value::JSONB #>> '{data,opening_balance}' FROM _lf_values WHERE key = 'owner_ledger_rev'),
    (SELECT value::JSONB #>> '{data,closing_balance}' FROM _lf_values WHERE key = 'owner_ledger_rev'),
    (SELECT value::JSONB #>> '{data,period_debit}' FROM _lf_values WHERE key = 'owner_ledger_rev'),
    (SELECT value::JSONB #>> '{data,period_credit}' FROM _lf_values WHERE key = 'owner_ledger_rev'),
    (SELECT value::JSONB #>> '{data,items,0,running_balance}' FROM _lf_values WHERE key = 'owner_ledger_rev'),
    (SELECT value::JSONB #>> '{data,items,1,running_balance}' FROM _lf_values WHERE key = 'owner_ledger_rev')),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_ledger_rev') = 'true'
  AND (SELECT value::JSONB #>> '{data,account_code}' FROM _lf_values WHERE key = 'owner_ledger_rev')
    = (SELECT value FROM _lf_values WHERE key = 'rev_code')
  AND (SELECT value::JSONB #>> '{data,normal_balance}' FROM _lf_values WHERE key = 'owner_ledger_rev') = 'CREDIT'
  AND (SELECT (value::JSONB #>> '{data,opening_balance}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_rev') = 100000
  AND (SELECT (value::JSONB #>> '{data,closing_balance}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_rev') = 85000
  AND (SELECT (value::JSONB #>> '{data,total}')::INT FROM _lf_values WHERE key = 'owner_ledger_rev') = 2
  AND (SELECT (value::JSONB #>> '{data,period_debit}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_rev') = 25000
  AND (SELECT (value::JSONB #>> '{data,period_credit}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_rev') = 10000
  AND (SELECT value::JSONB #>> '{data,items,0,entry_date}' FROM _lf_values WHERE key = 'owner_ledger_rev')
    = (SELECT value FROM _lf_values WHERE key = 'd2')
  AND (SELECT (value::JSONB #>> '{data,items,0,debit}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_rev') = 25000
  AND (SELECT (value::JSONB #>> '{data,items,0,credit}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_rev') = 0
  AND (SELECT (value::JSONB #>> '{data,items,0,running_balance}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_rev') = 75000
  AND (SELECT value::JSONB #>> '{data,items,1,entry_date}' FROM _lf_values WHERE key = 'owner_ledger_rev')
    = (SELECT value FROM _lf_values WHERE key = 'd1')
  AND (SELECT (value::JSONB #>> '{data,items,1,debit}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_rev') = 0
  AND (SELECT (value::JSONB #>> '{data,items,1,credit}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_rev') = 10000
  AND (SELECT (value::JSONB #>> '{data,items,1,running_balance}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_rev') = 85000
);

SELECT pg_temp.catat(
  38,
  'account_ledger limit/offset: halaman 2 tetap membawa running balance dan closing utuh',
  'ok=true; total=2; items=1; tanggal=d1; running=85000; closing=85000; opening=100000',
  format('ok=%s; total=%s; items=%s; tanggal=%s; running=%s; closing=%s; opening=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_ledger_page'),
    (SELECT value::JSONB #>> '{data,total}' FROM _lf_values WHERE key = 'owner_ledger_page'),
    (SELECT jsonb_array_length(value::JSONB #> '{data,items}') FROM _lf_values WHERE key = 'owner_ledger_page'),
    (SELECT value::JSONB #>> '{data,items,0,entry_date}' FROM _lf_values WHERE key = 'owner_ledger_page'),
    (SELECT value::JSONB #>> '{data,items,0,running_balance}' FROM _lf_values WHERE key = 'owner_ledger_page'),
    (SELECT value::JSONB #>> '{data,closing_balance}' FROM _lf_values WHERE key = 'owner_ledger_page'),
    (SELECT value::JSONB #>> '{data,opening_balance}' FROM _lf_values WHERE key = 'owner_ledger_page')),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_ledger_page') = 'true'
  AND (SELECT (value::JSONB #>> '{data,total}')::INT FROM _lf_values WHERE key = 'owner_ledger_page') = 2
  AND (SELECT (value::JSONB #>> '{data,limit}')::INT FROM _lf_values WHERE key = 'owner_ledger_page') = 1
  AND (SELECT (value::JSONB #>> '{data,offset}')::INT FROM _lf_values WHERE key = 'owner_ledger_page') = 1
  AND (SELECT jsonb_array_length(value::JSONB #> '{data,items}') FROM _lf_values WHERE key = 'owner_ledger_page') = 1
  AND (SELECT value::JSONB #>> '{data,items,0,entry_date}' FROM _lf_values WHERE key = 'owner_ledger_page')
    = (SELECT value FROM _lf_values WHERE key = 'd1')
  AND (SELECT (value::JSONB #>> '{data,items,0,running_balance}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_page') = 85000
  AND (SELECT (value::JSONB #>> '{data,closing_balance}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_page') = 85000
  AND (SELECT (value::JSONB #>> '{data,opening_balance}')::BIGINT FROM _lf_values WHERE key = 'owner_ledger_page') = 100000
);

SELECT pg_temp.catat(
  39,
  'account_ledger akun tidak ada -> MD03',
  'ok=false; code=MD03',
  format('ok=%s; code=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_ledger_badcode'),
    (SELECT COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}')
       FROM _lf_values WHERE key = 'owner_ledger_badcode')),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_ledger_badcode') = 'false'
  AND (SELECT COALESCE(value::JSONB ->> 'code', value::JSONB #>> '{error,code}')
       FROM _lf_values WHERE key = 'owner_ledger_badcode') = 'MD03'
);

SELECT pg_temp.catat(
  40,
  'trial_balance: balanced=true, total debit=kredit, saldo per akun sesuai normal_balance',
  'ok=true; balanced=true; total_debit=total_credit; test=85000; rev=85000; 1100=30000; 4100=10000; 2100=40000',
  format('ok=%s; balanced=%s; total_debit=%s; total_credit=%s; test=%s; rev=%s; 1100=%s; 4100=%s; 2100=%s; items=%s',
    (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_trial'),
    (SELECT value::JSONB #>> '{data,balanced}' FROM _lf_values WHERE key = 'owner_trial'),
    (SELECT value::JSONB #>> '{data,total_debit}' FROM _lf_values WHERE key = 'owner_trial'),
    (SELECT value::JSONB #>> '{data,total_credit}' FROM _lf_values WHERE key = 'owner_trial'),
    (SELECT x ->> 'balance' FROM jsonb_array_elements(
       (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_trial')
     ) x WHERE x ->> 'account_code' = (SELECT value FROM _lf_values WHERE key = 'test_code')),
    (SELECT x ->> 'balance' FROM jsonb_array_elements(
       (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_trial')
     ) x WHERE x ->> 'account_code' = (SELECT value FROM _lf_values WHERE key = 'rev_code')),
    (SELECT x ->> 'balance' FROM jsonb_array_elements(
       (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_trial')
     ) x WHERE x ->> 'account_code' = '1100'),
    (SELECT x ->> 'balance' FROM jsonb_array_elements(
       (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_trial')
     ) x WHERE x ->> 'account_code' = '4100'),
    (SELECT x ->> 'balance' FROM jsonb_array_elements(
       (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_trial')
     ) x WHERE x ->> 'account_code' = '2100'),
    (SELECT jsonb_array_length(value::JSONB #> '{data,items}') FROM _lf_values WHERE key = 'owner_trial')),
  (SELECT value::JSONB ->> 'ok' FROM _lf_values WHERE key = 'owner_trial') = 'true'
  AND (SELECT (value::JSONB #>> '{data,balanced}')::BOOLEAN FROM _lf_values WHERE key = 'owner_trial') = true
  AND (SELECT (value::JSONB #>> '{data,total_debit}')::BIGINT FROM _lf_values WHERE key = 'owner_trial')
    = (SELECT (value::JSONB #>> '{data,total_credit}')::BIGINT FROM _lf_values WHERE key = 'owner_trial')
  AND (SELECT (value::JSONB #>> '{data,total_debit}')::BIGINT FROM _lf_values WHERE key = 'owner_trial') > 0
  AND (SELECT (value::JSONB #>> '{data,total_debit}')::BIGINT FROM _lf_values WHERE key = 'owner_trial') = 285000
  AND (SELECT (x ->> 'balance')::BIGINT FROM jsonb_array_elements(
         (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_trial')
       ) x WHERE x ->> 'account_code' = (SELECT value FROM _lf_values WHERE key = 'test_code')) = 85000
  AND (SELECT (x ->> 'balance')::BIGINT FROM jsonb_array_elements(
         (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_trial')
       ) x WHERE x ->> 'account_code' = (SELECT value FROM _lf_values WHERE key = 'rev_code')) = 85000
  AND (SELECT (x ->> 'balance')::BIGINT FROM jsonb_array_elements(
         (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_trial')
       ) x WHERE x ->> 'account_code' = '1100') = 30000
  AND (SELECT (x ->> 'balance')::BIGINT FROM jsonb_array_elements(
         (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_trial')
       ) x WHERE x ->> 'account_code' = '4100') = 10000
  AND (SELECT (x ->> 'balance')::BIGINT FROM jsonb_array_elements(
         (SELECT value::JSONB #> '{data,items}' FROM _lf_values WHERE key = 'owner_trial')
       ) x WHERE x ->> 'account_code' = '2100') = 40000
);

-- ---------------------------------------------------------------------------
-- (k) Data lama utuh: jumlah tabel lama tidak berubah; delta fixture ledger
--     tepat (akun +4, jurnal +6, baris jurnal +14).
-- ---------------------------------------------------------------------------
SELECT pg_temp.catat(
  41,
  'Data lama utuh: jumlah 14 tabel lama (di luar tabel ledger) tidak berubah dari baseline',
  '0 tabel berubah',
  format('%s tabel berubah: %s',
    (SELECT count(*)::INT
     FROM unnest(ARRAY[
       'sales','sale_items','purchases','purchase_items','stock_movements',
       'receivables','cash_movements','audit_logs','profiles','products',
       'suppliers','customers','sale_returns','inventory_batches'
     ]) t
     WHERE pg_temp.lf_count(t)::TEXT IS DISTINCT FROM
       (SELECT value FROM _lf_values WHERE key = 'base_' || t)),
    COALESCE((
      SELECT string_agg(t || '=' || pg_temp.lf_count(t), ',' ORDER BY t)
      FROM unnest(ARRAY[
        'sales','sale_items','purchases','purchase_items','stock_movements',
        'receivables','cash_movements','audit_logs','profiles','products',
        'suppliers','customers','sale_returns','inventory_batches'
      ]) t
      WHERE pg_temp.lf_count(t)::TEXT IS DISTINCT FROM
        (SELECT value FROM _lf_values WHERE key = 'base_' || t)
    ), 'tidak ada')),
  (SELECT count(*)::INT
   FROM unnest(ARRAY[
     'sales','sale_items','purchases','purchase_items','stock_movements',
     'receivables','cash_movements','audit_logs','profiles','products',
     'suppliers','customers','sale_returns','inventory_batches'
   ]) t
   WHERE pg_temp.lf_count(t)::TEXT IS DISTINCT FROM
     (SELECT value FROM _lf_values WHERE key = 'base_' || t)) = 0
);

SELECT pg_temp.catat(
  42,
  'Delta fixture ledger tepat: accounts +4, journal_entries +6, journal_lines +14',
  'akun=+4; entri=+6; baris=+14',
  format('akun=%s(+4); entri=%s(+6); baris=%s(+14)',
    (SELECT value::INT FROM _lf_values WHERE key = 'base_accounts') + 4,
    (SELECT value::INT FROM _lf_values WHERE key = 'base_journal_entries') + 6,
    (SELECT value::INT FROM _lf_values WHERE key = 'base_journal_lines') + 14),
  pg_temp.lf_count('accounts')
    = (SELECT value::INT FROM _lf_values WHERE key = 'base_accounts') + 4
  AND pg_temp.lf_count('journal_entries')
    = (SELECT value::INT FROM _lf_values WHERE key = 'base_journal_entries') + 6
  AND pg_temp.lf_count('journal_lines')
    = (SELECT value::INT FROM _lf_values WHERE key = 'base_journal_lines') + 14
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
