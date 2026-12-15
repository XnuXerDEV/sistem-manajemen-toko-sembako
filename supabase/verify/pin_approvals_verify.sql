-- ============================================================================
-- supabase/verify/pin_approvals_verify.sql
-- Tahap 7a: verifikasi PIN & persetujuan (approval grants).
--
-- Jalankan seluruh file sekali sebagai postgres; semua fixture ROLLBACK.
-- PIN contoh di file ini adalah PIN uji sekali pakai di dalam transaksi yang
-- di-ROLLBACK, bukan PIN nyata. PIN/hash tidak pernah ditulis ke audit_logs
-- oleh RPC (diperiksa khusus di sini).
-- Jeda percobaan gagal diuji dengan memajukan pin_locked_until sebagai
-- postgres (UPDATE langsung oleh pemilik sesi uji) untuk mensimulasikan
-- berakhirnya jeda tanpa menunggu nyata; "dua pemakaian bersamaan" consume
-- disimulasikan berurutan dalam satu transaksi (baris dikunci FOR UPDATE oleh
-- fn_approval_consume, sehingga hanya satu yang dapat berhasil).
-- Hasil akhir: satu tabel pemeriksaan | hasil_diharapkan | hasil_aktual | lulus.
-- Jumlah baris hasil: 71 pemeriksaan bernomor + 1 RINGKASAN = 72 baris.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _verifikasi (
  urut INTEGER PRIMARY KEY,
  pemeriksaan TEXT NOT NULL,
  hasil_diharapkan TEXT NOT NULL,
  hasil_aktual TEXT,
  lulus BOOLEAN
) ON COMMIT DROP;
CREATE TEMP TABLE _pn_fixture (
  role_code TEXT PRIMARY KEY,
  user_id UUID NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE _pn_values (
  key TEXT PRIMARY KEY,
  value TEXT
) ON COMMIT DROP;

GRANT INSERT, SELECT ON _verifikasi TO authenticated;
GRANT SELECT ON _pn_fixture TO authenticated;
GRANT INSERT, SELECT, UPDATE ON _pn_values TO authenticated;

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
CREATE OR REPLACE FUNCTION pg_temp.set_claims(p_user UUID, p_amr_age_seconds INTEGER DEFAULT NULL)
RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE
  v_claims JSONB := jsonb_build_object('sub', p_user);
BEGIN
  IF p_amr_age_seconds IS NOT NULL THEN
    v_claims := v_claims || jsonb_build_object(
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'password',
        'timestamp', floor(extract(epoch FROM clock_timestamp()))::BIGINT - p_amr_age_seconds
      ))
    );
  END IF;
  PERFORM set_config('request.jwt.claims', v_claims::TEXT, true);
END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.pn_attempts(p_user UUID)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT COALESCE((SELECT pin_failed_attempts FROM public.user_credentials WHERE user_id = p_user), 0)
$$;
CREATE OR REPLACE FUNCTION pg_temp.pn_hash_prefix(p_user UUID)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT left(COALESCE((SELECT pin_hash FROM public.user_credentials WHERE user_id = p_user), ''), 4)
$$;
CREATE OR REPLACE FUNCTION pg_temp.pn_audit_count(p_action TEXT, p_entity_id TEXT DEFAULT NULL)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.audit_logs
  WHERE action = p_action AND (p_entity_id IS NULL OR entity_id = p_entity_id)
$$;
CREATE OR REPLACE FUNCTION pg_temp.pn_audit_leak(p_sample TEXT)
RETURNS INTEGER LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT count(*)::INT FROM public.audit_logs
  WHERE (COALESCE(old_values::TEXT, '') || COALESCE(new_values::TEXT, '')
      || COALESCE(reason, '') || COALESCE(metadata::TEXT, '')) LIKE '%' || p_sample || '%'
$$;
CREATE OR REPLACE FUNCTION pg_temp.consume_as(
  p_requester UUID,
  p_approval_id UUID,
  p_action TEXT,
  p_subject JSONB,
  p_amount BIGINT,
  p_ref TEXT
)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  PERFORM pg_temp.set_claims(p_requester);
  RETURN public.fn_approval_consume(p_approval_id, p_action, p_subject, p_amount, p_ref);
END;
$$;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat(INTEGER, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.catat_rpc(INTEGER, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.set_claims(UUID, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pn_attempts(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pn_hash_prefix(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pn_audit_count(TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.pn_audit_leak(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.consume_as(UUID, UUID, TEXT, JSONB, BIGINT, TEXT) TO authenticated;

-- Normalisasi TTL di dalam transaksi uji (di-ROLLBACK di akhir).
INSERT INTO public.system_settings (key, value, description)
VALUES ('approval_ttl_seconds', '120'::jsonb, 'Masa berlaku persetujuan PIN (detik, 30-600).')
ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;

-- approval_grants ada dengan RLS ENABLE dan FORCE.
SELECT pg_temp.catat(1, 'approval_grants ada dengan RLS ENABLE+FORCE',
  'rls=true; force=true', q.aktual, q.ok)
FROM (
  SELECT format('rls=%s force=%s',
    (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.approval_grants'::regclass),
    (SELECT relforcerowsecurity FROM pg_class WHERE oid = 'public.approval_grants'::regclass)) AS aktual,
    (SELECT relrowsecurity AND relforcerowsecurity FROM pg_class WHERE oid = 'public.approval_grants'::regclass) AS ok
) q;

-- CHECK pin_hash menerima bcrypt dan argon2id (definisi constraint dari katalog).
SELECT pg_temp.catat(2, 'CHECK pin_hash menerima bcrypt dan argon2id',
  'definisi memuat $2a$ $2b$ $2y$ dan $argon2id$', q.aktual, q.ok)
FROM (
  SELECT pg_get_constraintdef(oid) AS aktual,
    pg_get_constraintdef(oid) LIKE '%$2a$%'
    AND pg_get_constraintdef(oid) LIKE '%$2b$%'
    AND pg_get_constraintdef(oid) LIKE '%$2y$%'
    AND pg_get_constraintdef(oid) LIKE '%$argon2id$%' AS ok
  FROM pg_constraint
  WHERE conname = 'user_credentials_pin_hash_check'
) q;

-- TTL approval dari system_settings.
SELECT pg_temp.catat(3, 'Pengaturan approval_ttl_seconds tersedia',
  'nilai 120', (SELECT value #>> '{}' FROM public.system_settings WHERE key = 'approval_ttl_seconds'),
  (SELECT value #>> '{}' FROM public.system_settings WHERE key = 'approval_ttl_seconds') = '120');

-- Policy dan tanpa hak tulis langsung pada approval_grants.
SELECT pg_temp.catat(4, 'Policy OWNER/ADMIN dan tanpa GRANT tulis pada approval_grants',
  'policy SELECT OWNER+ADMIN; write=0', q.aktual, q.ok)
FROM (
  SELECT format('policies=%s write=%s',
    (SELECT count(*) FROM pg_policy p
      JOIN pg_class c ON c.oid = p.polrelid
      WHERE c.relname = 'approval_grants' AND p.polcmd = 'r'
        AND pg_get_expr(p.polqual, p.polrelid) ILIKE '%OWNER%'
        AND pg_get_expr(p.polqual, p.polrelid) ILIKE '%ADMIN%'),
    (SELECT count(*) FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public' AND g.table_name = 'approval_grants'
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE'))) AS aktual,
    (SELECT count(*) FROM pg_policy p
      JOIN pg_class c ON c.oid = p.polrelid
      WHERE c.relname = 'approval_grants' AND p.polcmd = 'r'
        AND pg_get_expr(p.polqual, p.polrelid) ILIKE '%OWNER%'
        AND pg_get_expr(p.polqual, p.polrelid) ILIKE '%ADMIN%') = 1
    AND NOT EXISTS (SELECT 1 FROM information_schema.role_table_grants g
      WHERE g.table_schema = 'public' AND g.table_name = 'approval_grants'
        AND g.grantee IN ('authenticated', 'anon', 'service_role')
        AND g.privilege_type IN ('INSERT', 'UPDATE', 'DELETE')) AS ok
) q;

-- Signature dan ACL lima RPC publik serta fungsi internal tanpa GRANT klien.
SELECT pg_temp.catat(5, 'Signature/ACL RPC PIN dan approval',
  '5 RPC authenticated; 3 internal tanpa authenticated', q.aktual, q.ok)
FROM (
  SELECT format('rpc=%s internal=%s',
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('pin_set', 'pin_status', 'pin_reset_for_user', 'approval_approver_list', 'approval_grant')
        AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, extensions, pg_temp']
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')),
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('fn_pin_verify', 'fn_pin_is_trivial', 'fn_approval_consume')
        AND p.prosecdef
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('anon', p.oid, 'EXECUTE'))
  ) AS aktual,
  to_regprocedure('public.pin_set(text,text)') IS NOT NULL
  AND to_regprocedure('public.pin_status()') IS NOT NULL
  AND to_regprocedure('public.pin_reset_for_user(uuid,text)') IS NOT NULL
  AND to_regprocedure('public.approval_approver_list()') IS NOT NULL
  AND to_regprocedure('public.approval_grant(uuid,text,text,jsonb,bigint,text)') IS NOT NULL
  AND to_regprocedure('public.fn_approval_consume(uuid,text,jsonb,bigint,text)') IS NOT NULL
  AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN ('pin_set', 'pin_status', 'pin_reset_for_user', 'approval_approver_list', 'approval_grant')
      AND p.prosecdef AND p.proconfig @> ARRAY['search_path=public, extensions, pg_temp']
      AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')) = 5
  AND (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN ('fn_pin_verify', 'fn_pin_is_trivial', 'fn_approval_consume')
      AND p.prosecdef
      AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')) = 3 AS ok
) q;

-- Fixture role + pengguna tambahan (admin kedua ber-PIN nanti, admin ketiga tanpa PIN, owner nonaktif ber-PIN).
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
      VALUES (v_uid, 'pnv-' || lower(v_role) || '-' || replace(gen_random_uuid()::TEXT, '-', '') || '@verify.invalid', now(), now());
      SELECT id INTO v_role_id FROM public.roles WHERE code = v_role;
      INSERT INTO public.profiles (user_id, role_id, role_code, full_name, is_active)
      VALUES (v_uid, v_role_id, v_role, 'Tahap 7a ' || v_role, true);
    ELSE
      UPDATE public.profiles SET is_active = true WHERE user_id = v_uid;
    END IF;
    INSERT INTO _pn_fixture VALUES (v_role, v_uid);
    v_uid := NULL;
  END LOOP;
END;
$fixtures$;

INSERT INTO _pn_values (key, value) VALUES
  ('prefix', 'pnv-' || replace(gen_random_uuid()::TEXT, '-', ''));

SELECT pg_temp.catat(6, 'Role fixture siap (satu OWNER, satu ADMIN, satu CASHIER)',
  '3 role fixture',
  format('roles=%s',
    (SELECT count(*) FROM _pn_fixture)),
  (SELECT count(*) FROM _pn_fixture) = 3);

SET LOCAL ROLE authenticated;

-- Normalisasi kredensial fixture di dalam transaksi uji: database lama mungkin
-- sudah berisi PIN untuk pengguna yang sama (hanya boleh ada satu OWNER dan
-- satu ADMIN), jadi PIN fixture dikosongkan dulu agar alur pin_set teruji dari
-- keadaan tanpa PIN. Di-ROLLBACK di akhir sehingga keadaan asli pulih.
RESET ROLE;
UPDATE public.user_credentials
SET pin_hash = NULL, pin_failed_attempts = 0, pin_locked_until = NULL, pin_updated_at = NULL
WHERE user_id IN (SELECT user_id FROM _pn_fixture);
SET LOCAL ROLE authenticated;

-- pin_set pertama kali wajib login password terbaru (300 detik, pola Force Takeover).
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
SELECT pg_temp.catat_rpc(7, 'PIN pertama tanpa login password terbaru -> AUTH3', '{ok:false, AUTH3}',
  public.pin_set('102938', NULL), 'AUTH3');
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'), 3600);
SELECT pg_temp.catat_rpc(8, 'PIN pertama dengan login password basi -> AUTH3', '{ok:false, AUTH3}',
  public.pin_set('102938', NULL), 'AUTH3');
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'), 0);
WITH r AS (SELECT public.pin_set('102938', NULL) AS j)
SELECT pg_temp.catat(9, 'PIN pertama kasir dengan login terbaru tersimpan',
  'ok=true; has_pin=true; hash bcrypt bukan PIN',
  format('ok=%s has=%s prefix=%s',
    r.j ->> 'ok', r.j #>> '{data,has_pin}',
    pg_temp.pn_hash_prefix((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'))),
  r.j ->> 'ok' = 'true'
  AND r.j #>> '{data,has_pin}' = 'true'
  AND pg_temp.pn_hash_prefix((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER')) IN ('$2a$', '$2b$', '$2y$'))
FROM r;

WITH r AS (SELECT public.approval_approver_list() AS j)
SELECT pg_temp.catat(10, 'Daftar approver kosong sebelum OWNER/ADMIN ber-PIN',
  'items kosong',
  format('n=%s', jsonb_array_length(r.j #> '{data,items}')),
  jsonb_array_length(r.j #> '{data,items}') = 0)
FROM r;

WITH r AS (
  SELECT public.approval_grant(
    (SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'), '864209',
    'DISCOUNT', jsonb_build_object('doc', 'x'), 1, NULL) AS j
)
SELECT pg_temp.catat(11, 'Grant ke approver tanpa PIN ditolak pesan umum',
  'MD02; pesan Persetujuan gagal.',
  format('code=%s msg=%s', r.j #>> '{error,code}', r.j #>> '{error,message}'),
  r.j #>> '{error,code}' = 'MD02' AND r.j #>> '{error,message}' = 'Persetujuan gagal.')
FROM r;

SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'));
SELECT pg_temp.catat_rpc(12, 'PIN pertama admin tanpa login terbaru -> AUTH3', '{ok:false, AUTH3}',
  public.pin_set('864209', NULL), 'AUTH3');
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'), 0);
SELECT public.pin_set('864209', NULL) AS admin_pin_ok;

SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'), 0);
SELECT public.pin_set('975310', NULL) AS owner_pin_ok;

SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'));
WITH r AS (SELECT public.pin_status() AS j)
SELECT pg_temp.catat(13, 'pin_status admin ber-PIN tidak terkunci',
  'has_pin=true locked=false remaining=0',
  format('has=%s locked=%s rem=%s upd=%s',
    r.j #>> '{data,has_pin}', r.j #>> '{data,locked}',
    r.j #>> '{data,locked_seconds_remaining}',
    r.j #>> '{data,pin_updated_at}' IS NOT NULL),
  r.j #>> '{data,has_pin}' = 'true'
  AND r.j #>> '{data,locked}' = 'false'
  AND r.j #>> '{data,locked_seconds_remaining}' = '0'
  AND r.j #>> '{data,pin_updated_at}' IS NOT NULL)
FROM r;

SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
WITH r AS (SELECT public.approval_approver_list() AS j)
SELECT pg_temp.catat(14, 'Daftar approver hanya OWNER/ADMIN aktif ber-PIN',
  'memuat admin+owner; tanpa kasir',
  format('admin=%s owner=%s kasir=%s',
    EXISTS (SELECT 1 FROM jsonb_array_elements(r.j #> '{data,items}') i WHERE i->>'user_id' = (SELECT user_id::TEXT FROM _pn_fixture WHERE role_code = 'ADMIN')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(r.j #> '{data,items}') i WHERE i->>'user_id' = (SELECT user_id::TEXT FROM _pn_fixture WHERE role_code = 'OWNER')),
    EXISTS (SELECT 1 FROM jsonb_array_elements(r.j #> '{data,items}') i WHERE i->>'user_id' = (SELECT user_id::TEXT FROM _pn_fixture WHERE role_code = 'CASHIER'))),
  EXISTS (SELECT 1 FROM jsonb_array_elements(r.j #> '{data,items}') i WHERE i->>'user_id' = (SELECT user_id::TEXT FROM _pn_fixture WHERE role_code = 'ADMIN'))
  AND EXISTS (SELECT 1 FROM jsonb_array_elements(r.j #> '{data,items}') i WHERE i->>'user_id' = (SELECT user_id::TEXT FROM _pn_fixture WHERE role_code = 'OWNER'))
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r.j #> '{data,items}') i WHERE i->>'user_id' = (SELECT user_id::TEXT FROM _pn_fixture WHERE role_code = 'CASHIER')))
FROM r;

-- Format dan PIN sepele (sebagai kasir; format diperiksa sebelum verifikasi PIN lama).
SELECT pg_temp.catat_rpc(15, 'PIN 5 digit -> MD02', '{ok:false, MD02}',
  public.pin_set('12345', '102938'), 'MD02');
SELECT pg_temp.catat_rpc(16, 'PIN 7 digit -> MD02', '{ok:false, MD02}',
  public.pin_set('1234567', '102938'), 'MD02');
WITH r AS (SELECT public.pin_set('111111', '102938') AS j)
SELECT pg_temp.catat(17, 'PIN semua digit sama -> MD02 mudah ditebak',
  'MD02; pesan mudah ditebak',
  format('code=%s msg=%s', r.j #>> '{error,code}', r.j #>> '{error,message}'),
  r.j #>> '{error,code}' = 'MD02' AND r.j #>> '{error,message}' LIKE '%mudah ditebak%')
FROM r;
SELECT pg_temp.catat_rpc(18, 'PIN urutan naik 123456 -> MD02', '{ok:false, MD02}',
  public.pin_set('123456', '102938'), 'MD02');
SELECT pg_temp.catat_rpc(19, 'PIN urutan turun 654321 -> MD02', '{ok:false, MD02}',
  public.pin_set('654321', '102938'), 'MD02');
SELECT pg_temp.catat_rpc(20, 'PIN daftar tolak statis 123123 -> MD02', '{ok:false, MD02}',
  public.pin_set('123123', '102938'), 'MD02');

-- Ganti PIN admin: salah dua kali (penghitung naik), lalu benar (terreset).
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'));
SELECT public.pin_set('864210', '000000') AS ganti_salah1;
SELECT pg_temp.catat(21, 'Ganti PIN dengan PIN lama salah menaikkan penghitung',
  'attempts=1',
  pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'))::TEXT,
  pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN')) = 1);
SELECT public.pin_set('864210', '111222') AS ganti_salah2;
SELECT public.pin_set('864210', '864209') AS ganti_benar;
SELECT pg_temp.catat(22, 'Ganti PIN dengan PIN lama benar mereset penghitung',
  'ok=true; attempts=0',
  format('attempts=%s prefix=%s',
    pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN')),
    pg_temp.pn_hash_prefix((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'))),
  pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN')) = 0
  AND pg_temp.pn_hash_prefix((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN')) IN ('$2a$', '$2b$', '$2y$'));

SELECT pg_temp.catat(23, 'Audit pin_set tidak memuat PIN lama maupun baru',
  'kebocoran=0; audit pin_set admin >=1',
  format('leak_old=%s leak_new=%s audits=%s',
    pg_temp.pn_audit_leak('864209'),
    pg_temp.pn_audit_leak('864210'),
    pg_temp.pn_audit_count('pin_set', (SELECT user_id::TEXT FROM _pn_fixture WHERE role_code = 'ADMIN'))),
  pg_temp.pn_audit_leak('864209') = 0
  AND pg_temp.pn_audit_leak('864210') = 0
  AND pg_temp.pn_audit_count('pin_set', (SELECT user_id::TEXT FROM _pn_fixture WHERE role_code = 'ADMIN')) >= 1);

-- (Admin kedua tidak dibuat: sistem hanya mengenal satu profil ADMIN aktif
-- dan satu OWNER — lihat uq_profiles_single_admin/owner di skema profiles.)

-- Grant sukses: kasir meminta DISCOUNT ke admin; admin menyetujui untuk dirinya.
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
INSERT INTO _pn_values (key, value)
SELECT 'g1', r #>> '{data,approval_id}'
FROM (SELECT public.approval_grant(
  (SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'), '864210',
  'DISCOUNT', jsonb_build_object('doc', 'x'), 5000, NULL) AS r) x;

SELECT pg_temp.catat(24, 'Grant DISCOUNT sukses untuk peminta kasir oleh admin',
  'ok=true; approver_name terisi; attempts admin tetap 0',
  format('gid=%s attempts=%s',
    (SELECT value FROM _pn_values WHERE key = 'g1'),
    pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'))),
  (SELECT value FROM _pn_values WHERE key = 'g1') IS NOT NULL
  AND pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN')) = 0);

SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'));
INSERT INTO _pn_values (key, value)
SELECT 'g2', r #>> '{data,approval_id}'
FROM (SELECT public.approval_grant(
  (SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'), '864210',
  'BELOW_COST_SALE', jsonb_build_object('sale', 's1'), NULL, NULL) AS r) x;

SELECT pg_temp.catat(25, 'Grant oleh admin untuk diri sendiri diperbolehkan',
  'approval kedua terisi',
  (SELECT value IS NOT NULL FROM _pn_values WHERE key = 'g2'),
  (SELECT value IS NOT NULL FROM _pn_values WHERE key = 'g2'));

-- Validasi approval_grant (peminta kasir).
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
SELECT pg_temp.catat_rpc(26, 'Tindakan persetujuan tak dikenal -> MD02', '{ok:false, MD02}',
  public.approval_grant((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'), '864210',
    'FOO', jsonb_build_object('doc', 'x'), 1, NULL), 'MD02');
SELECT pg_temp.catat_rpc(27, 'Subjek bukan objek JSON -> MD02', '{ok:false, MD02}',
  public.approval_grant((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'), '864210',
    'DISCOUNT', '[]'::jsonb, 1, NULL), 'MD02');
SELECT pg_temp.catat_rpc(28, 'Subjek >4 KB -> MD02', '{ok:false, MD02}',
  public.approval_grant((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'), '864210',
    'DISCOUNT', jsonb_build_object('blob', repeat('y', 4100)), 1, NULL), 'MD02');
SELECT pg_temp.catat_rpc(29, 'Nominal negatif -> MD02', '{ok:false, MD02}',
  public.approval_grant((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'), '864210',
    'DISCOUNT', jsonb_build_object('doc', 'x'), -1, NULL), 'MD02');

WITH r AS (
  SELECT public.approval_grant(
    (SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'), '102938',
    'DISCOUNT', jsonb_build_object('doc', 'x'), 1, NULL) AS j
)
SELECT pg_temp.catat(30, 'Approver kasir ditolak dengan pesan umum',
  'MD02; pesan Persetujuan gagal.',
  format('code=%s msg=%s', r.j #>> '{error,code}', r.j #>> '{error,message}'),
  r.j #>> '{error,code}' = 'MD02' AND r.j #>> '{error,message}' = 'Persetujuan gagal.')
FROM r;
-- Approver nonaktif: nonaktifkan OWNER fixture sementara di dalam transaksi ini.
RESET ROLE;
UPDATE public.profiles SET is_active = false
WHERE user_id = (SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER');
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
SELECT pg_temp.catat_rpc(31, 'Approver nonaktif ditolak pesan umum -> MD02', '{ok:false, MD02}',
  public.approval_grant((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'), '975310',
    'DISCOUNT', jsonb_build_object('doc', 'x'), 1, NULL), 'MD02');
RESET ROLE;
UPDATE public.profiles SET is_active = true
WHERE user_id = (SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER');
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
SELECT pg_temp.catat_rpc(32, 'Approver tidak ditemukan ditolak pesan umum -> MD02', '{ok:false, MD02}',
  public.approval_grant(gen_random_uuid(), '864210',
    'DISCOUNT', jsonb_build_object('doc', 'x'), 1, NULL), 'MD02');

WITH r AS (
  SELECT public.approval_grant(
    (SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'), '000000',
    'DISCOUNT', jsonb_build_object('doc', 'y'), 100, NULL) AS j
)
SELECT pg_temp.catat(33, 'PIN approver salah menaikkan penghitung dan tersimpan',
  'MD02; attempts admin=1; audit APPROVAL_DENIED ada',
  format('code=%s attempts=%s audits=%s',
    r.j #>> '{error,code}',
    pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN')),
    pg_temp.pn_audit_count('APPROVAL_DENIED', (SELECT user_id::TEXT FROM _pn_fixture WHERE role_code = 'ADMIN'))),
  r.j #>> '{error,code}' = 'MD02'
  AND pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN')) = 1
  AND pg_temp.pn_audit_count('APPROVAL_DENIED', (SELECT user_id::TEXT FROM _pn_fixture WHERE role_code = 'ADMIN')) >= 1)
FROM r;

SELECT public.approval_grant(
  (SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'), '864210',
  'DISCOUNT', jsonb_build_object('doc', 'z'), 100, NULL) AS grant_benar_reset;
SELECT pg_temp.catat(34, 'PIN benar mereset penghitung percobaan',
  'attempts admin kembali 0',
  pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'))::TEXT,
  pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN')) = 0);

-- TTL mengikuti system_settings (diubah sebagai postgres, lalu dikembalikan).
RESET ROLE;
UPDATE public.system_settings SET value = '30'::jsonb WHERE key = 'approval_ttl_seconds';
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
WITH r AS (
  SELECT public.approval_grant(
    (SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'), '864210',
    'CASH_EXPENSE', jsonb_build_object('doc', 'ttl30'), 10, NULL) AS j
)
SELECT pg_temp.catat(35, 'TTL 30 detik dari pengaturan dipakai',
  'expires_at sekitar 30 detik lagi',
  format('secs=%s',
    floor(extract(epoch FROM ((r.j #>> '{data,expires_at}')::TIMESTAMPTZ - clock_timestamp())))::INT),
  (r.j #>> '{data,expires_at}')::TIMESTAMPTZ - clock_timestamp() BETWEEN interval '25 seconds' AND interval '31 seconds')
FROM r;

RESET ROLE;
UPDATE public.system_settings SET value = '9999'::jsonb WHERE key = 'approval_ttl_seconds';
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
WITH r AS (
  SELECT public.approval_grant(
    (SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'), '864210',
    'CASH_EXPENSE', jsonb_build_object('doc', 'ttlbad'), 10, NULL) AS j
)
SELECT pg_temp.catat(36, 'TTL di luar rentang 30-600 jatuh ke default 120',
  'expires_at sekitar 120 detik lagi',
  format('secs=%s',
    floor(extract(epoch FROM ((r.j #>> '{data,expires_at}')::TIMESTAMPTZ - clock_timestamp())))::INT),
  (r.j #>> '{data,expires_at}')::TIMESTAMPTZ - clock_timestamp() BETWEEN interval '115 seconds' AND interval '121 seconds')
FROM r;

RESET ROLE;
UPDATE public.system_settings SET value = '120'::jsonb WHERE key = 'approval_ttl_seconds';
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));

-- Jeda percobaan gagal PIN owner: 1-3 bebas, ke-4 15 dtk, ke-5 60 dtk, ke-6+ 300 dtk + PIN_LOCKOUT.
SELECT public.approval_grant((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'), '000000',
  'DISCOUNT', jsonb_build_object('doc', 'lock'), 1, NULL) AS lock1;
SELECT public.approval_grant((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'), '000000',
  'DISCOUNT', jsonb_build_object('doc', 'lock'), 1, NULL) AS lock2;
SELECT public.approval_grant((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'), '000000',
  'DISCOUNT', jsonb_build_object('doc', 'lock'), 1, NULL) AS lock3;
SELECT pg_temp.catat(37, 'Tiga percobaan gagal pertama tanpa kunci',
  'attempts owner=3',
  pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'))::TEXT,
  pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER')) = 3);

SELECT public.approval_grant((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'), '000000',
  'DISCOUNT', jsonb_build_object('doc', 'lock'), 1, NULL) AS lock4;
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'));
WITH r AS (SELECT public.pin_status() AS j)
SELECT pg_temp.catat(38, 'Percobaan ke-4 mengunci 15 detik',
  'locked=true; sisa 1..15 detik',
  format('locked=%s rem=%s attempts=%s',
    r.j #>> '{data,locked}', r.j #>> '{data,locked_seconds_remaining}',
    pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'))),
  r.j #>> '{data,locked}' = 'true'
  AND (r.j #>> '{data,locked_seconds_remaining}')::INT BETWEEN 1 AND 15
  AND pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER')) = 4)
FROM r;

SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
WITH r AS (
  SELECT public.approval_grant((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'), '975310',
    'DISCOUNT', jsonb_build_object('doc', 'lock'), 1, NULL) AS j
)
SELECT pg_temp.catat(39, 'Selama terkunci PIN benar pun ditolak sebelum perbandingan',
  'MD02 terkunci; attempts tetap 4',
  format('code=%s msg=%s attempts=%s',
    r.j #>> '{error,code}', r.j #>> '{error,message}',
    pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'))),
  r.j #>> '{error,code}' = 'MD02'
  AND r.j #>> '{error,message}' LIKE '%terkunci%'
  AND pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER')) = 4)
FROM r;

RESET ROLE;
UPDATE public.user_credentials SET pin_locked_until = clock_timestamp() - interval '1 second'
WHERE user_id = (SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER');
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
SELECT public.approval_grant((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'), '000000',
  'DISCOUNT', jsonb_build_object('doc', 'lock'), 1, NULL) AS lock5;
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'));
WITH r AS (SELECT public.pin_status() AS j)
SELECT pg_temp.catat(40, 'Percobaan ke-5 mengunci 60 detik',
  'attempts=5; sisa 51..60 detik',
  format('rem=%s attempts=%s',
    r.j #>> '{data,locked_seconds_remaining}',
    pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'))),
  pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER')) = 5
  AND (r.j #>> '{data,locked_seconds_remaining}')::INT BETWEEN 51 AND 60)
FROM r;

RESET ROLE;
UPDATE public.user_credentials SET pin_locked_until = clock_timestamp() - interval '1 second'
WHERE user_id = (SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER');
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
SELECT public.approval_grant((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'), '000000',
  'DISCOUNT', jsonb_build_object('doc', 'lock'), 1, NULL) AS lock6;
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'));
WITH r AS (SELECT public.pin_status() AS j)
SELECT pg_temp.catat(41, 'Percobaan ke-6 mengunci 300 detik dan menulis audit PIN_LOCKOUT',
  'attempts=6; sisa 291..300; audit PIN_LOCKOUT >=1',
  format('rem=%s audits=%s',
    r.j #>> '{data,locked_seconds_remaining}',
    pg_temp.pn_audit_count('PIN_LOCKOUT', (SELECT user_id::TEXT FROM _pn_fixture WHERE role_code = 'OWNER'))),
  pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER')) = 6
  AND (r.j #>> '{data,locked_seconds_remaining}')::INT BETWEEN 291 AND 300
  AND pg_temp.pn_audit_count('PIN_LOCKOUT', (SELECT user_id::TEXT FROM _pn_fixture WHERE role_code = 'OWNER')) >= 1)
FROM r;

SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
WITH r AS (
  SELECT public.approval_grant((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'), '975310',
    'DISCOUNT', jsonb_build_object('doc', 'lock'), 1, NULL) AS j
)
SELECT pg_temp.catat(42, 'Selama kunci 300 detik PIN benar tetap ditolak; penghitung tetap',
  'MD02 terkunci; attempts=6',
  format('code=%s attempts=%s',
    r.j #>> '{error,code}',
    pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'))),
  r.j #>> '{error,code}' = 'MD02'
  AND pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER')) = 6)
FROM r;

RESET ROLE;
UPDATE public.user_credentials SET pin_locked_until = clock_timestamp() - interval '1 second'
WHERE user_id = (SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER');
SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
SELECT public.approval_grant((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'), '975310',
  'DISCOUNT', jsonb_build_object('doc', 'after'), 1, NULL) AS grant_after_lock;
SELECT pg_temp.catat(43, 'PIN benar sesudah jeda berakhir berhasil dan mereset penghitung',
  'attempts owner kembali 0',
  pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'))::TEXT,
  pg_temp.pn_attempts((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER')) = 0);

-- Consume approval lewat pembungkus uji pg_temp.consume_as (bukan RPC permanen).
WITH r AS (
  SELECT pg_temp.consume_as((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'),
    (SELECT value::UUID FROM _pn_values WHERE key = 'g1'),
    'DISCOUNT', jsonb_build_object('doc', 'x'), 5000, 'ref-1') AS j
)
SELECT pg_temp.catat(44, 'Consume sukses sekali oleh peminta yang sah',
  'ok=true; approver=admin',
  format('ok=%s approver=%s',
    r.j ->> 'ok', r.j #>> '{data,approver_user_id}'),
  r.j ->> 'ok' = 'true'
  AND r.j #>> '{data,approver_user_id}' = (SELECT user_id::TEXT FROM _pn_fixture WHERE role_code = 'ADMIN'))
FROM r;

WITH r AS (
  SELECT pg_temp.consume_as((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'),
    (SELECT value::UUID FROM _pn_values WHERE key = 'g1'),
    'DISCOUNT', jsonb_build_object('doc', 'x'), 5000, 'ref-2') AS j
)
SELECT pg_temp.catat(45, 'Consume kedua oleh peminta sama -> APR02 sudah dipakai',
  'APR02',
  format('code=%s', r.j #>> '{error,code}'),
  r.j #>> '{error,code}' = 'APR02')
FROM r;

WITH r AS (
  SELECT pg_temp.consume_as((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'),
    (SELECT value::UUID FROM _pn_values WHERE key = 'g2'),
    'DISCOUNT', jsonb_build_object('sale', 's1'), NULL, 'ref-x') AS j
)
SELECT pg_temp.catat(46, 'Consume dengan tindakan beda -> APR04',
  'APR04',
  format('code=%s', r.j #>> '{error,code}'),
  r.j #>> '{error,code}' = 'APR04')
FROM r;

WITH r AS (
  SELECT pg_temp.consume_as((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'),
    (SELECT value::UUID FROM _pn_values WHERE key = 'g2'),
    'BELOW_COST_SALE', jsonb_build_object('sale', 'lain'), NULL, 'ref-x') AS j
)
SELECT pg_temp.catat(47, 'Consume dengan subjek beda -> APR04',
  'APR04',
  format('code=%s', r.j #>> '{error,code}'),
  r.j #>> '{error,code}' = 'APR04')
FROM r;

WITH r AS (
  SELECT pg_temp.consume_as((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'),
    (SELECT value::UUID FROM _pn_values WHERE key = 'g2'),
    'BELOW_COST_SALE', jsonb_build_object('sale', 's1'), 100, 'ref-x') AS j
)
SELECT pg_temp.catat(48, 'Consume dengan nominal beda (NULL vs 100) -> APR04',
  'APR04',
  format('code=%s', r.j #>> '{error,code}'),
  r.j #>> '{error,code}' = 'APR04')
FROM r;

WITH r AS (
  SELECT pg_temp.consume_as((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'),
    (SELECT value::UUID FROM _pn_values WHERE key = 'g2'),
    'BELOW_COST_SALE', jsonb_build_object('sale', 's1'), NULL, 'ref-x') AS j
)
SELECT pg_temp.catat(49, 'Consume oleh peminta lain -> APR01',
  'APR01',
  format('code=%s', r.j #>> '{error,code}'),
  r.j #>> '{error,code}' = 'APR01')
FROM r;

WITH r AS (
  SELECT pg_temp.consume_as((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'),
    (SELECT value::UUID FROM _pn_values WHERE key = 'g2'),
    'BELOW_COST_SALE', jsonb_build_object('sale', 's1'), NULL, 'ref-ok') AS j
)
SELECT pg_temp.catat(50, 'Consume yang benar sesudah penolakan-penolakan tetap berhasil',
  'ok=true',
  format('ok=%s code=%s', r.j ->> 'ok', r.j #>> '{error,code}'),
  r.j ->> 'ok' = 'true')
FROM r;

-- Kedaluwarsa: baris dibuat langsung sebagai postgres dengan expires_at lampau.
RESET ROLE;
WITH ins AS (
  INSERT INTO public.approval_grants (
    action, subject_hash, amount, requester_user_id, approver_user_id,
    created_at, expires_at
  ) VALUES (
    'RETURN', md5('{"doc":"exp"}'::jsonb::TEXT), NULL,
    (SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'),
    (SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'),
    clock_timestamp() - interval '120 seconds',
    clock_timestamp() - interval '10 seconds'
  ) RETURNING id
)
INSERT INTO _pn_values (key, value)
SELECT 'g_exp', id::TEXT FROM ins;
SET LOCAL ROLE authenticated;

WITH r AS (
  SELECT pg_temp.consume_as((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'),
    (SELECT value::UUID FROM _pn_values WHERE key = 'g_exp'),
    'RETURN', jsonb_build_object('doc', 'exp'), NULL, 'ref-exp') AS j
)
SELECT pg_temp.catat(51, 'Consume approval kedaluwarsa -> APR03',
  'APR03',
  format('code=%s', r.j #>> '{error,code}'),
  r.j #>> '{error,code}' = 'APR03')
FROM r;

-- Dua pemakaian "bersamaan" disimulasikan berurutan dalam satu transaksi:
-- consume pertama berhasil (baris terkunci FOR UPDATE), kedua APR02.
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
INSERT INTO _pn_values (key, value)
SELECT 'g_twice', r #>> '{data,approval_id}'
FROM (SELECT public.approval_grant(
  (SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'), '864210',
  'DISCOUNT', jsonb_build_object('doc', 'twice'), 7, NULL) AS r) x;
WITH first_try AS (
  SELECT pg_temp.consume_as((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'),
    (SELECT value::UUID FROM _pn_values WHERE key = 'g_twice'),
    'DISCOUNT', jsonb_build_object('doc', 'twice'), 7, 'ref-first') AS j
), second_try AS (
  SELECT pg_temp.consume_as((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'),
    (SELECT value::UUID FROM _pn_values WHERE key = 'g_twice'),
    'DISCOUNT', jsonb_build_object('doc', 'twice'), 7, 'ref-second') AS j
)
SELECT pg_temp.catat(52, 'Dua pemakaian berurutan: hanya satu yang berhasil',
  'pertama ok=true; kedua APR02',
  format('first=%s second_code=%s',
    (SELECT j ->> 'ok' FROM first_try),
    (SELECT j #>> '{error,code}' FROM second_try)),
  (SELECT j ->> 'ok' FROM first_try) = 'true'
  AND (SELECT j #>> '{error,code}' FROM second_try) = 'APR02');

-- Reset PIN oleh peran: urutan dan batasan.
SELECT pg_temp.catat_rpc(53, 'Kasir mereset PIN admin -> AUTH2', '{ok:false, AUTH2}',
  public.pin_reset_for_user((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'), 'alasan cukup'), 'AUTH2');

SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'));
SELECT pg_temp.catat_rpc(54, 'Admin mereset PIN owner -> AUTH2', '{ok:false, AUTH2}',
  public.pin_reset_for_user((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'), 'alasan cukup'), 'AUTH2');
SELECT pg_temp.catat_rpc(55, 'Admin mereset PIN dengan alasan pendek -> MD02', '{ok:false, MD02}',
  public.pin_reset_for_user((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'), 'ab'), 'MD02');
SELECT pg_temp.catat_rpc(56, 'Reset PIN pengguna tidak ditemukan -> MD03', '{ok:false, MD03}',
  public.pin_reset_for_user(gen_random_uuid(), 'alasan cukup'), 'MD03');

SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'));
SELECT pg_temp.catat_rpc(57, 'Reset PIN diri sendiri -> MD02', '{ok:false, MD02}',
  public.pin_reset_for_user((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'), 'alasan cukup'), 'MD02');

SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'));
SELECT public.pin_reset_for_user((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'), 'Lupa PIN kasir') AS reset_kasir;
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
WITH r AS (SELECT public.pin_status() AS j)
SELECT pg_temp.catat(58, 'Sesudah reset oleh admin, kasir berstatus tanpa PIN',
  'has_pin=false',
  format('has=%s', r.j #>> '{data,has_pin}'),
  r.j #>> '{data,has_pin}' = 'false')
FROM r;

SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'), 0);
WITH r AS (SELECT public.pin_set('102939', NULL) AS j)
SELECT pg_temp.catat(59, 'Kasir membuat PIN baru sesudah reset dengan login terbaru',
  'ok=true; has_pin=true',
  format('ok=%s has=%s',
    r.j ->> 'ok', r.j #>> '{data,has_pin}'),
  r.j ->> 'ok' = 'true' AND r.j #>> '{data,has_pin}' = 'true')
FROM r;

SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'OWNER'));
WITH r AS (
  SELECT public.pin_reset_for_user((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'), 'Perangkat hilang') AS j
)
SELECT pg_temp.catat(60, 'OWNER mereset PIN admin',
  'ok=true; has_pin=false; hash kosong',
  format('ok=%s has=%s prefix=%s',
    r.j ->> 'ok', r.j #>> '{data,has_pin}',
    pg_temp.pn_hash_prefix((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN'))),
  r.j ->> 'ok' = 'true'
  AND r.j #>> '{data,has_pin}' = 'false'
  AND pg_temp.pn_hash_prefix((SELECT user_id FROM _pn_fixture WHERE role_code = 'ADMIN')) = '')
FROM r;

-- CHECK pin_hash langsung (sebagai postgres, pada baris kasir sesudah semua uji PIN selesai).
RESET ROLE;
DO $hashcheck$
DECLARE
  v_ok1 BOOLEAN := true;
  v_ok2 BOOLEAN := true;
  v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.user_credentials SET pin_hash = '$2b$12$samplebcryptvalue'
    WHERE user_id = (SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER');
  EXCEPTION WHEN others THEN v_ok1 := false;
  END;
  BEGIN
    UPDATE public.user_credentials SET pin_hash = '$argon2id$v=19$m=16,t=2,p=1$c2FsdA$'
    WHERE user_id = (SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER');
  EXCEPTION WHEN others THEN v_ok2 := false;
  END;
  BEGIN
    UPDATE public.user_credentials SET pin_hash = '123456'
    WHERE user_id = (SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  UPDATE public.user_credentials SET pin_hash = NULL
  WHERE user_id = (SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER');
  PERFORM pg_temp.catat(61, 'CHECK pin_hash menerima bcrypt & argon2id, menolak teks biasa',
    'bcrypt ok; argon2id ok; plain ditolak',
    format('bcrypt=%s argon=%s plain_blocked=%s', v_ok1, v_ok2, v_blocked),
    v_ok1 AND v_ok2 AND v_blocked);
END;
$hashcheck$;

-- Audit tidak memuat PIN contoh mana pun yang dipakai di file ini.
SELECT pg_temp.catat(62, 'Tidak ada PIN contoh di audit_logs',
  'kebocoran semua PIN contoh = 0',
  format('total=%s',
    pg_temp.pn_audit_leak('102938') + pg_temp.pn_audit_leak('864209')
    + pg_temp.pn_audit_leak('864210') + pg_temp.pn_audit_leak('975310')
    + pg_temp.pn_audit_leak('102939')),
  pg_temp.pn_audit_leak('102938') + pg_temp.pn_audit_leak('864209')
    + pg_temp.pn_audit_leak('864210') + pg_temp.pn_audit_leak('975310')
    + pg_temp.pn_audit_leak('102939') = 0);

-- Tabel approval beku: perubahan kolom lain dan consume kedua ditolak trigger.
RESET ROLE;
DO $frozen1$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.approval_grants SET subject_hash = 'x'
    WHERE id = (SELECT value::UUID FROM _pn_values WHERE key = 'g1');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(63, 'UPDATE approval_grants kolom lain ditolak', 'append-only', v_blocked, v_blocked);
END;
$frozen1$;
DO $frozen2$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    DELETE FROM public.approval_grants
    WHERE id = (SELECT value::UUID FROM _pn_values WHERE key = 'g1');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(64, 'DELETE approval_grants ditolak', 'append-only', v_blocked, v_blocked);
END;
$frozen2$;
DO $frozen3$
DECLARE v_blocked BOOLEAN := false;
BEGIN
  BEGIN
    UPDATE public.approval_grants SET consumed_at = clock_timestamp(), consumed_by_ref = 'lagi'
    WHERE id = (SELECT value::UUID FROM _pn_values WHERE key = 'g1');
  EXCEPTION WHEN others THEN v_blocked := true;
  END;
  PERFORM pg_temp.catat(65, 'Consume kedua via UPDATE langsung ditolak guard', 'sekali pakai', v_blocked, v_blocked);
END;
$frozen3$;

SET LOCAL ROLE authenticated;
SELECT pg_temp.set_claims((SELECT user_id FROM _pn_fixture WHERE role_code = 'CASHIER'));
SELECT pg_temp.catat(66, 'KASIR SELECT langsung approval_grants = 0 baris',
  '0 baris untuk kasir',
  (SELECT count(*) FROM public.approval_grants)::TEXT,
  (SELECT count(*) FROM public.approval_grants) = 0);

-- Tanpa login: kelima RPC AUTH1.
SELECT pg_temp.set_claims(NULL);
SELECT set_config('request.jwt.claims', '', true);
SELECT pg_temp.catat_rpc(67, 'Tanpa login pin_set -> AUTH1', '{ok:false, AUTH1}',
  public.pin_set('102939', NULL), 'AUTH1');
SELECT pg_temp.catat_rpc(68, 'Tanpa login pin_status -> AUTH1', '{ok:false, AUTH1}',
  public.pin_status(), 'AUTH1');
SELECT pg_temp.catat_rpc(69, 'Tanpa login pin_reset -> AUTH1', '{ok:false, AUTH1}',
  public.pin_reset_for_user(gen_random_uuid(), 'alasan cukup'), 'AUTH1');
SELECT pg_temp.catat_rpc(70, 'Tanpa login approver_list -> AUTH1', '{ok:false, AUTH1}',
  public.approval_approver_list(), 'AUTH1');
SELECT pg_temp.catat_rpc(71, 'Tanpa login approval_grant -> AUTH1', '{ok:false, AUTH1}',
  public.approval_grant(gen_random_uuid(), '864210', 'DISCOUNT', '{}'::jsonb, 1, NULL), 'AUTH1');

RESET ROLE;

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
