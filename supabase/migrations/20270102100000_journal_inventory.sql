-- ============================================================================
-- 20270102100000_journal_inventory.sql
-- Tahap 9b-3: jurnal otomatis PERSEDIAAN (stok awal, penyesuaian/opname,
-- barang rusak) + isi jurnal data lama + rekonsiliasi akun 1200 (database saja,
-- TANPA UI).
--
-- Tidak mengubah migration lama dan tidak mengubah isi RPC lama. Jurnal
-- dibangun lewat TRIGGER yang memanggil builder internal, yang selanjutnya
-- menuliskan lewat fn_journal_post / fn_journal_reverse (validasi tanggal
-- WIB, akun aktif, keseimbangan, idempotensi kunci sumber).
--
-- Cakupan:
--   1. Perluas journal_entries.source_type CHECK (+ fn_journal_post_internal
--      validasi) dengan STOCK_MOVEMENT.
--   2. Satu builder internal per peristiwa (SECURITY DEFINER, tanpa GRANT):
--      fn_jrn_post_stock_movement. Idempoten lewat kunci sumber
--      fn_journal_post.
--   3. Constraint trigger AFTER INSERT DEFERRABLE INITIALLY DEFERRED pada
--      stock_movements dengan klausa WHEN untuk movement_type yang
--      dijurnal (OPENING, ADJUSTMENT_IN, ADJUSTMENT_OUT, DAMAGE); tabel yang
--      sibuk (setiap penjualan) tidak terbebani.
--   4. fn_journal_backfill_inventory: posting jurnal seluruh pergerakan stok
--      lama yang belum punya jurnal (idempoten, urut waktu) + pemanggilan
--      sekali di akhir migration.
--   5. REVOKE ALL fungsi baru dari PUBLIC/anon/authenticated/service_role.
--
-- Aturan jurnal (mengikuti kode sumber yang berlaku):
--   Nilai = round(ABS(quantity_delta) * inventory_batches.unit_cost)::BIGINT.
--   Satu jurnal per baris stock_movements; source_type='STOCK_MOVEMENT',
--   source_id=stock_movements.id, source_event='POSTED';
--   tanggal = movement_at WIB; posted_by = actor_user_id;
--   deskripsi Indonesia memuat jenis + kode batch/produk.
--   Jumlah 0 -> dilewati (kembalikan skipped, tidak buat jurnal kosong).
--   DAMAGE yang berasal dari retur penjualan (reference_type='SALE_RETURN')
--   dilewati (sudah diwakili jurnal SALE_RETURN 9b-1: Dr 5200/Cr 5100).
--   Jenis TRANSFER_IN/OUT netral nilai, tidak dijurnal.
--   Jenis PURCHASE/SALE/RETURN_IN/RETURN_OUT sudah dijurnal 9b-1/9b-2 lewat
--   dokumen induk, tidak dijurnal lagi.
--
--   OPENING   (stok awal):      Dr 1200=nilai, Cr 3100=nilai.
--   ADJUSTMENT_OUT (opname kurang): Dr 5200=nilai, Cr 1200=nilai.
--   ADJUSTMENT_IN (opname lebih): Dr 1200=nilai, Cr 5200=nilai.
--   DAMAGE (bukan dari retur penjualan): Dr 5200=nilai, Cr 1200=nilai.
-- Perubahan status batch (AVAILABLE/QUARANTINE/DAMAGED/EXPIRED) tidak
-- mengubah kuantitas, bukan peristiwa jurnal di tahap ini.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 0. Perluas daftar source_type yang diizinkan (CHECK constraint lama tidak
--    boleh diedit -> DROP lalu ADD dengan daftar baru + STOCK_MOVEMENT).
-- ---------------------------------------------------------------------------
ALTER TABLE public.journal_entries
  DROP CONSTRAINT IF EXISTS journal_entries_source_type_check;

ALTER TABLE public.journal_entries
  ADD CONSTRAINT journal_entries_source_type_check
    CHECK (source_type IN (
      'SALE','SALE_RETURN','SALE_VOID','PURCHASE','SUPPLIER_PAYMENT',
      'PURCHASE_RETURN','RECEIVABLE_PAYMENT','CASH','STOCK_LOSS','EXPENSE',
      'CAPITAL','DRAWING','PAYROLL','MANUAL','REVERSAL',
      'CASH_MOVEMENT','CASH_SESSION','STOCK_MOVEMENT'
    ));

-- ---------------------------------------------------------------------------
-- 1. CREATE OR REPLACE fn_journal_post_internal (salin definisi asli dari
--    20261230100000_ledger_foundation.sql, hanya daftar source_type yang
--    diperluas dengan STOCK_MOVEMENT).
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
    'CASH_MOVEMENT','CASH_SESSION','STOCK_MOVEMENT'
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
          'JRN02', format('memo baris ke-%s harus berupa teks.', i + 1),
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
-- STOCK_MOVEMENT: hanya kind OPENING/ADJUSTMENT_IN/ADJUSTMENT_OUT/DAMAGE.
--   Nilai = round(ABS(quantity_delta) * inventory_batches.unit_cost)::BIGINT.
--   OPENING:      Dr 1200=nilai, Cr 3100=nilai.
--   ADJUSTMENT_OUT: Dr 5200=nilai, Cr 1200=nilai.
--   ADJUSTMENT_IN: Dr 1200=nilai, Cr 5200=nilai.
--   DAMAGE:       Dr 5200=nilai, Cr 1200=nilai (kecuali dari retur penjualan).
--   Kind PURCHASE/SALE/RETURN_IN/RETURN_OUT/TRANSFER_IN/OUT dilewati.
--   Tanggal = movement_at WIB; posted_by = actor_user_id; event = POSTED.
CREATE OR REPLACE FUNCTION public.fn_jrn_post_stock_movement(p_movement_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_sm public.stock_movements%ROWTYPE;
  v_batch public.inventory_batches%ROWTYPE;
  v_lines JSONB := '[]'::JSONB;
  v_entry_date DATE;
  v_desc TEXT;
  v_value BIGINT;
BEGIN
  IF p_movement_id IS NULL THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'stock_movement_id wajib diisi.',
      jsonb_build_object('stock_movement_id', p_movement_id)
    );
  END IF;

  SELECT * INTO v_sm FROM public.stock_movements WHERE id = p_movement_id;
  IF NOT FOUND THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'Pergerakan stok tidak ditemukan.',
      jsonb_build_object('stock_movement_id', p_movement_id)
    );
  END IF;

  -- Hanya empat kind yang dijurnal di Tahap 9b-3; jenis lain sudah dari
  -- 9b-1/9b-2 (dokumen induk) atau netral nilai (transfer).
  IF v_sm.movement_type NOT IN ('OPENING', 'ADJUSTMENT_IN', 'ADJUSTMENT_OUT', 'DAMAGE') THEN
    RETURN public.fn_foundation_result_ok(
      jsonb_build_object('already_posted', true, 'skipped', true)
    );
  END IF;

  -- DAMAGE yang berasal dari retur penjualan sudah diwakili jurnal
  -- SALE_RETURN 9b-1 (Dr 5200/Cr 5100); jangan dijurnal lagi.
  IF v_sm.movement_type = 'DAMAGE'
     AND v_sm.reference_type = 'SALE_RETURN' THEN
    RETURN public.fn_foundation_result_ok(
      jsonb_build_object('already_posted', true, 'skipped', true)
    );
  END IF;

  -- Ambil unit_cost dari batch untuk menghitung nilai rupiah.
  SELECT * INTO v_batch FROM public.inventory_batches WHERE id = v_sm.batch_id;
  IF NOT FOUND THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'Batch tidak ditemukan.',
      jsonb_build_object('batch_id', v_sm.batch_id)
    );
  END IF;

  v_value := round(abs(v_sm.quantity_delta) * v_batch.unit_cost)::BIGINT;

  -- Jumlah 0 -> lewati (tidak buat jurnal kosong).
  IF v_value = 0 THEN
    RETURN public.fn_foundation_result_ok(
      jsonb_build_object('already_posted', true, 'skipped', true)
    );
  END IF;

  IF v_sm.movement_type = 'OPENING' THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1200', 'debit', v_value, 'credit', 0
    ));
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '3100', 'debit', 0, 'credit', v_value
    ));
    v_desc := 'Stok awal batch ' || v_batch.batch_code;
  ELSIF v_sm.movement_type = 'ADJUSTMENT_OUT' THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '5200', 'debit', v_value, 'credit', 0
    ));
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1200', 'debit', 0, 'credit', v_value
    ));
    v_desc := 'Penyesuaian stok kurang batch ' || v_batch.batch_code;
  ELSIF v_sm.movement_type = 'ADJUSTMENT_IN' THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1200', 'debit', v_value, 'credit', 0
    ));
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '5200', 'debit', 0, 'credit', v_value
    ));
    v_desc := 'Penyesuaian stok lebih batch ' || v_batch.batch_code;
  ELSIF v_sm.movement_type = 'DAMAGE' THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '5200', 'debit', v_value, 'credit', 0
    ));
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1200', 'debit', 0, 'credit', v_value
    ));
    v_desc := 'Barang rusak batch ' || v_batch.batch_code;
  END IF;

  v_entry_date := (v_sm.movement_at AT TIME ZONE 'Asia/Jakarta')::DATE;

  RETURN public.fn_journal_post(
    v_entry_date,
    v_desc,
    'STOCK_MOVEMENT',
    v_sm.id,
    'POSTED',
    v_lines,
    v_sm.actor_user_id
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 3. Fungsi pemicu + constraint trigger deferred pada stock_movements.
--    Klausa WHEN membatasi hanya movement_type yang dijurnal agar tabel yang
--    sibuk (setiap penjualan/PURCHASE/SALE) tidak terbebani oleh pemeriksaan
--    jurnal.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_jrn_stock_movement_trigger()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_res JSONB;
BEGIN
  IF TG_TABLE_NAME = 'stock_movements' THEN
    v_res := public.fn_jrn_post_stock_movement(NEW.id);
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

CREATE CONSTRAINT TRIGGER trg_jrn_after_stock_movements
  AFTER INSERT ON public.stock_movements
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW
  WHEN (NEW.movement_type IN ('OPENING', 'ADJUSTMENT_IN', 'ADJUSTMENT_OUT', 'DAMAGE'))
  EXECUTE FUNCTION public.fn_jrn_stock_movement_trigger();

-- ---------------------------------------------------------------------------
-- 4. ACL: seluruh fungsi internal tanpa GRANT klien.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_jrn_post_stock_movement(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_jrn_stock_movement_trigger()
  FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 5. Backfill transaksi lama (idempoten, urut waktu).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_journal_backfill_inventory()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_row RECORD;
  v_res JSONB;
  v_new BOOLEAN;
  v_n_movement INTEGER := 0;
BEGIN
  -- STOCK_MOVEMENT hanya OPENING/ADJUSTMENT_IN/ADJUSTMENT_OUT/DAMAGE
  -- (urut waktu: movement_at, id). Kind 9b-1/9b-2 dan transfer dilewati oleh
  -- builder; DAMAGE dari retur penjualan juga dilewati oleh builder.
  FOR v_row IN
    SELECT sm.id
    FROM public.stock_movements sm
    WHERE sm.movement_type IN ('OPENING', 'ADJUSTMENT_IN', 'ADJUSTMENT_OUT', 'DAMAGE')
      AND NOT (sm.movement_type = 'DAMAGE' AND sm.reference_type = 'SALE_RETURN')
      AND NOT EXISTS (
        SELECT 1 FROM public.journal_entries e
        WHERE e.source_type = 'STOCK_MOVEMENT'
          AND e.source_id = sm.id
          AND e.source_event = 'POSTED'
      )
    ORDER BY sm.movement_at ASC, sm.id ASC
  LOOP
    v_res := public.fn_jrn_post_stock_movement(v_row.id);
    IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'Backfill jurnal pergerakan stok % gagal [%]: %',
        v_row.id,
        COALESCE(v_res->>'code', v_res->'error'->>'code', 'JRN00'),
        COALESCE(v_res->>'message', v_res->'error'->>'message', 'hasil tidak valid')
        USING ERRCODE = 'P0001';
    END IF;
    v_new := COALESCE((v_res #>> '{data,already_posted}')::BOOLEAN, false);
    IF NOT v_new THEN
      v_n_movement := v_n_movement + 1;
    END IF;
  END LOOP;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'stock_movements', v_n_movement,
    'total_posted', v_n_movement
  ));
END;
$$;

REVOKE ALL ON FUNCTION public.fn_journal_backfill_inventory()
  FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 6. Backfill sekali untuk transaksi lama.
-- ---------------------------------------------------------------------------
SELECT public.fn_journal_backfill_inventory();
