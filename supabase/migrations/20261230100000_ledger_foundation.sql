-- ============================================================================
-- 20261230100000_ledger_foundation.sql
-- Tahap 9a-1: Fondasi buku besar (database saja, TANPA UI).
--
-- Cakupan:
--   1. Tabel accounts (daftar akun) + seed 17 akun bawaan.
--   2. Tabel journal_entries + journal_lines (append-only, berpasangan).
--   3. Trigger append-only, guard akun, penomoran JRN-YYYYMM-NNNNNN, dan
--      constraint trigger DEFERRABLE INITIALLY DEFERRED untuk keseimbangan
--      (minimal 2 baris, SUM(debit)=SUM(credit) per entry saat COMMIT).
--   4. Fungsi posting terpusat INTERNAL (tanpa GRANT):
--      fn_journal_post, fn_journal_reverse.
--   5. RPC baca publik OWNER/ADMIN (kasir AUTH2):
--      account_list, journal_list, journal_get, account_ledger, trial_balance.
--
-- Tidak mengubah migration lama. Tidak ada FK dari jurnal ke tabel transaksi
-- (referensi sumber hanya source_type/source_id), sehingga TRUNCATE CASCADE
-- pada tabel stok lama tidak terpengaruh. Tidak ada UI/jurnal otomatis (9b).
--
-- Kontrak hasil:
--   sukses : { "ok": true, "data": { ... } }
--   gagal  : { "ok": false, "code": "...", "message": "...", "error": {...} }
-- Kode baru: JRN01 (tidak seimbang), JRN02 (baris tidak valid), JRN03
-- (tanggal/sumber/deskripsi tidak valid), JRN04 (pembalikan tidak valid),
-- JRN05 (konflik kunci sumber dengan isi berbeda).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Tabel accounts (daftar akun).
-- ---------------------------------------------------------------------------
CREATE TABLE public.accounts (
  account_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  code TEXT NOT NULL UNIQUE CHECK (length(btrim(code)) > 0),
  name TEXT NOT NULL CHECK (length(btrim(name)) > 0),
  account_type TEXT NOT NULL
    CHECK (account_type IN ('ASSET','LIABILITY','EQUITY','REVENUE',
                            'CONTRA_REVENUE','COGS','EXPENSE')),
  normal_balance TEXT NOT NULL CHECK (normal_balance IN ('DEBIT','CREDIT')),
  is_system BOOLEAN NOT NULL DEFAULT false,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT chk_accounts_normal_balance
    CHECK (
      (account_type IN ('ASSET','CONTRA_REVENUE','COGS','EXPENSE')
        AND normal_balance = 'DEBIT')
      OR (account_type IN ('LIABILITY','REVENUE')
        AND normal_balance = 'CREDIT')
      OR (account_type = 'EQUITY'
        AND normal_balance = CASE WHEN code = '3200' THEN 'DEBIT' ELSE 'CREDIT' END)
    )
);

-- Seed 17 akun bawaan. Kode, tipe, dan normal balance mengikuti PRD.
INSERT INTO public.accounts (code, name, account_type, normal_balance, is_system)
VALUES
  ('1100', 'Kas Laci', 'ASSET', 'DEBIT', true),
  ('1110', 'Kas Utama / Modal Kas Kembalian', 'ASSET', 'DEBIT', true),
  ('1120', 'Bank / QRIS Clearing', 'ASSET', 'DEBIT', true),
  ('1200', 'Persediaan Barang Dagang', 'ASSET', 'DEBIT', true),
  ('1300', 'Piutang Pelanggan', 'ASSET', 'DEBIT', true),
  ('2100', 'Utang Supplier', 'LIABILITY', 'CREDIT', true),
  ('2200', 'Utang Gaji', 'LIABILITY', 'CREDIT', true),
  ('3100', 'Modal Pemilik', 'EQUITY', 'CREDIT', true),
  ('3200', 'Prive Pemilik', 'EQUITY', 'DEBIT', true),
  ('4100', 'Penjualan', 'REVENUE', 'CREDIT', true),
  ('4200', 'Retur dan Potongan Penjualan', 'CONTRA_REVENUE', 'DEBIT', true),
  ('4300', 'Pendapatan Pembulatan', 'REVENUE', 'CREDIT', true),
  ('5100', 'Harga Pokok Penjualan', 'COGS', 'DEBIT', true),
  ('5200', 'Kerugian Stok (rusak/kedaluwarsa/hilang)', 'EXPENSE', 'DEBIT', true),
  ('5300', 'Selisih Kas', 'EXPENSE', 'DEBIT', true),
  ('6100', 'Beban Operasional Lainnya', 'EXPENSE', 'DEBIT', true),
  ('6900', 'Beban Gaji', 'EXPENSE', 'DEBIT', true)
ON CONFLICT (code) DO NOTHING;

-- ---------------------------------------------------------------------------
-- 2. Tabel journal_entries (header jurnal append-only).
--    Referensi sumber sengaja tidak memakai FK ke tabel transaksi agar
--    TRUNCATE ... CASCADE pada verifier stok tidak ikut menyentuh jurnal.
-- ---------------------------------------------------------------------------
CREATE TABLE public.journal_entries (
  entry_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  journal_number TEXT NOT NULL UNIQUE
    CHECK (journal_number ~ '^JRN-[0-9]{6}-[0-9]{6,}$'),
  entry_date DATE NOT NULL,
  posted_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  description TEXT NOT NULL CHECK (length(btrim(description)) > 0),
  source_type TEXT NOT NULL
    CHECK (source_type IN (
      'SALE','SALE_RETURN','SALE_VOID','PURCHASE','SUPPLIER_PAYMENT',
      'PURCHASE_RETURN','RECEIVABLE_PAYMENT','CASH','STOCK_LOSS','EXPENSE',
      'CAPITAL','DRAWING','PAYROLL','MANUAL','REVERSAL'
    )),
  source_id UUID,
  source_event TEXT NOT NULL CHECK (length(btrim(source_event)) > 0),
  reverses_entry_id UUID REFERENCES public.journal_entries(entry_id)
    ON DELETE RESTRICT,
  posted_by UUID REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  content_hash TEXT NOT NULL
);

CREATE UNIQUE INDEX uq_journal_entries_source
  ON public.journal_entries (source_type, source_id, source_event)
  WHERE source_id IS NOT NULL;

CREATE UNIQUE INDEX uq_journal_entries_reverses
  ON public.journal_entries (reverses_entry_id)
  WHERE reverses_entry_id IS NOT NULL;

CREATE INDEX idx_journal_entries_date
  ON public.journal_entries (entry_date DESC, journal_number DESC);
CREATE INDEX idx_journal_entries_source_id
  ON public.journal_entries (source_type, source_id)
  WHERE source_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- 3. Tabel journal_lines (baris jurnal append-only).
-- ---------------------------------------------------------------------------
CREATE TABLE public.journal_lines (
  line_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  entry_id UUID NOT NULL REFERENCES public.journal_entries(entry_id)
    ON DELETE RESTRICT,
  line_no INTEGER NOT NULL CHECK (line_no > 0),
  account_id UUID NOT NULL REFERENCES public.accounts(account_id)
    ON DELETE RESTRICT,
  debit BIGINT NOT NULL DEFAULT 0 CHECK (debit >= 0),
  credit BIGINT NOT NULL DEFAULT 0 CHECK (credit >= 0),
  memo TEXT,
  UNIQUE (entry_id, line_no),
  CONSTRAINT chk_journal_lines_one_side
    CHECK ((debit > 0) <> (credit > 0))
);

CREATE INDEX idx_journal_lines_entry_line
  ON public.journal_lines (entry_id, line_no);
CREATE INDEX idx_journal_lines_account
  ON public.journal_lines (account_id);

-- ---------------------------------------------------------------------------
-- 4. Guard akun: tidak boleh dihapus/di-truncate; akun sistem tidak boleh
--    diubah kode/tipe/normal balance/dinonaktifkan; akun dengan baris jurnal
--    tidak boleh dinonaktifkan.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_accounts_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Akun tidak dapat dihapus; nonaktifkan dengan is_active=false.'
      USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'TRUNCATE' THEN
    RAISE EXCEPTION 'Tabel accounts tidak boleh dikosongkan (TRUNCATE ditolak).'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.account_id IS DISTINCT FROM OLD.account_id THEN
    RAISE EXCEPTION 'account_id akun tidak boleh diubah.' USING ERRCODE = '42501';
  END IF;

  IF OLD.is_system AND (
       NEW.code IS DISTINCT FROM OLD.code
       OR NEW.account_type IS DISTINCT FROM OLD.account_type
       OR NEW.normal_balance IS DISTINCT FROM OLD.normal_balance
       OR NEW.is_system IS DISTINCT FROM OLD.is_system
     ) THEN
    RAISE EXCEPTION 'Akun sistem tidak boleh diubah kode, tipe, normal balance, atau status sistemnya.'
      USING ERRCODE = '42501';
  END IF;

  IF OLD.is_active AND NOT NEW.is_active THEN
    IF OLD.is_system THEN
      RAISE EXCEPTION 'Akun sistem tidak dapat dinonaktifkan.'
        USING ERRCODE = '23514';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.journal_lines l WHERE l.account_id = OLD.account_id
    ) THEN
      RAISE EXCEPTION 'Akun yang sudah memiliki baris jurnal tidak dapat dinonaktifkan.'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_accounts_guard_update_delete
  BEFORE UPDATE OR DELETE ON public.accounts
  FOR EACH ROW EXECUTE FUNCTION public.fn_accounts_guard();
CREATE TRIGGER trg_accounts_guard_truncate
  BEFORE TRUNCATE ON public.accounts
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_accounts_guard();

-- ---------------------------------------------------------------------------
-- 5. Append-only jurnal: UPDATE, DELETE, TRUNCATE selalu ditolak.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_journal_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'Data jurnal bersifat append-only: % tidak diizinkan pada %.',
    TG_OP, TG_TABLE_NAME
    USING ERRCODE = '42501';
END;
$$;

CREATE TRIGGER trg_journal_entries_append_only
  BEFORE UPDATE OR DELETE ON public.journal_entries
  FOR EACH ROW EXECUTE FUNCTION public.fn_journal_append_only();
CREATE TRIGGER trg_journal_entries_no_truncate
  BEFORE TRUNCATE ON public.journal_entries
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_journal_append_only();

CREATE TRIGGER trg_journal_lines_append_only
  BEFORE UPDATE OR DELETE ON public.journal_lines
  FOR EACH ROW EXECUTE FUNCTION public.fn_journal_append_only();
CREATE TRIGGER trg_journal_lines_no_truncate
  BEFORE TRUNCATE ON public.journal_lines
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_journal_append_only();

-- Tanggal jurnal tidak boleh melebihi hari ini WIB (juga saat insert langsung).
CREATE OR REPLACE FUNCTION public.fn_journal_entry_date_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF NEW.entry_date IS NULL
     OR NEW.entry_date > (now() AT TIME ZONE 'Asia/Jakarta')::DATE THEN
    RAISE EXCEPTION 'Tanggal jurnal tidak valid atau melebihi hari ini (WIB).'
      USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_journal_entries_date_guard
  BEFORE INSERT ON public.journal_entries
  FOR EACH ROW EXECUTE FUNCTION public.fn_journal_entry_date_guard();

-- ---------------------------------------------------------------------------
-- 6. Constraint trigger DEFERRABLE INITIALLY DEFERRED: per entry minimal 2
--    baris dan SUM(debit)=SUM(credit) diperiksa saat COMMIT. Dua trigger
--    dipasang: pada journal_lines (per baris) dan journal_entries (agar
--    header tanpa baris pun ditolak). Keduanya memakai fungsi yang sama.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_journal_balance_check()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_entry_id UUID;
  v_count INTEGER;
  v_debit NUMERIC;
  v_credit NUMERIC;
BEGIN
  IF TG_TABLE_NAME = 'journal_lines' THEN
    IF TG_OP = 'DELETE' THEN
      v_entry_id := OLD.entry_id;
    ELSE
      v_entry_id := NEW.entry_id;
    END IF;
  ELSE
    v_entry_id := NEW.entry_id;
  END IF;

  SELECT count(*), COALESCE(SUM(debit), 0), COALESCE(SUM(credit), 0)
  INTO v_count, v_debit, v_credit
  FROM public.journal_lines
  WHERE entry_id = v_entry_id;

  IF v_count < 2 THEN
    RAISE EXCEPTION 'Jurnal % harus memiliki minimal 2 baris (saat ini %).',
      v_entry_id, v_count
      USING ERRCODE = '23514';
  END IF;
  IF v_debit <> v_credit THEN
    RAISE EXCEPTION 'Jurnal % tidak seimbang: debit % <> kredit %.',
      v_entry_id, v_debit, v_credit
      USING ERRCODE = '23514';
  END IF;
  RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER trg_journal_lines_balance
  AFTER INSERT OR UPDATE OR DELETE ON public.journal_lines
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.fn_journal_balance_check();

CREATE CONSTRAINT TRIGGER trg_journal_entries_balance
  AFTER INSERT ON public.journal_entries
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.fn_journal_balance_check();

-- ---------------------------------------------------------------------------
-- 7. Helper internal hasil galat, otorisasi baca keuangan, penomoran jurnal,
--    dan ringkasan entri.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_ledger_deny(
  p_code TEXT,
  p_message TEXT,
  p_data JSONB DEFAULT NULL
)
RETURNS JSONB
LANGUAGE sql
IMMUTABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT jsonb_build_object(
    'ok', false,
    'code', p_code,
    'message', p_message,
    'error', jsonb_build_object('code', p_code, 'message', p_message)
      || COALESCE(p_data, '{}'::JSONB)
  );
$$;

CREATE OR REPLACE FUNCTION public.fn_ledger_authorize(
  p_action TEXT,
  p_attempt JSONB DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID := auth.uid();
  v_role TEXT;
BEGIN
  IF v_actor IS NULL THEN
    RETURN public.fn_ledger_deny(
      'AUTH1',
      'Membutuhkan pengguna terautentikasi.',
      COALESCE(p_attempt, '{}'::JSONB) || jsonb_build_object('action', p_action)
    );
  END IF;

  SELECT p.role_code INTO v_role
  FROM public.profiles p
  WHERE p.user_id = v_actor AND p.is_active = true;

  IF v_role IS NULL THEN
    RETURN public.fn_ledger_deny(
      'AUTH1',
      'Profil tidak aktif atau tidak ditemukan.',
      COALESCE(p_attempt, '{}'::JSONB) || jsonb_build_object('action', p_action)
    );
  END IF;

  IF v_role NOT IN ('OWNER', 'ADMIN') THEN
    RETURN public.fn_ledger_deny(
      'AUTH2',
      'Hanya OWNER atau ADMIN yang boleh membaca data keuangan ini.',
      COALESCE(p_attempt, '{}'::JSONB) || jsonb_build_object(
        'action', p_action,
        'attempted_role', v_role,
        'required_role', 'MANAGER'
      )
    );
  END IF;

  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_journal_next_number()
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_period TEXT := to_char(
    clock_timestamp() AT TIME ZONE 'Asia/Jakarta', 'YYYYMM'
  );
  v_value INTEGER;
BEGIN
  INSERT INTO public.stock_document_counters (prefix, period, last_value)
  VALUES ('JRN', v_period, 1)
  ON CONFLICT (prefix, period)
  DO UPDATE SET last_value = public.stock_document_counters.last_value + 1
  RETURNING last_value INTO v_value;

  RETURN 'JRN-' || v_period || '-' || lpad(v_value::TEXT, 6, '0');
END;
$$;

-- Ringkasan satu entri jurnal (tanpa baris). NULL bila entry_id tidak ada.
-- Dipakai fn_journal_post/fn_journal_reverse, journal_get, dan journal_list.
CREATE OR REPLACE FUNCTION public.fn_journal_entry_summary(p_entry_id UUID)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT jsonb_build_object(
    'entry_id', e.entry_id,
    'journal_number', e.journal_number,
    'entry_date', e.entry_date,
    'posted_at', e.posted_at,
    'description', e.description,
    'source_type', e.source_type,
    'source_id', e.source_id,
    'source_event', e.source_event,
    'reverses_entry_id', e.reverses_entry_id,
    'posted_by', e.posted_by,
    'content_hash', e.content_hash,
    'total_debit', COALESCE((
      SELECT SUM(l.debit)::BIGINT FROM public.journal_lines l
      WHERE l.entry_id = e.entry_id
    ), 0),
    'total_credit', COALESCE((
      SELECT SUM(l.credit)::BIGINT FROM public.journal_lines l
      WHERE l.entry_id = e.entry_id
    ), 0),
    'total', COALESCE((
      SELECT SUM(l.debit)::BIGINT FROM public.journal_lines l
      WHERE l.entry_id = e.entry_id
    ), 0),
    'line_count', (
      SELECT count(*)::INT FROM public.journal_lines l
      WHERE l.entry_id = e.entry_id
    ),
    'is_reversed', EXISTS(
      SELECT 1 FROM public.journal_entries r
      WHERE r.reverses_entry_id = e.entry_id
    ),
    'is_reversal', e.reverses_entry_id IS NOT NULL,
    'reversal_entry_id', (
      SELECT r.entry_id FROM public.journal_entries r
      WHERE r.reverses_entry_id = e.entry_id
      ORDER BY r.journal_number LIMIT 1
    ),
    'reversal_journal_number', (
      SELECT r.journal_number FROM public.journal_entries r
      WHERE r.reverses_entry_id = e.entry_id
      ORDER BY r.journal_number LIMIT 1
    ),
    'reversed_entry_id', e.reverses_entry_id,
    'reverses_journal_number', (
      SELECT o.journal_number FROM public.journal_entries o
      WHERE o.entry_id = e.reverses_entry_id
    )
  )
  FROM public.journal_entries e
  WHERE e.entry_id = p_entry_id;
$$;

-- ---------------------------------------------------------------------------
-- 8. Inti posting jurnal INTERNAL (tanpa GRANT).
--    p_lines: [{ "account_code": "1100", "debit": 12500, "credit": 0 }, ...]
--    Kunci memo opsional dihilangkan bila tidak ada (tidak pernah null JSON).
--    Hash SHA-256 kanonik: entry_date, description, source_type, source_id,
--    source_event, dan baris terurut (account_code, debit, credit, memo).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_journal_post_internal(
  p_entry_date DATE,
  p_description TEXT,
  p_source_type TEXT,
  p_source_id UUID,
  p_source_event TEXT,
  p_lines JSONB,
  p_posted_by UUID,
  p_reverses_entry_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_today DATE := (now() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_description TEXT;
  v_source_type TEXT;
  v_source_event TEXT;
  v_line_count INTEGER;
  v_line JSONB;
  v_code TEXT;
  v_acc public.accounts%ROWTYPE;
  v_debit BIGINT;
  v_credit BIGINT;
  v_memo TEXT;
  v_total_debit BIGINT := 0;
  v_total_credit BIGINT := 0;
  v_norm_lines JSONB := '[]'::JSONB;
  v_norm_line JSONB;
  v_hash_lines JSONB;
  v_canonical JSONB;
  v_hash TEXT;
  v_existing public.journal_entries%ROWTYPE;
  v_entry_id UUID;
  v_journal_number TEXT;
  v_posted_at TIMESTAMPTZ;
  v_data JSONB;
  v_side TEXT;
  v_side_val JSONB;
  v_side_text TEXT;
  v_side_num NUMERIC;
  v_side_amount BIGINT;
  i INTEGER;
BEGIN
  -- Tanggal, deskripsi, sumber.
  IF p_entry_date IS NULL THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'Tanggal jurnal wajib diisi.',
      jsonb_build_object('entry_date', p_entry_date)
    );
  END IF;
  IF p_entry_date > v_today THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'Tanggal jurnal tidak boleh melebihi hari ini (WIB).',
      jsonb_build_object('entry_date', p_entry_date, 'today_wib', v_today)
    );
  END IF;

  v_description := btrim(COALESCE(p_description, ''));
  IF length(v_description) = 0 THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'Deskripsi jurnal wajib diisi.',
      jsonb_build_object('description', p_description)
    );
  END IF;

  v_source_type := upper(btrim(COALESCE(p_source_type, '')));
  IF v_source_type NOT IN (
    'SALE','SALE_RETURN','SALE_VOID','PURCHASE','SUPPLIER_PAYMENT',
    'PURCHASE_RETURN','RECEIVABLE_PAYMENT','CASH','STOCK_LOSS','EXPENSE',
    'CAPITAL','DRAWING','PAYROLL','MANUAL','REVERSAL'
  ) THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'source_type tidak valid.',
      jsonb_build_object('source_type', p_source_type)
    );
  END IF;

  v_source_event := upper(btrim(COALESCE(p_source_event, '')));
  IF length(v_source_event) = 0 THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'source_event wajib diisi.',
      jsonb_build_object('source_event', p_source_event)
    );
  END IF;

  IF p_posted_by IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.profiles p WHERE p.user_id = p_posted_by
  ) THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'posted_by tidak ditemukan.',
      jsonb_build_object('posted_by', p_posted_by)
    );
  END IF;

  IF p_reverses_entry_id IS NULL AND v_source_type = 'REVERSAL' THEN
    RETURN public.fn_ledger_deny(
      'JRN04', 'Jurnal pembalik hanya dapat dibuat melalui fn_journal_reverse.',
      jsonb_build_object('source_type', v_source_type)
    );
  END IF;
  IF p_reverses_entry_id IS NOT NULL AND v_source_type <> 'REVERSAL' THEN
    RETURN public.fn_ledger_deny(
      'JRN04', 'source_type jurnal pembalik harus REVERSAL.',
      jsonb_build_object('source_type', v_source_type)
    );
  END IF;

  -- Validasi baris.
  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' THEN
    RETURN public.fn_ledger_deny(
      'JRN02', 'p_lines harus berupa array JSON.',
      jsonb_build_object('lines', p_lines)
    );
  END IF;
  v_line_count := jsonb_array_length(p_lines);
  IF v_line_count < 2 THEN
    RETURN public.fn_ledger_deny(
      'JRN02', 'Jurnal harus memiliki minimal 2 baris.',
      jsonb_build_object('line_count', v_line_count)
    );
  END IF;

  FOR i IN 0 .. v_line_count - 1 LOOP
    v_line := p_lines -> i;
    IF jsonb_typeof(v_line) <> 'object' THEN
      RETURN public.fn_ledger_deny(
        'JRN02', format('Baris ke-%s harus berupa objek JSON.', i + 1),
        jsonb_build_object('line_no', i + 1)
      );
    END IF;

    IF NOT (v_line ? 'account_code')
       OR jsonb_typeof(v_line -> 'account_code') <> 'string' THEN
      RETURN public.fn_ledger_deny(
        'JRN02', format('account_code baris ke-%s wajib berupa teks.', i + 1),
        jsonb_build_object('line_no', i + 1)
      );
    END IF;
    v_code := btrim(v_line ->> 'account_code');
    IF length(v_code) = 0 THEN
      RETURN public.fn_ledger_deny(
        'JRN02', format('account_code baris ke-%s wajib diisi.', i + 1),
        jsonb_build_object('line_no', i + 1)
      );
    END IF;

    SELECT * INTO v_acc FROM public.accounts a WHERE a.code = v_code;
    IF NOT FOUND THEN
      RETURN public.fn_ledger_deny(
        'JRN02', format('Akun tidak ditemukan: %s (baris %s).', v_code, i + 1),
        jsonb_build_object('line_no', i + 1, 'account_code', v_code)
      );
    END IF;
    IF NOT v_acc.is_active THEN
      RETURN public.fn_ledger_deny(
        'JRN02', format('Akun nonaktif: %s (baris %s).', v_code, i + 1),
        jsonb_build_object('line_no', i + 1, 'account_code', v_code)
      );
    END IF;

    v_debit := 0;
    v_credit := 0;
    FOREACH v_side IN ARRAY ARRAY['debit', 'credit'] LOOP
      v_side_amount := 0;
      IF v_line ? v_side THEN
        v_side_val := v_line -> v_side;
        IF jsonb_typeof(v_side_val) <> 'number' THEN
          RETURN public.fn_ledger_deny(
            'JRN02',
            format('Nilai %s baris %s harus berupa bilangan bulat.', v_side, i + 1),
            jsonb_build_object('line_no', i + 1, 'field', v_side)
          );
        END IF;
        v_side_text := v_side_val #>> '{}';
        IF v_side_text !~ '^[0-9]+(\.[0-9]+)?$' THEN
          RETURN public.fn_ledger_deny(
            'JRN02',
            format('Nilai %s baris %s harus berupa bilangan bulat >= 0.', v_side, i + 1),
            jsonb_build_object('line_no', i + 1, 'field', v_side)
          );
        END IF;
        v_side_num := v_side_text::NUMERIC;
        IF v_side_num <> trunc(v_side_num)
           OR v_side_num < 0
           OR v_side_num > 9223372036854775807 THEN
          RETURN public.fn_ledger_deny(
            'JRN02',
            format('Nilai %s baris %s harus berupa bilangan bulat Rupiah >= 0.', v_side, i + 1),
            jsonb_build_object('line_no', i + 1, 'field', v_side)
          );
        END IF;
        v_side_amount := v_side_num::BIGINT;
      END IF;
      IF v_side = 'debit' THEN
        v_debit := v_side_amount;
      ELSE
        v_credit := v_side_amount;
      END IF;
    END LOOP;

    IF (v_debit > 0) = (v_credit > 0) THEN
      RETURN public.fn_ledger_deny(
        'JRN02',
        format('Baris %s harus memiliki tepat satu sisi debit atau kredit > 0.', i + 1),
        jsonb_build_object(
          'line_no', i + 1, 'debit', v_debit, 'credit', v_credit
        )
      );
    END IF;

    v_memo := NULL;
    IF v_line ? 'memo' THEN
      IF jsonb_typeof(v_line -> 'memo') NOT IN ('string', 'null') THEN
        RETURN public.fn_ledger_deny(
          'JRN02', format('memo baris %s harus berupa teks.', i + 1),
          jsonb_build_object('line_no', i + 1)
        );
      END IF;
      IF jsonb_typeof(v_line -> 'memo') = 'string' THEN
        v_memo := NULLIF(btrim(v_line ->> 'memo'), '');
      END IF;
    END IF;

    v_total_debit := v_total_debit + v_debit;
    v_total_credit := v_total_credit + v_credit;

    v_norm_line := jsonb_build_object(
      'line_no', i + 1,
      'account_id', v_acc.account_id,
      'account_code', v_acc.code,
      'debit', v_debit,
      'credit', v_credit
    );
    IF v_memo IS NOT NULL THEN
      v_norm_line := v_norm_line || jsonb_build_object('memo', v_memo);
    END IF;
    v_norm_lines := v_norm_lines || jsonb_build_array(v_norm_line);
  END LOOP;

  IF v_total_debit <> v_total_credit THEN
    RETURN public.fn_ledger_deny(
      'JRN01',
      format('Jurnal tidak seimbang: debit %s <> kredit %s.',
        v_total_debit, v_total_credit),
      jsonb_build_object(
        'total_debit', v_total_debit, 'total_credit', v_total_credit
      )
    );
  END IF;

  -- Hash kanonik (baris terurut; memo null tidak disertakan).
  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'account_code', x ->> 'account_code',
      'debit', (x ->> 'debit')::BIGINT,
      'credit', (x ->> 'credit')::BIGINT
    )
    || CASE WHEN x ? 'memo'
            THEN jsonb_build_object('memo', x ->> 'memo')
            ELSE '{}'::JSONB END
    ORDER BY x ->> 'account_code',
             (x ->> 'debit')::BIGINT,
             (x ->> 'credit')::BIGINT,
             COALESCE(x ->> 'memo', '')
  ), '[]'::JSONB)
  INTO v_hash_lines
  FROM jsonb_array_elements(v_norm_lines) AS x;

  v_canonical := jsonb_build_object(
    'entry_date', to_char(p_entry_date, 'YYYY-MM-DD'),
    'description', v_description,
    'source_type', v_source_type,
    'source_id', COALESCE(p_source_id::TEXT, ''),
    'source_event', v_source_event,
    'lines', v_hash_lines
  );
  v_hash := pg_catalog.encode(
    pg_catalog.sha256(pg_catalog.convert_to(v_canonical::TEXT, 'UTF8')),
    'hex'
  );

  -- Idempotensi kunci sumber (hanya bila source_id tidak NULL).
  IF p_source_id IS NOT NULL THEN
    PERFORM pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtext(
        'ledger_source:' || v_source_type || ':' || p_source_id::TEXT
        || ':' || v_source_event
      )
    );
    SELECT * INTO v_existing
    FROM public.journal_entries e
    WHERE e.source_type = v_source_type
      AND e.source_id = p_source_id
      AND e.source_event = v_source_event;
    IF FOUND THEN
      IF v_existing.content_hash = v_hash THEN
        v_data := public.fn_journal_entry_summary(v_existing.entry_id)
          || jsonb_build_object('already_posted', true);
        RETURN public.fn_foundation_result_ok(v_data);
      END IF;
      RETURN public.fn_ledger_deny(
        'JRN05',
        'Kunci sumber sudah dipakai dengan isi jurnal yang berbeda.',
        jsonb_build_object(
          'existing_entry_id', v_existing.entry_id,
          'existing_journal_number', v_existing.journal_number
        )
      );
    END IF;
  END IF;

  v_entry_id := gen_random_uuid();
  v_journal_number := public.fn_journal_next_number();

  INSERT INTO public.journal_entries (
    entry_id, journal_number, entry_date, description, source_type,
    source_id, source_event, reverses_entry_id, posted_by, content_hash
  ) VALUES (
    v_entry_id, v_journal_number, p_entry_date, v_description, v_source_type,
    p_source_id, v_source_event, p_reverses_entry_id, p_posted_by, v_hash
  )
  RETURNING posted_at INTO v_posted_at;

  FOR i IN 0 .. jsonb_array_length(v_norm_lines) - 1 LOOP
    v_norm_line := v_norm_lines -> i;
    INSERT INTO public.journal_lines (
      entry_id, line_no, account_id, debit, credit, memo
    ) VALUES (
      v_entry_id,
      (v_norm_line ->> 'line_no')::INT,
      (v_norm_line ->> 'account_id')::UUID,
      (v_norm_line ->> 'debit')::BIGINT,
      (v_norm_line ->> 'credit')::BIGINT,
      CASE WHEN v_norm_line ? 'memo' THEN v_norm_line ->> 'memo' ELSE NULL END
    );
  END LOOP;

  v_data := public.fn_journal_entry_summary(v_entry_id)
    || jsonb_build_object('already_posted', false);
  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 9. Fungsi posting publik internal (TETAP tanpa GRANT): dipanggil dari RPC
--    transaksi lain (9b) atau verifier sebagai owner/superuser.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_journal_post(
  p_entry_date DATE,
  p_description TEXT,
  p_source_type TEXT,
  p_source_id UUID,
  p_source_event TEXT,
  p_lines JSONB,
  p_posted_by UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RETURN public.fn_journal_post_internal(
    p_entry_date, p_description, p_source_type, p_source_id,
    p_source_event, p_lines, p_posted_by, NULL
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_journal_reverse(
  p_entry_id UUID,
  p_reason TEXT,
  p_entry_date DATE DEFAULT NULL,
  p_posted_by UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_today DATE := (now() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_reason TEXT := btrim(COALESCE(p_reason, ''));
  v_original public.journal_entries%ROWTYPE;
  v_entry_date DATE;
  v_lines JSONB;
BEGIN
  IF p_entry_id IS NULL THEN
    RETURN public.fn_ledger_deny(
      'JRN04', 'entry_id jurnal yang akan dibalik wajib diisi.',
      jsonb_build_object('entry_id', p_entry_id)
    );
  END IF;
  IF length(v_reason) = 0 OR length(v_reason) > 500 THEN
    RETURN public.fn_ledger_deny(
      'JRN04', 'Alasan pembalikan wajib diisi (1-500 karakter).',
      jsonb_build_object('entry_id', p_entry_id)
    );
  END IF;
  IF p_entry_date IS NOT NULL AND p_entry_date > v_today THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'Tanggal jurnal tidak boleh melebihi hari ini (WIB).',
      jsonb_build_object('entry_date', p_entry_date, 'today_wib', v_today)
    );
  END IF;

  SELECT * INTO v_original
  FROM public.journal_entries e
  WHERE e.entry_id = p_entry_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RETURN public.fn_ledger_deny(
      'JRN04', 'Jurnal yang akan dibalik tidak ditemukan.',
      jsonb_build_object('entry_id', p_entry_id)
    );
  END IF;
  IF v_original.reverses_entry_id IS NOT NULL THEN
    RETURN public.fn_ledger_deny(
      'JRN04', 'Jurnal pembalik tidak dapat dibalik lagi.',
      jsonb_build_object(
        'entry_id', p_entry_id,
        'reverses_entry_id', v_original.reverses_entry_id
      )
    );
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.journal_entries r
    WHERE r.reverses_entry_id = p_entry_id
  ) THEN
    RETURN public.fn_ledger_deny(
      'JRN04', 'Jurnal ini sudah pernah dibalik.',
      jsonb_build_object('entry_id', p_entry_id)
    );
  END IF;

  v_entry_date := COALESCE(p_entry_date, v_today);

  SELECT jsonb_agg(
    jsonb_build_object(
      'account_code', a.code,
      'debit', l.credit,
      'credit', l.debit
    )
    || CASE WHEN l.memo IS NOT NULL
            THEN jsonb_build_object('memo', l.memo)
            ELSE '{}'::JSONB END
    ORDER BY l.line_no
  )
  INTO v_lines
  FROM public.journal_lines l
  JOIN public.accounts a ON a.account_id = l.account_id
  WHERE l.entry_id = p_entry_id;

  IF v_lines IS NULL OR jsonb_array_length(v_lines) < 2 THEN
    RETURN public.fn_ledger_deny(
      'JRN04', 'Jurnal asli tidak memiliki baris yang dapat dibalik.',
      jsonb_build_object('entry_id', p_entry_id)
    );
  END IF;

  RETURN public.fn_journal_post_internal(
    v_entry_date,
    'Pembalikan ' || v_original.journal_number || ': ' || v_reason,
    'REVERSAL',
    p_entry_id,
    'REVERSAL',
    v_lines,
    p_posted_by,
    p_entry_id
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 10. RPC baca publik OWNER/ADMIN (kasir AUTH2). Semua STABLE, read-only.
-- ---------------------------------------------------------------------------

-- account_list(p_include_inactive BOOLEAN DEFAULT false) -> JSONB
-- Sukses: { ok:true, data:{ items:[{ account_id, code, name, account_type,
--          normal_balance, is_system, is_active, created_at }], total,
--          include_inactive } }
-- Gagal: { ok:false, code, message, error } (AUTH1/AUTH2).
CREATE OR REPLACE FUNCTION public.account_list(
  p_include_inactive BOOLEAN DEFAULT false
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_data JSONB;
BEGIN
  v_denial := public.fn_ledger_authorize(
    'account_list',
    jsonb_build_object('include_inactive', p_include_inactive)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'account_id', a.account_id,
        'code', a.code,
        'name', a.name,
        'account_type', a.account_type,
        'normal_balance', a.normal_balance,
        'is_system', a.is_system,
        'is_active', a.is_active,
        'created_at', a.created_at
      ) ORDER BY a.code)
      FROM public.accounts a
      WHERE COALESCE(p_include_inactive, false) OR a.is_active
    ), '[]'::JSONB),
    'total', (
      SELECT count(*)::INT FROM public.accounts a
      WHERE COALESCE(p_include_inactive, false) OR a.is_active
    ),
    'include_inactive', COALESCE(p_include_inactive, false)
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- journal_list(p_from, p_to, p_source_type, p_account_code, p_limit, p_offset)
-- Filter opsional NULL; tanggal inklusif entry_date; p_limit 1..200 (MD02),
-- p_offset >= 0 (MD02); urut entry_date DESC lalu journal_number DESC.
-- Sukses: { ok:true, data:{ items:[ringkasan jurnal:
--   entry_id, journal_number, entry_date, posted_at, description,
--   source_type, source_id, source_event, reverses_entry_id, posted_by,
--   content_hash, total_debit, total_credit, total, line_count,
--   is_reversed, is_reversal, reversal_entry_id, reversal_journal_number,
--   reversed_entry_id, reverses_journal_number ],
--   total, limit, offset } }
CREATE OR REPLACE FUNCTION public.journal_list(
  p_from DATE DEFAULT NULL,
  p_to DATE DEFAULT NULL,
  p_source_type TEXT DEFAULT NULL,
  p_account_code TEXT DEFAULT NULL,
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'journal_list';
  v_denial JSONB;
  v_source_type TEXT;
  v_account_code TEXT;
  v_data JSONB;
BEGIN
  v_denial := public.fn_ledger_authorize(
    v_action,
    jsonb_build_object(
      'from', p_from, 'to', p_to, 'source_type', p_source_type,
      'account_code', p_account_code, 'limit', p_limit, 'offset', p_offset
    )
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_ledger_deny(
      'MD02', 'limit harus 1-200 dan offset harus >= 0.',
      jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;
  IF p_from IS NOT NULL AND p_to IS NOT NULL AND p_from > p_to THEN
    RETURN public.fn_ledger_deny(
      'MD02', 'Rentang tanggal tidak valid: p_from melebihi p_to.',
      jsonb_build_object('from', p_from, 'to', p_to)
    );
  END IF;

  v_source_type := NULLIF(upper(btrim(COALESCE(p_source_type, ''))), '');
  v_account_code := NULLIF(btrim(COALESCE(p_account_code, '')), '');

  WITH filtered AS (
    SELECT e.entry_id, e.entry_date, e.journal_number
    FROM public.journal_entries e
    WHERE (p_from IS NULL OR e.entry_date >= p_from)
      AND (p_to IS NULL OR e.entry_date <= p_to)
      AND (v_source_type IS NULL OR e.source_type = v_source_type)
      AND (v_account_code IS NULL OR EXISTS (
        SELECT 1
        FROM public.journal_lines l
        JOIN public.accounts a ON a.account_id = l.account_id
        WHERE l.entry_id = e.entry_id AND a.code = v_account_code
      ))
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY entry_date DESC, journal_number DESC
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(
        public.fn_journal_entry_summary(pg.entry_id)
        ORDER BY pg.entry_date DESC, pg.journal_number DESC
      )
      FROM page pg
    ), '[]'::JSONB),
    'total', (SELECT count(*)::INT FROM filtered),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- journal_get(p_entry_id UUID) -> JSONB
-- Sukses: { ok:true, data:{ ...ringkasan jurnal (field sama journal_list),
--   lines:[{ line_id, line_no, account_id, account_code, account_name,
--            debit, credit [, memo bila tidak NULL] }] } }
-- Gagal: MD02 (entry_id NULL), MD03 (tidak ditemukan), AUTH1/AUTH2.
CREATE OR REPLACE FUNCTION public.journal_get(
  p_entry_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_summary JSONB;
  v_lines JSONB;
  v_data JSONB;
BEGIN
  v_denial := public.fn_ledger_authorize(
    'journal_get', jsonb_build_object('entry_id', p_entry_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_entry_id IS NULL THEN
    RETURN public.fn_ledger_deny(
      'MD02', 'entry_id wajib diisi.',
      jsonb_build_object('entry_id', p_entry_id)
    );
  END IF;

  v_summary := public.fn_journal_entry_summary(p_entry_id);
  IF v_summary IS NULL THEN
    RETURN public.fn_ledger_deny(
      'MD03', 'Jurnal tidak ditemukan.',
      jsonb_build_object('entry_id', p_entry_id)
    );
  END IF;

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'line_id', l.line_id,
      'line_no', l.line_no,
      'account_id', l.account_id,
      'account_code', a.code,
      'account_name', a.name,
      'debit', l.debit,
      'credit', l.credit
    )
    || CASE WHEN l.memo IS NOT NULL
            THEN jsonb_build_object('memo', l.memo)
            ELSE '{}'::JSONB END
    ORDER BY l.line_no
  ), '[]'::JSONB)
  INTO v_lines
  FROM public.journal_lines l
  JOIN public.accounts a ON a.account_id = l.account_id
  WHERE l.entry_id = p_entry_id;

  v_data := v_summary || jsonb_build_object('lines', v_lines);
  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- account_ledger(p_account_code, p_from, p_to, p_limit, p_offset) -> JSONB
-- Buku besar satu akun; saldo awal = mutasi entry_date < p_from; saldo
-- berjalan menurut normal_balance akun; saldo akhir & total periode dihitung
-- atas seluruh rentang p_from..p_to (tidak terpengaruh halaman limit/offset).
-- Sukses: { ok:true, data:{ account_id, account_code, account_name,
--   account_type, normal_balance, from, to, opening_balance, closing_balance,
--   period_debit, period_credit, total, limit, offset,
--   items:[{ entry_id, journal_number, entry_date, description, line_no,
--            debit, credit, running_balance [, memo] }] } }
-- Gagal: MD02 (parameter/rentang/limit salah), MD03 (akun tidak ditemukan),
-- AUTH1/AUTH2.
CREATE OR REPLACE FUNCTION public.account_ledger(
  p_account_code TEXT,
  p_from DATE,
  p_to DATE,
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'account_ledger';
  v_denial JSONB;
  v_code TEXT;
  v_acc public.accounts%ROWTYPE;
  v_opening BIGINT := 0;
  v_data JSONB;
BEGIN
  v_denial := public.fn_ledger_authorize(
    v_action,
    jsonb_build_object(
      'account_code', p_account_code, 'from', p_from, 'to', p_to,
      'limit', p_limit, 'offset', p_offset
    )
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_code := btrim(COALESCE(p_account_code, ''));
  IF length(v_code) = 0 THEN
    RETURN public.fn_ledger_deny(
      'MD02', 'account_code wajib diisi.',
      jsonb_build_object('account_code', p_account_code)
    );
  END IF;
  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_ledger_deny(
      'MD02', 'limit harus 1-200 dan offset harus >= 0.',
      jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;
  IF p_from IS NULL OR p_to IS NULL THEN
    RETURN public.fn_ledger_deny(
      'MD02', 'p_from dan p_to wajib diisi.',
      jsonb_build_object('from', p_from, 'to', p_to)
    );
  END IF;
  IF p_from > p_to THEN
    RETURN public.fn_ledger_deny(
      'MD02', 'Rentang tanggal tidak valid: p_from melebihi p_to.',
      jsonb_build_object('from', p_from, 'to', p_to)
    );
  END IF;

  SELECT * INTO v_acc FROM public.accounts a WHERE a.code = v_code;
  IF NOT FOUND THEN
    RETURN public.fn_ledger_deny(
      'MD03', 'Akun tidak ditemukan.',
      jsonb_build_object('account_code', v_code)
    );
  END IF;

  SELECT COALESCE(SUM(
    CASE WHEN v_acc.normal_balance = 'DEBIT'
         THEN l.debit - l.credit
         ELSE l.credit - l.debit END
  ), 0)::BIGINT
  INTO v_opening
  FROM public.journal_lines l
  JOIN public.journal_entries e ON e.entry_id = l.entry_id
  WHERE l.account_id = v_acc.account_id
    AND e.entry_date < p_from;

  WITH range_lines AS (
    SELECT
      e.entry_id,
      e.journal_number,
      e.entry_date,
      e.description,
      l.line_no,
      l.debit,
      l.credit,
      l.memo,
      CASE WHEN v_acc.normal_balance = 'DEBIT'
           THEN l.debit - l.credit
           ELSE l.credit - l.debit END AS delta
    FROM public.journal_lines l
    JOIN public.journal_entries e ON e.entry_id = l.entry_id
    WHERE l.account_id = v_acc.account_id
      AND e.entry_date >= p_from
      AND e.entry_date <= p_to
  ),
  with_balance AS (
    SELECT
      r.*,
      (v_opening + SUM(r.delta) OVER (
        ORDER BY r.entry_date ASC, r.journal_number ASC, r.line_no ASC
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
      ))::BIGINT AS running_balance
    FROM range_lines r
  ),
  page AS (
    SELECT * FROM with_balance
    ORDER BY entry_date ASC, journal_number ASC, line_no ASC
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'account_id', v_acc.account_id,
    'account_code', v_acc.code,
    'account_name', v_acc.name,
    'account_type', v_acc.account_type,
    'normal_balance', v_acc.normal_balance,
    'from', p_from,
    'to', p_to,
    'opening_balance', v_opening,
    'closing_balance', (
      v_opening + COALESCE((SELECT SUM(delta) FROM with_balance), 0)
    )::BIGINT,
    'period_debit', COALESCE((
      SELECT SUM(debit)::BIGINT FROM with_balance
    ), 0),
    'period_credit', COALESCE((
      SELECT SUM(credit)::BIGINT FROM with_balance
    ), 0),
    'total', (SELECT count(*)::INT FROM with_balance),
    'limit', p_limit,
    'offset', p_offset,
    'items', COALESCE((
      SELECT jsonb_agg(
        jsonb_build_object(
          'entry_id', pg.entry_id,
          'journal_number', pg.journal_number,
          'entry_date', pg.entry_date,
          'description', pg.description,
          'line_no', pg.line_no,
          'debit', pg.debit,
          'credit', pg.credit,
          'running_balance', pg.running_balance
        )
        || CASE WHEN pg.memo IS NOT NULL
                THEN jsonb_build_object('memo', pg.memo)
                ELSE '{}'::JSONB END
        ORDER BY pg.entry_date ASC, pg.journal_number ASC, pg.line_no ASC
      )
      FROM page pg
    ), '[]'::JSONB)
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- trial_balance(p_as_of DATE DEFAULT NULL) -> JSONB
-- Neraca saldo per tanggal (inklusif); p_as_of NULL = hari ini WIB.
-- Sukses: { ok:true, data:{ as_of,
--   items:[{ account_id, account_code, account_name, account_type,
--            normal_balance, total_debit, total_credit, balance }],
--   total_debit, total_credit, balanced } }
-- balance menurut normal_balance akun; balanced = total_debit=total_credit.
CREATE OR REPLACE FUNCTION public.trial_balance(
  p_as_of DATE DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_denial JSONB;
  v_as_of DATE;
  v_data JSONB;
BEGIN
  v_denial := public.fn_ledger_authorize(
    'trial_balance', jsonb_build_object('as_of', p_as_of)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_as_of := COALESCE(
    p_as_of, (now() AT TIME ZONE 'Asia/Jakarta')::DATE
  );

  WITH lines_up_to AS (
    SELECT l.account_id, l.debit, l.credit
    FROM public.journal_lines l
    JOIN public.journal_entries e ON e.entry_id = l.entry_id
    WHERE e.entry_date <= v_as_of
  ),
  totals AS (
    SELECT
      a.account_id,
      a.code,
      a.name,
      a.account_type,
      a.normal_balance,
      COALESCE(SUM(lu.debit), 0)::BIGINT AS total_debit,
      COALESCE(SUM(lu.credit), 0)::BIGINT AS total_credit,
      CASE WHEN a.normal_balance = 'DEBIT'
           THEN (COALESCE(SUM(lu.debit), 0) - COALESCE(SUM(lu.credit), 0))::BIGINT
           ELSE (COALESCE(SUM(lu.credit), 0) - COALESCE(SUM(lu.debit), 0))::BIGINT
      END AS balance
    FROM public.accounts a
    LEFT JOIN lines_up_to lu ON lu.account_id = a.account_id
    GROUP BY a.account_id, a.code, a.name, a.account_type, a.normal_balance
  )
  SELECT jsonb_build_object(
    'as_of', v_as_of,
    'items', COALESCE(jsonb_agg(
      jsonb_build_object(
        'account_id', t.account_id,
        'account_code', t.code,
        'account_name', t.name,
        'account_type', t.account_type,
        'normal_balance', t.normal_balance,
        'total_debit', t.total_debit,
        'total_credit', t.total_credit,
        'balance', t.balance
      ) ORDER BY t.code
    ), '[]'::JSONB),
    'total_debit', COALESCE(SUM(t.total_debit), 0)::BIGINT,
    'total_credit', COALESCE(SUM(t.total_credit), 0)::BIGINT,
    'balanced', COALESCE(SUM(t.total_debit), 0) = COALESCE(SUM(t.total_credit), 0)
  ) INTO v_data
  FROM totals t;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 11. RLS ENABLE+FORCE; SELECT langsung hanya OWNER/ADMIN; tanpa GRANT tulis.
-- ---------------------------------------------------------------------------
ALTER TABLE public.accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounts FORCE ROW LEVEL SECURITY;
ALTER TABLE public.journal_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.journal_entries FORCE ROW LEVEL SECURITY;
ALTER TABLE public.journal_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.journal_lines FORCE ROW LEVEL SECURITY;

CREATE POLICY accounts_select_owner_admin ON public.accounts
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

CREATE POLICY journal_entries_select_owner_admin ON public.journal_entries
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

CREATE POLICY journal_lines_select_owner_admin ON public.journal_lines
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

REVOKE ALL ON TABLE public.accounts, public.journal_entries, public.journal_lines
  FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE public.accounts, public.journal_entries, public.journal_lines
  TO authenticated;

-- ---------------------------------------------------------------------------
-- 12. ACL fungsi internal: TIDAK ada GRANT ke siapa pun.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_accounts_guard()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_journal_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_journal_entry_date_guard()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_journal_balance_check()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_ledger_deny(TEXT, TEXT, JSONB)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_ledger_authorize(TEXT, JSONB)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_journal_next_number()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_journal_entry_summary(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_journal_post_internal(
  DATE, TEXT, TEXT, UUID, TEXT, JSONB, UUID, UUID
) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_journal_post(
  DATE, TEXT, TEXT, UUID, TEXT, JSONB, UUID
) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_journal_reverse(UUID, TEXT, DATE, UUID)
  FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 13. ACL RPC baca publik: hanya authenticated (peran ditegakkan di dalam).
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.account_list(BOOLEAN)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.account_list(BOOLEAN) TO authenticated;

REVOKE ALL ON FUNCTION public.journal_list(
  DATE, DATE, TEXT, TEXT, INTEGER, INTEGER
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.journal_list(
  DATE, DATE, TEXT, TEXT, INTEGER, INTEGER
) TO authenticated;

REVOKE ALL ON FUNCTION public.journal_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.journal_get(UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.account_ledger(
  TEXT, DATE, DATE, INTEGER, INTEGER
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.account_ledger(
  TEXT, DATE, DATE, INTEGER, INTEGER
) TO authenticated;

REVOKE ALL ON FUNCTION public.trial_balance(DATE)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.trial_balance(DATE) TO authenticated;
