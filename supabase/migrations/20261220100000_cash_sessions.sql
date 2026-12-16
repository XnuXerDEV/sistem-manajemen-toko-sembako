-- ============================================================================
-- 20261220100000_cash_sessions.sql
-- Tahap 7b: sesi kas harian, arus kas laci, dan blind count (database + RPC).
--
-- `cash_sessions` = sesi laci kas harian (BUKAN `cashier_sessions` yang
-- mengunci perangkat kasir). Satu laci, satu sesi kas OPEN/COUNTED pada satu
-- waktu (partial unique index). Saldo laci TIDAK disimpan sebagai kolom;
-- saldo selalu dihitung dari `cash_movements` lewat fungsi internal
-- `fn_cash_session_balance`. Hanya uang tunai fisik laci; QRIS/transfer tidak
-- masuk. Modal Kas Kembalian saat buka = movement OPENING_FLOAT (bukan omzet).
--
-- Blind count (PRD §10): saldo harapan tidak pernah dikembalikan RPC mana pun
-- selama sesi belum memiliki hitungan terkunci — termasuk OWNER/ADMIN.
-- `cash_count_submit` mengunci hitungan (status OPEN -> COUNTED) dan baru
-- sesudah itu saldo harapan + selisih boleh tampil; jalan lanjut satu-satunya
-- adalah `cash_session_close` (COUNTED -> CLOSED).
--
-- Buka/tutup memakai PIN milik pengguna sendiri (`fn_pin_verify(auth.uid(),
-- p_pin)`, 7a). Kegagalan PIN mengembalikan {ok:false} yang tersimpan
-- (penghitung percobaan naik di dalam transaksi yang commit), tidak RAISE.
--
-- Persetujuan (fn_approval_consume, 7a):
--   - Pengeluaran laci oleh CASHIER: tindakan CASH_EXPENSE, subjek persis
--     {"op":"CASH_EXPENSE","cash_session_id":...,"category":...,
--      "note_hash":md5(note)} (note ternormalisasi trim), nominal = jumlah.
--   - Tambah modal (FLOAT_ADDITION): WAJIB untuk semua peran — tindakan
--     CASH_SESSION, subjek persis
--     {"op":"FLOAT_ADDITION","cash_session_id":...}, nominal = jumlah.
--
-- Kode baru: CSH01 sesi masih terbuka; CSH02 saldo laci tidak cukup; CSH03
-- tidak ada sesi kas terbuka / tidak bisa menerima pergerakan; CSH04
-- hitungan sudah terkunci; CSH05 belum dihitung.
-- Idempotensi memakai helper existing: kunci sama + payload sama = replay;
-- kunci sama + payload beda = IDE01 (kontrak helper foundation; lihat
-- `api_idempotency_reserve`). Hash permintaan TIDAK memuat PIN.
-- Gaya meniru persis 5a/5b/6a/6b/7a: RLS ENABLE+FORCE, tanpa GRANT tulis
-- langsung, REVOKE ALL lalu GRANT EXECUTE ke authenticated, SECURITY DEFINER
-- `SET search_path = public, pg_temp`, hasil {ok:true,data}/{ok:false,...}.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Tabel cash_sessions: sesi laci harian.
--    Kolom hasil hanya boleh diisi lewat jalur resmi (guard + GUC lokal
--    `app.cash_session_write='on'`, pola `app.purchase_pay` 6a). Status hanya
--    maju OPEN -> COUNTED -> CLOSED; baris tidak boleh dihapus/diubah lain.
-- ---------------------------------------------------------------------------
CREATE TABLE public.cash_sessions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  status TEXT NOT NULL DEFAULT 'OPEN'
    CHECK (status IN ('OPEN', 'COUNTED', 'CLOSED')),
  opened_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  opened_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  opened_cashier_session_id UUID REFERENCES public.cashier_sessions(id) ON DELETE RESTRICT,
  closed_at TIMESTAMPTZ,
  closed_by UUID REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  expected_amount BIGINT,
  counted_amount BIGINT,
  difference BIGINT,
  difference_reason TEXT,
  CHECK (expected_amount IS NULL OR expected_amount >= 0),
  CHECK (counted_amount IS NULL OR counted_amount >= 0),
  CHECK (
    (status = 'OPEN'
      AND expected_amount IS NULL AND counted_amount IS NULL
      AND difference IS NULL AND closed_at IS NULL AND closed_by IS NULL
      AND difference_reason IS NULL)
    OR (status = 'COUNTED'
      AND expected_amount IS NOT NULL AND counted_amount IS NOT NULL
      AND difference IS NOT NULL AND difference = counted_amount - expected_amount
      AND closed_at IS NULL AND closed_by IS NULL AND difference_reason IS NULL)
    OR (status = 'CLOSED'
      AND expected_amount IS NOT NULL AND counted_amount IS NOT NULL
      AND difference IS NOT NULL AND difference = counted_amount - expected_amount
      AND closed_at IS NOT NULL AND closed_by IS NOT NULL
      AND (difference = 0
        OR (difference_reason IS NOT NULL AND length(btrim(difference_reason)) >= 3)))
  )
);

-- Satu baris terbuka (OPEN/COUNTED) pada satu waktu: satu laci satu sesi kas.
CREATE UNIQUE INDEX uq_cash_sessions_single_open
  ON public.cash_sessions ((true))
  WHERE status IN ('OPEN', 'COUNTED');
CREATE INDEX idx_cash_sessions_opened_by ON public.cash_sessions (opened_by);
CREATE INDEX idx_cash_sessions_closed_by ON public.cash_sessions (closed_by);
CREATE INDEX idx_cash_sessions_cashier_session
  ON public.cash_sessions (opened_cashier_session_id);
CREATE INDEX idx_cash_sessions_status_opened_at
  ON public.cash_sessions (status, opened_at DESC);

-- ---------------------------------------------------------------------------
-- 2. Tabel cash_movements: arus kas laci, append-only.
--    Jenis SALE_CASH/RECEIVABLE_CASH/REFUND_CASH disiapkan untuk Tahap 7c/7d/8
--    (belum ada RPC publik yang menulisnya di 7b).
-- ---------------------------------------------------------------------------
CREATE TABLE public.cash_movements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  cash_session_id UUID NOT NULL REFERENCES public.cash_sessions(id) ON DELETE RESTRICT,
  kind TEXT NOT NULL CHECK (kind IN (
    'OPENING_FLOAT', 'FLOAT_ADDITION', 'SALE_CASH',
    'RECEIVABLE_CASH', 'EXPENSE', 'REFUND_CASH')),
  direction TEXT NOT NULL CHECK (direction IN ('IN', 'OUT')),
  amount BIGINT NOT NULL CHECK (amount > 0),
  ref_type TEXT,
  ref_id TEXT,
  category TEXT,
  note TEXT,
  approval_id UUID REFERENCES public.approval_grants(id) ON DELETE RESTRICT,
  created_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  CHECK (
    (kind IN ('OPENING_FLOAT', 'FLOAT_ADDITION', 'SALE_CASH', 'RECEIVABLE_CASH')
      AND direction = 'IN')
    OR (kind IN ('EXPENSE', 'REFUND_CASH') AND direction = 'OUT')
  )
);

CREATE INDEX idx_cash_movements_session_created
  ON public.cash_movements (cash_session_id, created_at, id);
CREATE INDEX idx_cash_movements_created_by ON public.cash_movements (created_by);
CREATE INDEX idx_cash_movements_approval
  ON public.cash_movements (approval_id)
  WHERE approval_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- 3. Tabel cash_counts: hitungan fisik terkunci, immutable, satu per sesi.
-- ---------------------------------------------------------------------------
CREATE TABLE public.cash_counts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  cash_session_id UUID NOT NULL UNIQUE
    REFERENCES public.cash_sessions(id) ON DELETE RESTRICT,
  counted_amount BIGINT NOT NULL CHECK (counted_amount >= 0),
  denominations JSONB CHECK (denominations IS NULL OR jsonb_typeof(denominations) = 'object'),
  expected_amount BIGINT NOT NULL CHECK (expected_amount >= 0),
  difference BIGINT NOT NULL,
  counted_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  counted_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  CHECK (difference = counted_amount - expected_amount)
);

CREATE INDEX idx_cash_counts_counted_by ON public.cash_counts (counted_by);

-- ---------------------------------------------------------------------------
-- 4. Trigger guard.
--    cash_sessions: DELETE ditolak; perubahan kolom identitas ditolak;
--    kolom hasil hanya lewat GUC resmi; status hanya OPEN->COUNTED->CLOSED.
--    cash_movements/cash_counts: append-only (UPDATE/DELETE/TRUNCATE ditolak).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_cash_sessions_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'cash_sessions bersifat append-only: DELETE tidak diizinkan'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.opened_at IS DISTINCT FROM OLD.opened_at
     OR NEW.opened_by IS DISTINCT FROM OLD.opened_by
     OR NEW.opened_cashier_session_id IS DISTINCT FROM OLD.opened_cashier_session_id THEN
    RAISE EXCEPTION 'cash_sessions bersifat append-only: kolom identitas tidak dapat diubah.'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.expected_amount IS DISTINCT FROM OLD.expected_amount
     OR NEW.counted_amount IS DISTINCT FROM OLD.counted_amount
     OR NEW.difference IS DISTINCT FROM OLD.difference
     OR NEW.difference_reason IS DISTINCT FROM OLD.difference_reason
     OR NEW.closed_at IS DISTINCT FROM OLD.closed_at
     OR NEW.closed_by IS DISTINCT FROM OLD.closed_by THEN
    IF current_setting('app.cash_session_write', true) IS DISTINCT FROM 'on' THEN
      RAISE EXCEPTION 'Kolom hasil sesi kas hanya boleh diisi lewat RPC resmi.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  IF NOT (
    (OLD.status = 'OPEN' AND NEW.status = 'COUNTED')
    OR (OLD.status = 'COUNTED' AND NEW.status = 'CLOSED')
  ) THEN
    RAISE EXCEPTION 'Status sesi kas hanya boleh maju OPEN -> COUNTED -> CLOSED.'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.status = 'COUNTED'
     AND (NEW.expected_amount IS NULL OR NEW.counted_amount IS NULL
       OR NEW.difference IS NULL
       OR NEW.difference <> NEW.counted_amount - NEW.expected_amount
       OR NEW.closed_at IS NOT NULL OR NEW.closed_by IS NOT NULL) THEN
    RAISE EXCEPTION 'Hasil hitungan sesi kas tidak konsisten untuk status COUNTED.'
      USING ERRCODE = '23514';
  END IF;

  IF NEW.status = 'CLOSED'
     AND (NEW.expected_amount IS NULL OR NEW.counted_amount IS NULL
       OR NEW.difference IS NULL
       OR NEW.difference <> NEW.counted_amount - NEW.expected_amount
       OR NEW.closed_at IS NULL OR NEW.closed_by IS NULL
       OR (NEW.difference <> 0
         AND (NEW.difference_reason IS NULL
           OR length(btrim(NEW.difference_reason)) < 3))) THEN
    RAISE EXCEPTION 'Hasil tutup sesi kas tidak lengkap atau tidak konsisten.'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$$;
CREATE TRIGGER trg_cash_sessions_guard
  BEFORE UPDATE OR DELETE ON public.cash_sessions
  FOR EACH ROW EXECUTE FUNCTION public.fn_cash_sessions_guard();

CREATE OR REPLACE FUNCTION public.fn_cash_movements_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'cash_movements bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;
CREATE TRIGGER trg_cash_movements_append_only
  BEFORE UPDATE OR DELETE ON public.cash_movements
  FOR EACH ROW EXECUTE FUNCTION public.fn_cash_movements_append_only();
CREATE TRIGGER trg_cash_movements_no_truncate
  BEFORE TRUNCATE ON public.cash_movements
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_cash_movements_append_only();

CREATE OR REPLACE FUNCTION public.fn_cash_counts_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'cash_counts bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;
CREATE TRIGGER trg_cash_counts_append_only
  BEFORE UPDATE OR DELETE ON public.cash_counts
  FOR EACH ROW EXECUTE FUNCTION public.fn_cash_counts_append_only();
CREATE TRIGGER trg_cash_counts_no_truncate
  BEFORE TRUNCATE ON public.cash_counts
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_cash_counts_append_only();

-- ---------------------------------------------------------------------------
-- 5. RLS ENABLE+FORCE dan hak akses tabel. SELECT langsung hanya
--    OWNER/ADMIN (kebijakan current_user_role); tanpa GRANT tulis langsung.
-- ---------------------------------------------------------------------------
ALTER TABLE public.cash_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cash_sessions FORCE ROW LEVEL SECURITY;
ALTER TABLE public.cash_movements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cash_movements FORCE ROW LEVEL SECURITY;
ALTER TABLE public.cash_counts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cash_counts FORCE ROW LEVEL SECURITY;

CREATE POLICY cash_sessions_select_owner_admin ON public.cash_sessions
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));
CREATE POLICY cash_movements_select_owner_admin ON public.cash_movements
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));
CREATE POLICY cash_counts_select_owner_admin ON public.cash_counts
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

REVOKE ALL ON TABLE public.cash_sessions
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.cash_movements
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.cash_counts
  FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE public.cash_sessions TO authenticated;
GRANT SELECT ON TABLE public.cash_movements TO authenticated;
GRANT SELECT ON TABLE public.cash_counts TO authenticated;

-- ---------------------------------------------------------------------------
-- 6. Helper internal (tanpa GRANT ke role klien):
--    - fn_cash_cashier_assert: bila peminta CASHIER, wajib sesi kasir aktif
--      lewat cashier_session_assert_active (OWNER/ADMIN tidak wajib).
--      assert_active (foundation) bersifat RAISE untuk SES02/ARG01 dan
--      mengembalikan deny untuk SES03; di sini ditangkap dan diubah menjadi
--      hasil {ok:false} yang tersimpan + audit DENIED, agar RPC tidak abort.
--    - fn_cash_pin_check: verifikasi PIN milik pengguna sendiri via
--      fn_pin_verify (7a); NULL berarti lolos, deny berarti gagal (sudah
--      diaudit; PIN tidak pernah masuk audit/hasil).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_cash_cashier_assert(
  p_cashier_session_id UUID,
  p_epoch BIGINT,
  p_action TEXT,
  p_entity_id TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_guard JSONB;
  v_code TEXT;
  v_sqlstate TEXT;
  v_msg TEXT;
BEGIN
  IF v_role IS DISTINCT FROM 'CASHIER' THEN
    RETURN NULL;
  END IF;

  IF p_cashier_session_id IS NULL OR p_epoch IS NULL OR p_epoch <= 0 THEN
    RETURN public.fn_stock_deny(
      p_action, 'cash_sessions', p_entity_id, 'MD02',
      'Sesi kasir wajib diisi untuk kasir.',
      NULL, jsonb_build_object('cashier_session_required', true)
    );
  END IF;

  BEGIN
    v_guard := public.cashier_session_assert_active(p_cashier_session_id, p_epoch);
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
    v_code := CASE WHEN v_sqlstate IN ('SES01', 'SES02', 'SES03') THEN v_sqlstate ELSE 'SES02' END;
    RETURN public.fn_stock_deny(
      p_action, 'cash_sessions', p_entity_id, v_code,
      'Sesi kasir tidak aktif atau sudah kedaluwarsa.',
      NULL, jsonb_build_object('cashier_session_id', p_cashier_session_id, 'error_code', v_code)
    );
  END;

  IF v_guard->>'ok' IS DISTINCT FROM 'true' THEN
    v_code := COALESCE(v_guard->>'code', v_guard #>> '{error,code}', 'SES02');
    RETURN public.fn_stock_deny(
      p_action, 'cash_sessions', p_entity_id, v_code,
      'Sesi kasir tidak aktif atau sudah kedaluwarsa.',
      NULL, jsonb_build_object('cashier_session_id', p_cashier_session_id, 'error_code', v_code)
    );
  END IF;

  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_cash_pin_check(
  p_action TEXT,
  p_entity_type TEXT,
  p_entity_id TEXT,
  p_pin TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_verify JSONB := public.fn_pin_verify(auth.uid(), p_pin);
BEGIN
  IF v_verify->>'ok' = 'true' THEN
    RETURN NULL;
  END IF;

  IF v_verify->>'code' = 'PIN_NOT_SET' THEN
    RETURN public.fn_stock_deny(
      p_action, p_entity_type, p_entity_id, 'MD02',
      'Buat PIN terlebih dahulu.',
      NULL, jsonb_build_object('pin_not_set', true)
    );
  END IF;

  IF v_verify->>'code' = 'PIN_LOCKED' THEN
    RETURN public.fn_stock_deny(
      p_action, p_entity_type, p_entity_id, 'MD02',
      'PIN terkunci. Coba lagi dalam '
        || COALESCE(v_verify #>> '{locked_seconds_remaining}', '0') || ' detik.',
      NULL,
      jsonb_build_object(
        'locked_seconds_remaining', (v_verify #>> '{locked_seconds_remaining}')::INT
      )
    );
  END IF;

  RETURN public.fn_stock_deny(
    p_action, p_entity_type, p_entity_id, 'MD02',
    'PIN salah.',
    NULL, jsonb_build_object('attempts', (v_verify #>> '{attempts}')::INT)
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 7. Fungsi internal saldo dan satu-satunya jalur tulis cash_movements.
--    fn_cash_movement_post mengunci baris sesi FOR UPDATE, mewajibkan sesi
--    OPEN (CSH03 bila tidak ada/tidak OPEN), menentukan arah dari kind, dan
--    menolak kas keluar melebihi saldo (CSH02, tanpa angka saldo di pesan).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_cash_session_balance(p_session_id UUID)
RETURNS BIGINT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_balance BIGINT;
BEGIN
  SELECT COALESCE(SUM(CASE WHEN direction = 'IN' THEN amount ELSE -amount END), 0)::BIGINT
    INTO v_balance
  FROM public.cash_movements
  WHERE cash_session_id = p_session_id;
  RETURN COALESCE(v_balance, 0);
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_cash_movement_post(
  p_session_id UUID,
  p_kind TEXT,
  p_amount BIGINT,
  p_ref_type TEXT DEFAULT NULL,
  p_ref_id TEXT DEFAULT NULL,
  p_category TEXT DEFAULT NULL,
  p_note TEXT DEFAULT NULL,
  p_approval_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_kind TEXT := upper(btrim(COALESCE(p_kind, '')));
  v_direction TEXT;
  v_session public.cash_sessions%ROWTYPE;
  v_balance BIGINT;
  v_movement_id UUID;
BEGIN
  IF v_kind NOT IN ('OPENING_FLOAT', 'FLOAT_ADDITION', 'SALE_CASH',
                    'RECEIVABLE_CASH', 'EXPENSE', 'REFUND_CASH') THEN
    RETURN public.fn_foundation_result_deny(
      'MD02', 'Jenis pergerakan kas tidak dikenal.',
      jsonb_build_object('kind', p_kind)
    );
  END IF;

  IF p_amount IS NULL OR p_amount <= 0 THEN
    RETURN public.fn_foundation_result_deny(
      'MD02', 'Jumlah pergerakan kas harus lebih dari 0.',
      jsonb_build_object('amount', p_amount)
    );
  END IF;

  v_direction := CASE WHEN v_kind IN ('EXPENSE', 'REFUND_CASH') THEN 'OUT' ELSE 'IN' END;

  SELECT * INTO v_session FROM public.cash_sessions
  WHERE id = p_session_id FOR UPDATE;
  IF NOT FOUND OR v_session.status <> 'OPEN' THEN
    RETURN public.fn_foundation_result_deny(
      'CSH03', 'Tidak ada sesi kas terbuka.',
      jsonb_build_object('cash_session_id', p_session_id)
    );
  END IF;

  IF v_direction = 'OUT' THEN
    v_balance := public.fn_cash_session_balance(p_session_id);
    IF p_amount > v_balance THEN
      RETURN public.fn_foundation_result_deny(
        'CSH02', 'Saldo kas laci tidak cukup.', jsonb_build_object()
      );
    END IF;
  END IF;

  INSERT INTO public.cash_movements (
    cash_session_id, kind, direction, amount, ref_type, ref_id,
    category, note, approval_id, created_by
  ) VALUES (
    p_session_id, v_kind, v_direction, p_amount,
    NULLIF(btrim(COALESCE(p_ref_type, '')), ''),
    NULLIF(btrim(COALESCE(p_ref_id, '')), ''),
    NULLIF(btrim(COALESCE(p_category, '')), ''),
    NULLIF(btrim(COALESCE(p_note, '')), ''),
    p_approval_id, auth.uid()
  ) RETURNING id INTO v_movement_id;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'movement_id', v_movement_id,
    'cash_session_id', p_session_id,
    'kind', v_kind,
    'direction', v_direction,
    'amount', p_amount
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 8. RPC cash_session_open: buka sesi laci dengan PIN sendiri + float awal.
--    Urutan: authorize -> validasi float -> verifikasi PIN (gagal tersimpan)
--    -> kunci sesi kasir -> kunci idempotensi -> CSH01 bila sudah ada sesi
--    terbuka -> buat sesi (+ movement OPENING_FLOAT bila float > 0) ->
--    audit CASH_SESSION_OPEN. Hash idempotensi sengaja TIDAK memuat PIN;
--    kegagalan PIN bersifat {ok:false} tersimpan tanpa reservasi idempotensi.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cash_session_open(
  p_pin TEXT DEFAULT NULL,
  p_opening_float BIGINT DEFAULT 0,
  p_idempotency_key UUID DEFAULT NULL,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'cash_session_open';
  v_scope CONSTANT TEXT := 'cash_session_open';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_float BIGINT := COALESCE(p_opening_float, 0);
  v_open_id UUID;
  v_session_id UUID;
  v_opened_at TIMESTAMPTZ;
  v_post JSONB;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'cash_sessions', NULL, 'CASHIER',
    jsonb_build_object('opening_float', v_float)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF v_float < 0 OR v_float > 100000000 THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', NULL, 'MD02',
      'Modal awal harus antara 0 dan 100000000.',
      NULL, jsonb_build_object('opening_float', v_float)
    );
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', NULL, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

-- PIN diverifikasi sebelum kunci sesi kasir agar pengguna tanpa PIN (atau
-- PIN terkunci) mendapat pesan PIN yang benar; kegagalan PIN tersimpan
-- sebagai {ok:false} (penghitung naik) tanpa reservasi idempotensi.
  v_denial := public.fn_cash_pin_check(v_action, 'cash_sessions', NULL, p_pin);
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_request_hash := md5(jsonb_build_object(
    'opening_float', v_float,
    'cashier_session_id', p_cashier_session_id,
    'epoch', p_epoch
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  SELECT id INTO v_open_id FROM public.cash_sessions
  WHERE status IN ('OPEN', 'COUNTED')
  ORDER BY opened_at, id
  LIMIT 1;
  IF FOUND THEN
    v_denial := public.fn_stock_deny(
      v_action, 'cash_sessions', v_open_id::TEXT, 'CSH01',
      'Sesi kas masih terbuka.',
      NULL, jsonb_build_object('cash_session_id', v_open_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  INSERT INTO public.cash_sessions (
    opened_by, opened_cashier_session_id
  ) VALUES (
    v_actor,
    CASE WHEN v_role = 'CASHIER' THEN p_cashier_session_id ELSE NULL END
  ) RETURNING id, opened_at INTO v_session_id, v_opened_at;

  IF v_float > 0 THEN
    v_post := public.fn_cash_movement_post(
      v_session_id, 'OPENING_FLOAT', v_float, NULL, NULL, NULL, NULL, NULL
    );
    IF v_post->>'ok' IS DISTINCT FROM 'true' THEN
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_post);
      RETURN v_post;
    END IF;
  END IF;

  PERFORM public.fn_stock_audit_write(
    v_action, 'cash_sessions', v_session_id::TEXT, 'SUCCESS',
    NULL,
    jsonb_build_object(
      'cash_session_id', v_session_id,
      'status', 'OPEN',
      'opening_float', v_float
    ),
    NULL
  );

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'cash_session_id', v_session_id,
    'status', 'OPEN',
    'opened_at', v_opened_at,
    'opening_float', v_float,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 9. RPC cash_session_current: sesi OPEN/COUNTED saat ini atau null.
--    Tanpa saldo/total/expected dalam keadaan apa pun di RPC ini.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cash_session_current()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'cash_session_current';
  v_denial JSONB;
  v_session JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'cash_sessions', NULL, 'CASHIER', NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  SELECT jsonb_build_object(
    'cash_session_id', s.id,
    'status', s.status,
    'opened_at', s.opened_at,
    'opened_by_name', p.full_name,
    'movement_count', (
      SELECT count(*)::BIGINT FROM public.cash_movements m
      WHERE m.cash_session_id = s.id
    )
  ) INTO v_session
  FROM public.cash_sessions s
  JOIN public.profiles p ON p.user_id = s.opened_by
  WHERE s.status IN ('OPEN', 'COUNTED')
  ORDER BY s.opened_at, s.id
  LIMIT 1;

  RETURN public.fn_foundation_result_ok(jsonb_build_object('session', v_session));
END;
$$;

-- ---------------------------------------------------------------------------
-- 10. RPC cash_session_get: header + daftar pergerakan. TANPA saldo/total/
--     expected selama OPEN (blind count, semua peran). Bila COUNTED/CLOSED
--     sertakan expected/counted/difference. Kasir hanya boleh melihat sesi
--     yang masih terbuka atau sesi miliknya yang terakhir ditutup.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cash_session_get(
  p_session_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'cash_session_get';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_session public.cash_sessions%ROWTYPE;
  v_last_closed_id UUID;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'cash_sessions', p_session_id::TEXT, 'CASHIER',
    jsonb_build_object('cash_session_id', p_session_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_session_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', NULL, 'MD02',
      'cash_session_id wajib diisi.',
      NULL, jsonb_build_object('cash_session_id', p_session_id)
    );
  END IF;

  SELECT * INTO v_session FROM public.cash_sessions WHERE id = p_session_id;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', p_session_id::TEXT, 'MD03',
      'Sesi kas tidak ditemukan.',
      NULL, jsonb_build_object('cash_session_id', p_session_id)
    );
  END IF;

  IF v_role NOT IN ('OWNER', 'ADMIN') THEN
    SELECT id INTO v_last_closed_id FROM public.cash_sessions
    WHERE status = 'CLOSED' AND (opened_by = v_actor OR closed_by = v_actor)
    ORDER BY closed_at DESC NULLS LAST, id DESC
    LIMIT 1;
    IF NOT (v_session.status IN ('OPEN', 'COUNTED')
            OR (v_session.status = 'CLOSED' AND v_session.id IS NOT DISTINCT FROM v_last_closed_id)) THEN
      RETURN public.fn_stock_deny(
        v_action, 'cash_sessions', p_session_id::TEXT, 'AUTH2',
        'Kasir hanya boleh melihat sesi yang terbuka atau sesi miliknya yang terakhir ditutup.',
        NULL, jsonb_build_object('attempted_role', v_role, 'cash_session_id', p_session_id)
      );
    END IF;
  END IF;

  SELECT jsonb_build_object(
    'cash_session_id', s.id,
    'status', s.status,
    'opened_at', s.opened_at,
    'opened_by', s.opened_by,
    'opened_by_name', op.full_name,
    'closed_at', s.closed_at,
    'closed_by', s.closed_by,
    'closed_by_name', cp.full_name,
    'movements', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'movement_id', m.id,
        'kind', m.kind,
        'direction', m.direction,
        'amount', m.amount,
        'category', m.category,
        'note', m.note,
        'ref_type', m.ref_type,
        'ref_id', m.ref_id,
        'created_by_name', mp.full_name,
        'created_at', m.created_at
      ) ORDER BY m.created_at, m.id)
      FROM public.cash_movements m
      JOIN public.profiles mp ON mp.user_id = m.created_by
      WHERE m.cash_session_id = s.id
    ), '[]'::JSONB)
  ) INTO v_data
  FROM public.cash_sessions s
  JOIN public.profiles op ON op.user_id = s.opened_by
  LEFT JOIN public.profiles cp ON cp.user_id = s.closed_by
  WHERE s.id = p_session_id;

  IF v_session.status IN ('COUNTED', 'CLOSED') THEN
    v_data := v_data || jsonb_build_object(
      'expected_amount', v_session.expected_amount,
      'counted_amount', v_session.counted_amount,
      'difference', v_session.difference
    );
  END IF;
  IF v_session.status = 'CLOSED' THEN
    v_data := v_data || jsonb_build_object(
      'difference_reason', v_session.difference_reason
    );
  END IF;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 11. RPC cash_session_list: OWNER/ADMIN. expected/counted/difference hanya
--     untuk sesi CLOSED.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cash_session_list(
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0,
  p_status TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'cash_session_list';
  v_denial JSONB;
  v_status TEXT := NULLIF(upper(btrim(COALESCE(p_status, ''))), '');
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'cash_sessions', NULL, 'MANAGER',
    jsonb_build_object('limit', p_limit, 'offset', p_offset, 'status', p_status)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF v_status IS NOT NULL AND v_status NOT IN ('OPEN', 'COUNTED', 'CLOSED') THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', NULL, 'MD02',
      'Status harus OPEN, COUNTED, atau CLOSED.',
      NULL, jsonb_build_object('status', p_status)
    );
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  WITH filtered AS (
    SELECT s.*
    FROM public.cash_sessions s
    WHERE v_status IS NULL OR s.status = v_status
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY opened_at DESC, id DESC
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(
        (jsonb_build_object(
          'cash_session_id', pg.id,
          'status', pg.status,
          'opened_at', pg.opened_at,
          'opened_by_name', op.full_name,
          'closed_at', pg.closed_at,
          'closed_by_name', cp.full_name
        ) || CASE WHEN pg.status = 'CLOSED' THEN jsonb_build_object(
          'expected_amount', pg.expected_amount,
          'counted_amount', pg.counted_amount,
          'difference', pg.difference,
          'difference_reason', pg.difference_reason
        ) ELSE '{}'::JSONB END)
        ORDER BY pg.opened_at DESC, pg.id DESC
      )
      FROM page pg
      JOIN public.profiles op ON op.user_id = pg.opened_by
      LEFT JOIN public.profiles cp ON cp.user_id = pg.closed_by
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 12. RPC cash_expense_record: pengeluaran tunai dari laci.
--     CASHIER wajib approval CASH_EXPENSE dengan subjek persis
--     {"op":"CASH_EXPENSE","cash_session_id":...,"category":...,
--      "note_hash":md5(note ternormalisasi)}; OWNER/ADMIN tanpa approval.
--     Urutan aman: kunci sesi + periksa OPEN & saldo DULU (CSH03/CSH02 tanpa
--     membakar approval), baru konsumsi approval, lalu tulis movement lewat
--     fn_cash_movement_post (pemeriksaan ulang di dalam kunci yang sama).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cash_expense_record(
  p_cash_session_id UUID DEFAULT NULL,
  p_amount BIGINT DEFAULT NULL,
  p_category TEXT DEFAULT NULL,
  p_note TEXT DEFAULT NULL,
  p_approval_id UUID DEFAULT NULL,
  p_idempotency_key UUID DEFAULT NULL,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'cash_expense_record';
  v_scope CONSTANT TEXT := 'cash_expense_record';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_category TEXT := upper(btrim(COALESCE(p_category, '')));
  v_note TEXT := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_session public.cash_sessions%ROWTYPE;
  v_balance BIGINT;
  v_consume JSONB;
  v_subject JSONB;
  v_post JSONB;
  v_movement_id UUID;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'cash_sessions', p_cash_session_id::TEXT, 'CASHIER',
    jsonb_build_object('cash_session_id', p_cash_session_id, 'amount', p_amount, 'category', p_category)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_cash_session_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', NULL, 'MD02',
      'cash_session_id wajib diisi.',
      NULL, jsonb_build_object('cash_session_id', p_cash_session_id)
    );
  END IF;

  IF p_amount IS NULL OR p_amount <= 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD02',
      'Jumlah pengeluaran harus bilangan bulat Rupiah lebih dari 0.',
      NULL, jsonb_build_object('amount', p_amount)
    );
  END IF;

  IF v_category NOT IN ('OPERASIONAL', 'BELANJA_KECIL', 'LAINNYA') THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD02',
      'Kategori pengeluaran harus OPERASIONAL, BELANJA_KECIL, atau LAINNYA.',
      NULL, jsonb_build_object('category', p_category)
    );
  END IF;

  IF v_note IS NULL OR length(v_note) < 3 THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD02',
      'Catatan pengeluaran wajib minimal 3 karakter.',
      NULL, jsonb_build_object('note_length', length(COALESCE(v_note, '')))
    );
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, p_cash_session_id::TEXT
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_request_hash := md5(jsonb_build_object(
    'cash_session_id', p_cash_session_id,
    'amount', p_amount,
    'category', v_category,
    'note', v_note,
    'approval_id', p_approval_id,
    'cashier_session_id', p_cashier_session_id,
    'epoch', p_epoch
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  SELECT * INTO v_session FROM public.cash_sessions
  WHERE id = p_cash_session_id FOR UPDATE;
  IF NOT FOUND THEN
    v_denial := public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD03',
      'Sesi kas tidak ditemukan.',
      NULL, jsonb_build_object('cash_session_id', p_cash_session_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_session.status <> 'OPEN' THEN
    v_denial := public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'CSH03',
      'Tidak ada sesi kas terbuka.',
      NULL, jsonb_build_object('cash_session_id', p_cash_session_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  v_balance := public.fn_cash_session_balance(p_cash_session_id);
  IF p_amount > v_balance THEN
    v_denial := public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'CSH02',
      'Saldo kas laci tidak cukup.',
      NULL, jsonb_build_object('cash_session_id', p_cash_session_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_role = 'CASHIER' THEN
    v_subject := jsonb_build_object(
      'op', 'CASH_EXPENSE',
      'cash_session_id', p_cash_session_id,
      'category', v_category,
      'note_hash', md5(v_note)
    );
    v_consume := public.fn_approval_consume(
      p_approval_id, 'CASH_EXPENSE', v_subject, p_amount,
      'cash_expense_record:' || p_cash_session_id::TEXT
    );
    IF v_consume->>'ok' IS DISTINCT FROM 'true' THEN
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_consume);
      RETURN v_consume;
    END IF;
  END IF;

  v_post := public.fn_cash_movement_post(
    p_cash_session_id, 'EXPENSE', p_amount, NULL, NULL,
    v_category, v_note,
    CASE WHEN v_role = 'CASHIER' THEN p_approval_id ELSE NULL END
  );
  IF v_post->>'ok' IS DISTINCT FROM 'true' THEN
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_post);
    RETURN v_post;
  END IF;
  v_movement_id := (v_post #>> '{data,movement_id}')::UUID;

  PERFORM public.fn_stock_audit_write(
    v_action, 'cash_sessions', p_cash_session_id::TEXT, 'SUCCESS',
    NULL,
    jsonb_build_object(
      'movement_id', v_movement_id,
      'kind', 'EXPENSE',
      'amount', p_amount,
      'category', v_category,
      'approval_id', CASE WHEN v_role = 'CASHIER' THEN p_approval_id ELSE NULL END
    ),
    v_note
  );

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'movement_id', v_movement_id,
    'cash_session_id', p_cash_session_id,
    'kind', 'EXPENSE',
    'amount', p_amount,
    'category', v_category,
    'note', v_note,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 13. RPC cash_float_add: tambah modal setelah sesi berjalan. SELALU wajib
--     approval CASH_SESSION (termasuk OWNER/ADMIN) dengan subjek persis
--     {"op":"FLOAT_ADDITION","cash_session_id":...}, nominal = jumlah.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cash_float_add(
  p_cash_session_id UUID DEFAULT NULL,
  p_amount BIGINT DEFAULT NULL,
  p_approval_id UUID DEFAULT NULL,
  p_idempotency_key UUID DEFAULT NULL,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'cash_float_add';
  v_scope CONSTANT TEXT := 'cash_float_add';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID := auth.uid();
  v_session public.cash_sessions%ROWTYPE;
  v_subject JSONB;
  v_consume JSONB;
  v_post JSONB;
  v_movement_id UUID;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'cash_sessions', p_cash_session_id::TEXT, 'CASHIER',
    jsonb_build_object('cash_session_id', p_cash_session_id, 'amount', p_amount)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_cash_session_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', NULL, 'MD02',
      'cash_session_id wajib diisi.',
      NULL, jsonb_build_object('cash_session_id', p_cash_session_id)
    );
  END IF;

  IF p_amount IS NULL OR p_amount <= 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD02',
      'Jumlah tambah modal harus bilangan bulat Rupiah lebih dari 0.',
      NULL, jsonb_build_object('amount', p_amount)
    );
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, p_cash_session_id::TEXT
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_request_hash := md5(jsonb_build_object(
    'cash_session_id', p_cash_session_id,
    'amount', p_amount,
    'approval_id', p_approval_id,
    'cashier_session_id', p_cashier_session_id,
    'epoch', p_epoch
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  SELECT * INTO v_session FROM public.cash_sessions
  WHERE id = p_cash_session_id FOR UPDATE;
  IF NOT FOUND THEN
    v_denial := public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD03',
      'Sesi kas tidak ditemukan.',
      NULL, jsonb_build_object('cash_session_id', p_cash_session_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_session.status <> 'OPEN' THEN
    v_denial := public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'CSH03',
      'Tidak ada sesi kas terbuka.',
      NULL, jsonb_build_object('cash_session_id', p_cash_session_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  v_subject := jsonb_build_object(
    'op', 'FLOAT_ADDITION',
    'cash_session_id', p_cash_session_id
  );
  v_consume := public.fn_approval_consume(
    p_approval_id, 'CASH_SESSION', v_subject, p_amount,
    'cash_float_add:' || p_cash_session_id::TEXT
  );
  IF v_consume->>'ok' IS DISTINCT FROM 'true' THEN
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_consume);
    RETURN v_consume;
  END IF;

  v_post := public.fn_cash_movement_post(
    p_cash_session_id, 'FLOAT_ADDITION', p_amount, NULL, NULL, NULL, NULL, p_approval_id
  );
  IF v_post->>'ok' IS DISTINCT FROM 'true' THEN
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_post);
    RETURN v_post;
  END IF;
  v_movement_id := (v_post #>> '{data,movement_id}')::UUID;

  PERFORM public.fn_stock_audit_write(
    v_action, 'cash_sessions', p_cash_session_id::TEXT, 'SUCCESS',
    NULL,
    jsonb_build_object(
      'movement_id', v_movement_id,
      'kind', 'FLOAT_ADDITION',
      'amount', p_amount,
      'approval_id', p_approval_id
    ),
    NULL
  );

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'movement_id', v_movement_id,
    'cash_session_id', p_cash_session_id,
    'kind', 'FLOAT_ADDITION',
    'amount', p_amount,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 14. RPC cash_count_submit: kunci hitungan fisik (blind count langkah 1).
--     Hanya sesi OPEN; FOR UPDATE; hitung saldo harapan dari movements;
--     simpan cash_counts; status -> COUNTED (lewat GUC resmi); baru setelah
--     terkunci kembalikan expected + selisih. Kedua kali -> CSH04.
--     Denominasi (bila ada) wajib objek pecahan->lembar berjumlah sama.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cash_count_submit(
  p_cash_session_id UUID DEFAULT NULL,
  p_counted_amount BIGINT DEFAULT NULL,
  p_denominations JSONB DEFAULT NULL,
  p_idempotency_key UUID DEFAULT NULL,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'cash_count_submit';
  v_scope CONSTANT TEXT := 'cash_count_submit';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID := auth.uid();
  v_session public.cash_sessions%ROWTYPE;
  v_counted BIGINT := p_counted_amount;
  v_expected BIGINT;
  v_difference BIGINT;
  v_counted_at TIMESTAMPTZ := clock_timestamp();
  v_denom_invalid BOOLEAN := false;
  v_denom_sum BIGINT := 0;
  v_pair RECORD;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'cash_sessions', p_cash_session_id::TEXT, 'CASHIER',
    jsonb_build_object('cash_session_id', p_cash_session_id, 'counted_amount', p_counted_amount)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_cash_session_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', NULL, 'MD02',
      'cash_session_id wajib diisi.',
      NULL, jsonb_build_object('cash_session_id', p_cash_session_id)
    );
  END IF;

  IF v_counted IS NULL OR v_counted < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD02',
      'Jumlah hitungan fisik harus bilangan bulat Rupiah minimal 0.',
      NULL, jsonb_build_object('counted_amount', p_counted_amount)
    );
  END IF;

  IF p_denominations IS NOT NULL THEN
    IF jsonb_typeof(p_denominations) <> 'object' THEN
      v_denom_invalid := true;
    ELSE
      FOR v_pair IN SELECT key, value FROM jsonb_each(p_denominations) LOOP
        IF v_pair.key !~ '^\d+$' OR v_pair.key::BIGINT <= 0
           OR jsonb_typeof(v_pair.value) <> 'number'
           OR (v_pair.value #>> '{}') !~ '^\d+$' THEN
          v_denom_invalid := true;
        ELSE
          v_denom_sum := v_denom_sum + v_pair.key::BIGINT * (v_pair.value #>> '{}')::BIGINT;
        END IF;
      END LOOP;
    END IF;
    IF v_denom_invalid OR v_denom_sum <> v_counted THEN
      RETURN public.fn_stock_deny(
        v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD02',
        'Rincian denominasi tidak sama dengan jumlah hitungan.',
        NULL, jsonb_build_object('counted_amount', v_counted)
      );
    END IF;
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, p_cash_session_id::TEXT
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_request_hash := md5(jsonb_build_object(
    'cash_session_id', p_cash_session_id,
    'counted_amount', v_counted,
    'denominations', p_denominations,
    'cashier_session_id', p_cashier_session_id,
    'epoch', p_epoch
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  SELECT * INTO v_session FROM public.cash_sessions
  WHERE id = p_cash_session_id FOR UPDATE;
  IF NOT FOUND THEN
    v_denial := public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD03',
      'Sesi kas tidak ditemukan.',
      NULL, jsonb_build_object('cash_session_id', p_cash_session_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_session.status <> 'OPEN' THEN
    v_denial := public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'CSH04',
      'Hitungan sudah terkunci.',
      NULL, jsonb_build_object('cash_session_id', p_cash_session_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  v_expected := public.fn_cash_session_balance(p_cash_session_id);
  v_difference := v_counted - v_expected;

  INSERT INTO public.cash_counts (
    cash_session_id, counted_amount, denominations,
    expected_amount, difference, counted_by, counted_at
  ) VALUES (
    p_cash_session_id, v_counted, p_denominations,
    v_expected, v_difference, v_actor, v_counted_at
  );

  PERFORM set_config('app.cash_session_write', 'on', true);
  UPDATE public.cash_sessions
  SET status = 'COUNTED',
      expected_amount = v_expected,
      counted_amount = v_counted,
      difference = v_difference
  WHERE id = p_cash_session_id;
  PERFORM set_config('app.cash_session_write', 'off', true);

  PERFORM public.fn_stock_audit_write(
    v_action, 'cash_sessions', p_cash_session_id::TEXT, 'SUCCESS',
    jsonb_build_object('status', 'OPEN'),
    jsonb_build_object(
      'status', 'COUNTED',
      'counted_amount', v_counted,
      'expected_amount', v_expected,
      'difference', v_difference,
      'counted_by', v_actor
    ),
    NULL
  );

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'cash_session_id', p_cash_session_id,
    'status', 'COUNTED',
    'counted_amount', v_counted,
    'expected_amount', v_expected,
    'difference', v_difference,
    'needs_reason', v_difference <> 0,
    'counted_by', v_actor,
    'counted_at', v_counted_at,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 15. RPC cash_session_close: tutup sesi COUNTED dengan PIN sendiri (blind
--     count langkah 2). OPEN -> CSH05. Selisih != 0 wajib alasan >= 3.
--     Audit CASH_SESSION_CLOSE selalu; CASH_DIFFERENCE hanya bila selisih.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cash_session_close(
  p_cash_session_id UUID DEFAULT NULL,
  p_pin TEXT DEFAULT NULL,
  p_reason TEXT DEFAULT NULL,
  p_idempotency_key UUID DEFAULT NULL,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'cash_session_close';
  v_scope CONSTANT TEXT := 'cash_session_close';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID := auth.uid();
  v_reason TEXT := NULLIF(btrim(COALESCE(p_reason, '')), '');
  v_session public.cash_sessions%ROWTYPE;
  v_closed_at TIMESTAMPTZ := clock_timestamp();
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'cash_sessions', p_cash_session_id::TEXT, 'CASHIER',
    jsonb_build_object('cash_session_id', p_cash_session_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_cash_session_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', NULL, 'MD02',
      'cash_session_id wajib diisi.',
      NULL, jsonb_build_object('cash_session_id', p_cash_session_id)
    );
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, p_cash_session_id::TEXT
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  -- Hash permintaan tidak memuat PIN.
  v_request_hash := md5(jsonb_build_object(
    'cash_session_id', p_cash_session_id,
    'reason', v_reason,
    'cashier_session_id', p_cashier_session_id,
    'epoch', p_epoch
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  SELECT * INTO v_session FROM public.cash_sessions
  WHERE id = p_cash_session_id FOR UPDATE;
  IF NOT FOUND THEN
    v_denial := public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD03',
      'Sesi kas tidak ditemukan.',
      NULL, jsonb_build_object('cash_session_id', p_cash_session_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_session.status = 'OPEN' THEN
    v_denial := public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'CSH05',
      'Hitung uang fisik terlebih dahulu.',
      NULL, jsonb_build_object('cash_session_id', p_cash_session_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_session.status = 'CLOSED' THEN
    v_denial := public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD02',
      'Sesi kas sudah ditutup.',
      NULL, jsonb_build_object('cash_session_id', p_cash_session_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_session.difference <> 0 AND (v_reason IS NULL OR length(v_reason) < 3) THEN
    v_denial := public.fn_stock_deny(
      v_action, 'cash_sessions', p_cash_session_id::TEXT, 'MD02',
      'Alasan selisih wajib diisi minimal 3 karakter.',
      NULL, jsonb_build_object('difference', v_session.difference)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  v_denial := public.fn_cash_pin_check(
    v_action, 'cash_sessions', p_cash_session_id::TEXT, p_pin
  );
  IF v_denial IS NOT NULL THEN
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  PERFORM set_config('app.cash_session_write', 'on', true);
  UPDATE public.cash_sessions
  SET status = 'CLOSED',
      closed_at = v_closed_at,
      closed_by = v_actor,
      difference_reason = CASE WHEN v_session.difference <> 0 THEN v_reason ELSE NULL END
  WHERE id = p_cash_session_id;
  PERFORM set_config('app.cash_session_write', 'off', true);

  PERFORM public.fn_stock_audit_write(
    'CASH_SESSION_CLOSE', 'cash_sessions', p_cash_session_id::TEXT, 'SUCCESS',
    jsonb_build_object('status', 'COUNTED'),
    jsonb_build_object(
      'status', 'CLOSED',
      'expected_amount', v_session.expected_amount,
      'counted_amount', v_session.counted_amount,
      'difference', v_session.difference,
      'closed_by', v_actor,
      'closed_at', v_closed_at
    ),
    CASE WHEN v_session.difference <> 0 THEN v_reason ELSE NULL END
  );

  IF v_session.difference <> 0 THEN
    PERFORM public.fn_stock_audit_write(
      'CASH_DIFFERENCE', 'cash_sessions', p_cash_session_id::TEXT, 'SUCCESS',
      NULL,
      jsonb_build_object(
        'cash_session_id', p_cash_session_id,
        'difference', v_session.difference,
        'expected_amount', v_session.expected_amount,
        'counted_amount', v_session.counted_amount
      ),
      v_reason
    );
  END IF;

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'cash_session_id', p_cash_session_id,
    'status', 'CLOSED',
    'expected_amount', v_session.expected_amount,
    'counted_amount', v_session.counted_amount,
    'difference', v_session.difference,
    'difference_reason', CASE WHEN v_session.difference <> 0 THEN v_reason ELSE NULL END,
    'closed_by', v_actor,
    'closed_at', v_closed_at,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 16. ACL: fungsi internal + trigger tanpa GRANT klien; delapan RPC publik
--     diberi GRANT EXECUTE kepada authenticated (peran ditegakkan di RPC).
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_cash_sessions_guard()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_cash_movements_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_cash_counts_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_cash_cashier_assert(UUID, BIGINT, TEXT, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_cash_pin_check(TEXT, TEXT, TEXT, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_cash_session_balance(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_cash_movement_post(UUID, TEXT, BIGINT, TEXT, TEXT, TEXT, TEXT, UUID)
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.cash_session_open(TEXT, BIGINT, UUID, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cash_session_open(TEXT, BIGINT, UUID, UUID, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.cash_session_current()
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cash_session_current() TO authenticated;

REVOKE ALL ON FUNCTION public.cash_session_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cash_session_get(UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.cash_session_list(INTEGER, INTEGER, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cash_session_list(INTEGER, INTEGER, TEXT) TO authenticated;

REVOKE ALL ON FUNCTION public.cash_expense_record(UUID, BIGINT, TEXT, TEXT, UUID, UUID, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cash_expense_record(UUID, BIGINT, TEXT, TEXT, UUID, UUID, UUID, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.cash_float_add(UUID, BIGINT, UUID, UUID, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cash_float_add(UUID, BIGINT, UUID, UUID, UUID, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.cash_count_submit(UUID, BIGINT, JSONB, UUID, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cash_count_submit(UUID, BIGINT, JSONB, UUID, UUID, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.cash_session_close(UUID, TEXT, TEXT, UUID, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cash_session_close(UUID, TEXT, TEXT, UUID, UUID, BIGINT) TO authenticated;
