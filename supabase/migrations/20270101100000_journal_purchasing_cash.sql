-- ============================================================================
-- 20270101100000_journal_purchasing_cash.sql
-- Tahap 9b-2: jurnal otomatis PEMBELIAN, BAYAR SUPPLIER, RETUR SUPPLIER,
-- dan KAS LACI (database saja, TANPA UI) + backfill data lama.
--
-- Tidak mengubah migration lama dan tidak mengubah isi RPC lama. Jurnal
-- dibangun lewat TRIGGER yang memanggil builder internal, yang selanjutnya
-- menuliskan lewat fn_journal_post / fn_journal_reverse (validasi tanggal
-- WIB, akun aktif, keseimbangan, idempotensi kunci sumber).
--
-- Cakupan:
--   1. Perluas journal_entries.source_type CHECK (+ fn_journal_post_internal
--      validasi) dengan CASH_MOVEMENT dan CASH_SESSION.
--   2. Empat builder internal per peristiwa (SECURITY DEFINER, tanpa GRANT):
--      fn_jrn_post_purchase, fn_jrn_post_supplier_payment,
--      fn_jrn_post_purchase_return, fn_jrn_post_cash_movement,
--      fn_jrn_post_cash_session_close. Semua idempoten lewat kunci sumber
--      fn_journal_post.
--   3. Constraint trigger AFTER INSERT DEFERRABLE INITIALLY DEFERRED pada
--      purchases, supplier_payments, purchase_returns, cash_movements (hanya
--      kind OPENING_FLOAT/FLOAT_ADDITION/EXPENSE; kind lain dilewati) dan
--      constraint trigger AFTER UPDATE DEFERRABLE INITIALLY DEFERRED pada
--      cash_sessions khusus transisi ke CLOSED. Kegagalan jurnal membatalkan
--      transaksi sumber secara atomik.
--   4. fn_journal_backfill_purchasing_cash: posting jurnal seluruh transaksi
--      lama yang belum punya jurnal (idempoten, urut waktu) + pemanggilan
--      sekali di akhir migration.
--   5. REVOKE ALL semua fungsi baru dari PUBLIC/anon/authenticated/service_role.
--
-- Aturan jurnal (mengikuti kode sumber yang berlaku):
--   PURCHASE       Dr 1200=total, Cr 2100=total; tanggal purchase_date;
--                  posted_by created_by; event POSTED.
--   SUPPLIER_PAYMENT Dr 2100=amount; Cr 1110 (CASH) / 1120 (TRANSFER);
--                  tanggal paid_at WIB; posted_by created_by; satu jurnal
--                  per baris pembayaran; event POSTED.
--   PURCHASE_RETURN Cr 1200=total_value; Dr 2100=payable_reduction;
--                  Dr 1110=refund_received (Kas Utama, asumsi, tidak ada
--                  kolom metode); tanggal returned_at WIB; posted_by
--                  returned_by; event POSTED.
--   CASH_MOVEMENT OPENING_FLOAT/FLOAT_ADDITION: Dr 1100=amount, Cr 1110=amount;
--                  EXPENSE: Dr 6100=amount, Cr 1100=amount; tanggal created_at
--                  WIB; posted_by created_by; event POSTED. Kind SALE_CASH,
--                  RECEIVABLE_CASH, REFUND_CASH dilewati (sudah dari 9b-1).
--   CASH_SESSION CLOSED: diff<0 Dr 5300=|diff| Cr 1100=|diff|;
--                  diff>0 Dr 1100=diff Cr 5300=diff; setor laci
--                  Dr 1110=counted_amount Cr 1100=counted_amount;
--                  tanggal closed_at WIB; posted_by closed_by; event CLOSED.
-- Baris bernilai 0 tidak dibuat.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 0. Perluas daftar source_type yang diizinkan (CHECK constraint lama tidak
--    boleh diedit -> DROP lalu ADD dengan daftar baru).
-- ---------------------------------------------------------------------------
ALTER TABLE public.journal_entries
  DROP CONSTRAINT IF EXISTS journal_entries_source_type_check;

ALTER TABLE public.journal_entries
  ADD CONSTRAINT journal_entries_source_type_check
    CHECK (source_type IN (
      'SALE','SALE_RETURN','SALE_VOID','PURCHASE','SUPPLIER_PAYMENT',
      'PURCHASE_RETURN','RECEIVABLE_PAYMENT','CASH','STOCK_LOSS','EXPENSE',
      'CAPITAL','DRAWING','PAYROLL','MANUAL','REVERSAL',
      'CASH_MOVEMENT','CASH_SESSION'
    ));

-- ---------------------------------------------------------------------------
-- 1. CREATE OR REPLACE fn_journal_post_internal (salin definisi asli dari
--    20261230100000_ledger_foundation.sql, hanya daftar source_type yang
--    diperluas dengan CASH_MOVEMENT dan CASH_SESSION).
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
    'CAPITAL','DRAWING','PAYROLL','MANUAL','REVERSAL',
    'CASH_MOVEMENT','CASH_SESSION'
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
-- 2. Builder internal per peristiwa (idempoten lewat kunci sumber).
-- ---------------------------------------------------------------------------
-- 2a. PURCHASE: Dr 1200=total, Cr 2100=total; tanggal purchase_date;
--     posted_by created_by; event POSTED.
CREATE OR REPLACE FUNCTION public.fn_jrn_post_purchase(p_purchase_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_p public.purchases%ROWTYPE;
  v_lines JSONB := '[]'::JSONB;
  v_entry_date DATE;
BEGIN
  IF p_purchase_id IS NULL THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'purchase_id wajib diisi.',
      jsonb_build_object('purchase_id', p_purchase_id)
    );
  END IF;

  SELECT * INTO v_p FROM public.purchases WHERE id = p_purchase_id;
  IF NOT FOUND THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'Pembelian tidak ditemukan.',
      jsonb_build_object('purchase_id', p_purchase_id)
    );
  END IF;

  IF v_p.total > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1200', 'debit', v_p.total, 'credit', 0
    ));
  END IF;
  IF v_p.total > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '2100', 'debit', 0, 'credit', v_p.total
    ));
  END IF;

  v_entry_date := v_p.purchase_date;

  RETURN public.fn_journal_post(
    v_entry_date,
    'Pembelian ' || v_p.doc_number,
    'PURCHASE',
    v_p.id,
    'POSTED',
    v_lines,
    v_p.created_by
  );
END;
$$;

-- 2b. SUPPLIER_PAYMENT: Dr 2100=amount; Cr 1110 (CASH) / 1120 (TRANSFER);
--     tanggal paid_at WIB; posted_by created_by; event POSTED.
CREATE OR REPLACE FUNCTION public.fn_jrn_post_supplier_payment(p_payment_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_sp public.supplier_payments%ROWTYPE;
  v_purchase public.purchases%ROWTYPE;
  v_lines JSONB;
  v_entry_date DATE;
  v_desc TEXT;
BEGIN
  IF p_payment_id IS NULL THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'supplier_payment_id wajib diisi.',
      jsonb_build_object('supplier_payment_id', p_payment_id)
    );
  END IF;

  SELECT * INTO v_sp FROM public.supplier_payments WHERE id = p_payment_id;
  IF NOT FOUND THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'Pembayaran supplier tidak ditemukan.',
      jsonb_build_object('supplier_payment_id', p_payment_id)
    );
  END IF;

  SELECT * INTO v_purchase FROM public.purchases WHERE id = v_sp.purchase_id;
  v_desc := 'Pembayaran supplier';
  IF FOUND AND v_purchase.doc_number IS NOT NULL THEN
    v_desc := v_desc || ' ' || v_purchase.doc_number;
  END IF;

  v_lines := jsonb_build_array(
    jsonb_build_object('account_code', '2100', 'debit', v_sp.amount, 'credit', 0),
    jsonb_build_object(
      'account_code', CASE WHEN v_sp.method = 'CASH' THEN '1110' ELSE '1120' END,
      'debit', 0, 'credit', v_sp.amount
    )
  );

  v_entry_date := (v_sp.paid_at AT TIME ZONE 'Asia/Jakarta')::DATE;

  RETURN public.fn_journal_post(
    v_entry_date,
    v_desc,
    'SUPPLIER_PAYMENT',
    v_sp.id,
    'POSTED',
    v_lines,
    v_sp.created_by
  );
END;
$$;

-- 2c. PURCHASE_RETURN: Cr 1200=total_value; Dr 2100=payable_reduction;
--     Dr 1110=refund_received (Kas Utama, asumsi; tidak ada kolom metode);
--     tanggal returned_at WIB; posted_by returned_by; event POSTED.
CREATE OR REPLACE FUNCTION public.fn_jrn_post_purchase_return(p_return_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_pr public.purchase_returns%ROWTYPE;
  v_lines JSONB := '[]'::JSONB;
  v_entry_date DATE;
BEGIN
  IF p_return_id IS NULL THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'purchase_return_id wajib diisi.',
      jsonb_build_object('purchase_return_id', p_return_id)
    );
  END IF;

  SELECT * INTO v_pr FROM public.purchase_returns WHERE id = p_return_id;
  IF NOT FOUND THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'Retur supplier tidak ditemukan.',
      jsonb_build_object('purchase_return_id', p_return_id)
    );
  END IF;

  IF v_pr.payable_reduction > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '2100', 'debit', v_pr.payable_reduction, 'credit', 0
    ));
  END IF;
  IF v_pr.refund_received > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1110', 'debit', v_pr.refund_received, 'credit', 0
    ));
  END IF;
  IF v_pr.total_value > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1200', 'debit', 0, 'credit', v_pr.total_value
    ));
  END IF;

  v_entry_date := (v_pr.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE;

  RETURN public.fn_journal_post(
    v_entry_date,
    'Retur supplier ' || v_pr.return_number,
    'PURCHASE_RETURN',
    v_pr.id,
    'POSTED',
    v_lines,
    v_pr.returned_by
  );
END;
$$;

-- 2d. CASH_MOVEMENT: hanya kind OPENING_FLOAT/FLOAT_ADDITION/EXPENSE.
--     OPENING_FLOAT/FLOAT_ADDITION: Dr 1100=amount, Cr 1110=amount.
--     EXPENSE: Dr 6100=amount, Cr 1100=amount (memo boleh memuat category).
--     Kind SALE_CASH/RECEIVABLE_CASH/REFUND_CASH dilewati (sudah dari 9b-1);
--     tanggal created_at WIB; posted_by created_by; event POSTED.
CREATE OR REPLACE FUNCTION public.fn_jrn_post_cash_movement(p_movement_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_cm public.cash_movements%ROWTYPE;
  v_lines JSONB := '[]'::JSONB;
  v_entry_date DATE;
  v_desc TEXT;
  v_memo TEXT;
BEGIN
  IF p_movement_id IS NULL THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'cash_movement_id wajib diisi.',
      jsonb_build_object('cash_movement_id', p_movement_id)
    );
  END IF;

  SELECT * INTO v_cm FROM public.cash_movements WHERE id = p_movement_id;
  IF NOT FOUND THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'Pergerakan kas tidak ditemukan.',
      jsonb_build_object('cash_movement_id', p_movement_id)
    );
  END IF;

  -- Hanya tiga kind yang dijurnal di Tahap 9b-2; kind lain sudah dari 9b-1
  -- atau sengaja tidak dijurnal lagi.
  IF v_cm.kind NOT IN ('OPENING_FLOAT', 'FLOAT_ADDITION', 'EXPENSE') THEN
    RETURN public.fn_foundation_result_ok(
      jsonb_build_object('already_posted', true, 'skipped', true)
    );
  END IF;

  IF v_cm.kind IN ('OPENING_FLOAT', 'FLOAT_ADDITION') THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1100', 'debit', v_cm.amount, 'credit', 0
    ));
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1110', 'debit', 0, 'credit', v_cm.amount
    ));
    v_desc := CASE WHEN v_cm.kind = 'OPENING_FLOAT'
                   THEN 'Buka laci kas' ELSE 'Tambah modal laci' END;
  ELSIF v_cm.kind = 'EXPENSE' THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '6100', 'debit', v_cm.amount, 'credit', 0
    ));
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1100', 'debit', 0, 'credit', v_cm.amount,
      'memo', NULLIF(btrim(COALESCE(v_cm.category, '')), '')
    ));
    v_desc := 'Pengeluaran laci';
    IF v_cm.category IS NOT NULL THEN
      v_desc := v_desc || ' (' || v_cm.category || ')';
    END IF;
  END IF;

  v_entry_date := (v_cm.created_at AT TIME ZONE 'Asia/Jakarta')::DATE;

  RETURN public.fn_journal_post(
    v_entry_date,
    v_desc,
    'CASH_MOVEMENT',
    v_cm.id,
    'POSTED',
    v_lines,
    v_cm.created_by
  );
END;
$$;

-- 2e. CASH_SESSION CLOSED: diff<0 Dr 5300=|diff| Cr 1100=|diff|;
--     diff>0 Dr 1100=diff Cr 5300=diff; setor laci
--     Dr 1110=counted_amount Cr 1100=counted_amount;
--     tanggal closed_at WIB; posted_by closed_by; event CLOSED.
CREATE OR REPLACE FUNCTION public.fn_jrn_post_cash_session_close(p_session_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_cs public.cash_sessions%ROWTYPE;
  v_lines JSONB := '[]'::JSONB;
  v_entry_date DATE;
  v_diff BIGINT;
BEGIN
  IF p_session_id IS NULL THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'cash_session_id wajib diisi.',
      jsonb_build_object('cash_session_id', p_session_id)
    );
  END IF;

  SELECT * INTO v_cs FROM public.cash_sessions WHERE id = p_session_id;
  IF NOT FOUND THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'Sesi kas tidak ditemukan.',
      jsonb_build_object('cash_session_id', p_session_id)
    );
  END IF;

  IF v_cs.status <> 'CLOSED' THEN
    RETURN public.fn_foundation_result_ok(
      jsonb_build_object('already_posted', true, 'skipped', true)
    );
  END IF;

  v_diff := v_cs.difference;

  IF v_diff < 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '5300', 'debit', abs(v_diff), 'credit', 0
    ));
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1100', 'debit', 0, 'credit', abs(v_diff)
    ));
  ELSIF v_diff > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1100', 'debit', v_diff, 'credit', 0
    ));
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '5300', 'debit', 0, 'credit', v_diff
    ));
  END IF;

  -- Setor laci: selalu dicatat bila counted_amount > 0 (saldo fisik yang
  -- disetor ke bank / Kas Utama), meski selisih nol.
  IF v_cs.counted_amount > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1110', 'debit', v_cs.counted_amount, 'credit', 0
    ));
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1100', 'debit', 0, 'credit', v_cs.counted_amount
    ));
  END IF;

  v_entry_date := (v_cs.closed_at AT TIME ZONE 'Asia/Jakarta')::DATE;

  RETURN public.fn_journal_post(
    v_entry_date,
    'Tutup sesi laci kas',
    'CASH_SESSION',
    v_cs.id,
    'CLOSED',
    v_lines,
    v_cs.closed_by
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 3. Fungsi pemicu + constraint trigger deferred pada 5 tabel sumber.
-- ---------------------------------------------------------------------------
-- Pemicu gabungan untuk purchases / supplier_payments / purchase_returns /
-- cash_movements. Setiap baris sumber yang baru memicu posting jurnal.
CREATE OR REPLACE FUNCTION public.fn_jrn_purchasing_trigger()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_res JSONB;
BEGIN
  IF TG_TABLE_NAME = 'purchases' THEN
    v_res := public.fn_jrn_post_purchase(NEW.id);
  ELSIF TG_TABLE_NAME = 'supplier_payments' THEN
    v_res := public.fn_jrn_post_supplier_payment(NEW.id);
  ELSIF TG_TABLE_NAME = 'purchase_returns' THEN
    v_res := public.fn_jrn_post_purchase_return(NEW.id);
  ELSIF TG_TABLE_NAME = 'cash_movements' THEN
    v_res := public.fn_jrn_post_cash_movement(NEW.id);
  ELSE
    RAISE EXCEPTION 'Tabel pemicu jurnal tidak dikenal: %', TG_TABLE_NAME
      USING ERRCODE = 'P0001';
  END IF;

  IF v_res IS NULL OR v_res->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Posting jurnal otomatis gagal untuk % [%]: %',
      TG_TABLE_NAME,
      COALESCE(v_res->>'code', v_res->'error'->>'code', 'JRN00'),
      COALESCE(v_res->>'message', v_res->'error'->>'message', 'hasil tidak valid')
      USING ERRCODE = 'P0001';
  END IF;

  RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER trg_jrn_after_purchases
  AFTER INSERT ON public.purchases
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.fn_jrn_purchasing_trigger();

CREATE CONSTRAINT TRIGGER trg_jrn_after_supplier_payments
  AFTER INSERT ON public.supplier_payments
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.fn_jrn_purchasing_trigger();

CREATE CONSTRAINT TRIGGER trg_jrn_after_purchase_returns
  AFTER INSERT ON public.purchase_returns
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.fn_jrn_purchasing_trigger();

CREATE CONSTRAINT TRIGGER trg_jrn_after_cash_movements
  AFTER INSERT ON public.cash_movements
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.fn_jrn_purchasing_trigger();

-- Pemicu gabungan khusus transisi cash_sessions -> CLOSED.
CREATE OR REPLACE FUNCTION public.fn_jrn_cash_session_trigger()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_res JSONB;
BEGIN
  -- Hanya bereaksi saat status beralih ke CLOSED (COUNTED -> CLOSED;
  -- OPEN -> CLOSED tidak mungkin lewat guard, tetapi tetap ditangani).
  IF OLD.status IS DISTINCT FROM 'CLOSED' AND NEW.status = 'CLOSED' THEN
    v_res := public.fn_jrn_post_cash_session_close(NEW.id);

    IF v_res IS NULL OR v_res->>'ok' IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'Posting jurnal tutup sesi kas gagal: %',
        COALESCE(v_res->>'code', v_res->'error'->>'code', 'JRN00')
        USING ERRCODE = 'P0001';
    END IF;
  END IF;

  RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER trg_jrn_after_cash_session_close
  AFTER UPDATE ON public.cash_sessions
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.fn_jrn_cash_session_trigger();

-- ---------------------------------------------------------------------------
-- 4. ACL: seluruh fungsi internal tanpa GRANT klien.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_jrn_post_purchase(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_jrn_post_supplier_payment(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_jrn_post_purchase_return(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_jrn_post_cash_movement(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_jrn_post_cash_session_close(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_jrn_purchasing_trigger()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_jrn_cash_session_trigger()
  FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 5. Backfill transaksi lama (idempoten, urut waktu).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_journal_backfill_purchasing_cash()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_row RECORD;
  v_res JSONB;
  v_new BOOLEAN;
  v_n_purchase INTEGER := 0;
  v_n_supplier_payment INTEGER := 0;
  v_n_purchase_return INTEGER := 0;
  v_n_cash_movement INTEGER := 0;
  v_n_cash_session INTEGER := 0;
BEGIN
  -- 1. PURCHASE (urut waktu: purchase_date, created_at, id).
  FOR v_row IN
    SELECT p.id
    FROM public.purchases p
    WHERE NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      WHERE e.source_type = 'PURCHASE'
        AND e.source_id = p.id
        AND e.source_event = 'POSTED'
    )
    ORDER BY p.purchase_date ASC, p.created_at ASC, p.id ASC
  LOOP
    v_res := public.fn_jrn_post_purchase(v_row.id);
    IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'Backfill jurnal pembelian % gagal [%]: %',
        v_row.id,
        COALESCE(v_res->>'code', v_res->'error'->>'code', 'JRN00'),
        COALESCE(v_res->>'message', v_res->'error'->>'message', 'hasil tidak valid')
        USING ERRCODE = 'P0001';
    END IF;
    v_new := COALESCE((v_res #>> '{data,already_posted}')::BOOLEAN, false);
    IF NOT v_new THEN
      v_n_purchase := v_n_purchase + 1;
    END IF;
  END LOOP;

  -- 2. SUPPLIER_PAYMENT (urut waktu: paid_at, id; tabel tidak punya created_at).
  FOR v_row IN
    SELECT sp.id
    FROM public.supplier_payments sp
    WHERE NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      WHERE e.source_type = 'SUPPLIER_PAYMENT'
        AND e.source_id = sp.id
        AND e.source_event = 'POSTED'
    )
    ORDER BY sp.paid_at ASC, sp.id ASC
  LOOP
    v_res := public.fn_jrn_post_supplier_payment(v_row.id);
    IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'Backfill jurnal pembayaran supplier % gagal [%]: %',
        v_row.id,
        COALESCE(v_res->>'code', v_res->'error'->>'code', 'JRN00'),
        COALESCE(v_res->>'message', v_res->'error'->>'message', 'hasil tidak valid')
        USING ERRCODE = 'P0001';
    END IF;
    v_new := COALESCE((v_res #>> '{data,already_posted}')::BOOLEAN, false);
    IF NOT v_new THEN
      v_n_supplier_payment := v_n_supplier_payment + 1;
    END IF;
  END LOOP;

  -- 3. PURCHASE_RETURN (urut waktu: returned_at, id; tabel tidak punya created_at).
  FOR v_row IN
    SELECT pr.id
    FROM public.purchase_returns pr
    WHERE NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      WHERE e.source_type = 'PURCHASE_RETURN'
        AND e.source_id = pr.id
        AND e.source_event = 'POSTED'
    )
    ORDER BY pr.returned_at ASC, pr.id ASC
  LOOP
    v_res := public.fn_jrn_post_purchase_return(v_row.id);
    IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'Backfill jurnal retur supplier % gagal [%]: %',
        v_row.id,
        COALESCE(v_res->>'code', v_res->'error'->>'code', 'JRN00'),
        COALESCE(v_res->>'message', v_res->'error'->>'message', 'hasil tidak valid')
        USING ERRCODE = 'P0001';
    END IF;
    v_new := COALESCE((v_res #>> '{data,already_posted}')::BOOLEAN, false);
    IF NOT v_new THEN
      v_n_purchase_return := v_n_purchase_return + 1;
    END IF;
  END LOOP;

  -- 4. CASH_MOVEMENT hanya OPENING_FLOAT/FLOAT_ADDITION/EXPENSE
  --    (urut waktu: created_at, id). Kind 9b-1 dilewati oleh builder.
  FOR v_row IN
    SELECT cm.id
    FROM public.cash_movements cm
    WHERE cm.kind IN ('OPENING_FLOAT', 'FLOAT_ADDITION', 'EXPENSE')
      AND NOT EXISTS (
        SELECT 1 FROM public.journal_entries e
        WHERE e.source_type = 'CASH_MOVEMENT'
          AND e.source_id = cm.id
          AND e.source_event = 'POSTED'
      )
    ORDER BY cm.created_at ASC, cm.id ASC
  LOOP
    v_res := public.fn_jrn_post_cash_movement(v_row.id);
    IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'Backfill jurnal pergerakan kas % gagal [%]: %',
        v_row.id,
        COALESCE(v_res->>'code', v_res->'error'->>'code', 'JRN00'),
        COALESCE(v_res->>'message', v_res->'error'->>'message', 'hasil tidak valid')
        USING ERRCODE = 'P0001';
    END IF;
    v_new := COALESCE((v_res #>> '{data,already_posted}')::BOOLEAN, false);
    IF NOT v_new THEN
      v_n_cash_movement := v_n_cash_movement + 1;
    END IF;
  END LOOP;

  -- 5. CASH_SESSION status CLOSED (urut waktu: closed_at, id).
  FOR v_row IN
    SELECT cs.id
    FROM public.cash_sessions cs
    WHERE cs.status = 'CLOSED'
      AND NOT EXISTS (
        SELECT 1 FROM public.journal_entries e
        WHERE e.source_type = 'CASH_SESSION'
          AND e.source_id = cs.id
          AND e.source_event = 'CLOSED'
      )
    ORDER BY cs.closed_at ASC, cs.id ASC
  LOOP
    v_res := public.fn_jrn_post_cash_session_close(v_row.id);
    IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'Backfill jurnal tutup sesi kas % gagal [%]: %',
        v_row.id,
        COALESCE(v_res->>'code', v_res->'error'->>'code', 'JRN00'),
        COALESCE(v_res->>'message', v_res->'error'->>'message', 'hasil tidak valid')
        USING ERRCODE = 'P0001';
    END IF;
    v_new := COALESCE((v_res #>> '{data,already_posted}')::BOOLEAN, false);
    IF NOT v_new THEN
      v_n_cash_session := v_n_cash_session + 1;
    END IF;
  END LOOP;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'purchases', v_n_purchase,
    'supplier_payments', v_n_supplier_payment,
    'purchase_returns', v_n_purchase_return,
    'cash_movements', v_n_cash_movement,
    'cash_sessions', v_n_cash_session,
    'total_posted', v_n_purchase + v_n_supplier_payment + v_n_purchase_return
      + v_n_cash_movement + v_n_cash_session
  ));
END;
$$;

REVOKE ALL ON FUNCTION public.fn_journal_backfill_purchasing_cash()
  FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 6. Backfill sekali untuk transaksi lama.
-- ---------------------------------------------------------------------------
SELECT public.fn_journal_backfill_purchasing_cash();
