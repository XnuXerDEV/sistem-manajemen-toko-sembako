-- ============================================================================
-- 20261231100000_journal_sales.sql
-- Tahap 9b-1: jurnal otomatis PENJUALAN (database saja, TANPA UI).
--
-- Cakupan:
--   1. Empat pembangun internal per peristiwa (SECURITY DEFINER, tanpa GRANT):
--      fn_jrn_post_sale, fn_jrn_post_sale_return, fn_jrn_post_sale_void,
--      fn_jrn_post_receivable_payment. Semuanya idempoten lewat kunci sumber
--      fn_journal_post / fn_journal_reverse.
--   2. Constraint trigger AFTER INSERT DEFERRABLE INITIALLY DEFERRED pada
--      sales, sale_returns, sale_voids, receivable_payments. Kegagalan /
--      ketidakseimbangan jurnal membatalkan transaksi sumber secara atomik.
--   3. fn_journal_backfill_sales: posting jurnal seluruh transaksi lama yang
--      belum punya jurnal (idempoten, urut waktu; SALE selalu diproses lebih
--      dulu sebelum seluruh peristiwa lain termasuk SALE_VOID).
--   4. Pemanggilan backfill sekali di akhir migration.
--
-- Tidak mengubah migration lama dan tidak mengubah isi RPC lama. Aturan
-- mengikuti kode sumber yang berlaku:
--   - sales: cash_due, qris_amount + transfer_amount, credit_amount,
--     total_exact, rounding_amount, SUM(sale_items.cogs_amount).
--   - sale_returns: SUM(sale_return_items.refund_amount), rounding_refunded,
--     credit_reduction, payout_amount (CASH -> 1100, TRANSFER -> 1120).
--     Barang SELLABLE dinilai dari sale_return_allocations dengan pembulatan
--     per baris retur yang sama seperti RPC menghitung loss_amount:
--     round(SUM(quantity * unit_cost))::BIGINT per sale_return_item lalu
--     dijumlahkan. Barang UNSELLABLE memakai sale_return_items.loss_amount
--     (yang memang sudah berisi round(SUM(quantity * unit_cost)) per item).
--   - sale_voids: fn_journal_reverse terhadap jurnal SALE penjualannya
--     (source_type REVERSAL, source_id = entry_id jurnal asal).
--   - receivable_payments: satu jurnal per baris pembayaran; debit 1100
--     (CASH) atau 1120 (TRANSFER), kredit 1300 sebesar amount.
-- Tanggal pembukuan = tanggal transaksi WIB; posted_by = pelaku transaksi.
-- Baris bernilai 0 tidak dibuat.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Pembangun internal per peristiwa (idempoten).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_jrn_post_sale(p_sale_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_sale public.sales%ROWTYPE;
  v_cogs BIGINT := 0;
  v_lines JSONB := '[]'::JSONB;
  v_entry_date DATE;
BEGIN
  IF p_sale_id IS NULL THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'sale_id wajib diisi.',
      jsonb_build_object('sale_id', p_sale_id)
    );
  END IF;

  SELECT * INTO v_sale FROM public.sales WHERE id = p_sale_id;
  IF NOT FOUND THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'Penjualan tidak ditemukan.',
      jsonb_build_object('sale_id', p_sale_id)
    );
  END IF;

  SELECT COALESCE(SUM(si.cogs_amount), 0)::BIGINT
  INTO v_cogs
  FROM public.sale_items si
  WHERE si.sale_id = v_sale.id;

  IF v_sale.cash_due > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1100', 'debit', v_sale.cash_due, 'credit', 0
    ));
  END IF;
  IF (v_sale.qris_amount + v_sale.transfer_amount) > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1120',
      'debit', v_sale.qris_amount + v_sale.transfer_amount,
      'credit', 0
    ));
  END IF;
  IF v_sale.credit_amount > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1300', 'debit', v_sale.credit_amount, 'credit', 0
    ));
  END IF;
  IF v_sale.total_exact > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '4100', 'debit', 0, 'credit', v_sale.total_exact
    ));
  END IF;
  IF v_sale.rounding_amount > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '4300', 'debit', 0, 'credit', v_sale.rounding_amount
    ));
  END IF;
  IF v_cogs > 0 THEN
    v_lines := v_lines || jsonb_build_array(
      jsonb_build_object(
        'account_code', '5100', 'debit', v_cogs, 'credit', 0
      ),
      jsonb_build_object(
        'account_code', '1200', 'debit', 0, 'credit', v_cogs
      )
    );
  END IF;

  v_entry_date := (v_sale.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE;

  RETURN public.fn_journal_post(
    v_entry_date,
    'Penjualan ' || v_sale.sale_number,
    'SALE',
    v_sale.id,
    'POSTED',
    v_lines,
    v_sale.cashier_user_id
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_jrn_post_sale_return(p_return_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_ret public.sale_returns%ROWTYPE;
  v_refund_items BIGINT := 0;
  v_sellable_value BIGINT := 0;
  v_unsellable_loss BIGINT := 0;
  v_lines JSONB := '[]'::JSONB;
  v_entry_date DATE;
BEGIN
  IF p_return_id IS NULL THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'return_id wajib diisi.',
      jsonb_build_object('return_id', p_return_id)
    );
  END IF;

  SELECT * INTO v_ret FROM public.sale_returns WHERE id = p_return_id;
  IF NOT FOUND THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'Retur penjualan tidak ditemukan.',
      jsonb_build_object('return_id', p_return_id)
    );
  END IF;

  SELECT COALESCE(SUM(sri.refund_amount), 0)::BIGINT
  INTO v_refund_items
  FROM public.sale_return_items sri
  WHERE sri.return_id = v_ret.id;

  SELECT COALESCE(SUM(sri.loss_amount), 0)::BIGINT
  INTO v_unsellable_loss
  FROM public.sale_return_items sri
  WHERE sri.return_id = v_ret.id
    AND sri.condition = 'UNSELLABLE';

  SELECT COALESCE(SUM(x.item_value), 0)::BIGINT
  INTO v_sellable_value
  FROM (
    SELECT round(SUM(sra.quantity * sra.unit_cost))::BIGINT AS item_value
    FROM public.sale_return_items sri
    JOIN public.sale_return_allocations sra
      ON sra.return_item_id = sri.id
    WHERE sri.return_id = v_ret.id
      AND sri.condition = 'SELLABLE'
    GROUP BY sri.id
  ) x;

  IF v_refund_items > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '4200', 'debit', v_refund_items, 'credit', 0
    ));
  END IF;
  IF v_ret.rounding_refunded > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '4300', 'debit', v_ret.rounding_refunded, 'credit', 0
    ));
  END IF;
  IF v_ret.credit_reduction > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '1300', 'debit', 0, 'credit', v_ret.credit_reduction
    ));
  END IF;
  IF v_ret.payout_amount > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_code',
      CASE WHEN v_ret.refund_method = 'CASH' THEN '1100' ELSE '1120' END,
      'debit', 0, 'credit', v_ret.payout_amount
    ));
  END IF;
  IF v_sellable_value > 0 THEN
    v_lines := v_lines || jsonb_build_array(
      jsonb_build_object(
        'account_code', '1200', 'debit', v_sellable_value, 'credit', 0
      ),
      jsonb_build_object(
        'account_code', '5100', 'debit', 0, 'credit', v_sellable_value
      )
    );
  END IF;
  IF v_unsellable_loss > 0 THEN
    v_lines := v_lines || jsonb_build_array(
      jsonb_build_object(
        'account_code', '5200', 'debit', v_unsellable_loss, 'credit', 0
      ),
      jsonb_build_object(
        'account_code', '5100', 'debit', 0, 'credit', v_unsellable_loss
      )
    );
  END IF;

  v_entry_date := (v_ret.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE;

  RETURN public.fn_journal_post(
    v_entry_date,
    'Retur penjualan ' || v_ret.return_number,
    'SALE_RETURN',
    v_ret.id,
    'POSTED',
    v_lines,
    v_ret.returned_by
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_jrn_post_sale_void(p_void_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_void public.sale_voids%ROWTYPE;
  v_sale_entry public.journal_entries%ROWTYPE;
  v_reversal public.journal_entries%ROWTYPE;
  v_res JSONB;
  v_entry_date DATE;
BEGIN
  IF p_void_id IS NULL THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'void_id wajib diisi.',
      jsonb_build_object('void_id', p_void_id)
    );
  END IF;

  SELECT * INTO v_void FROM public.sale_voids WHERE id = p_void_id;
  IF NOT FOUND THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'Pembatalan penjualan tidak ditemukan.',
      jsonb_build_object('void_id', p_void_id)
    );
  END IF;

  SELECT * INTO v_sale_entry
  FROM public.journal_entries e
  WHERE e.source_type = 'SALE'
    AND e.source_id = v_void.sale_id
    AND e.source_event = 'POSTED'
  LIMIT 1;

  IF NOT FOUND THEN
    v_res := public.fn_jrn_post_sale(v_void.sale_id);
    IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
      RETURN v_res;
    END IF;
    SELECT * INTO v_sale_entry
    FROM public.journal_entries e
    WHERE e.source_type = 'SALE'
      AND e.source_id = v_void.sale_id
      AND e.source_event = 'POSTED'
    LIMIT 1;
    IF NOT FOUND THEN
      RETURN public.fn_ledger_deny(
        'JRN03', 'Jurnal penjualan untuk pembatalan tidak ditemukan.',
        jsonb_build_object('void_id', p_void_id, 'sale_id', v_void.sale_id)
      );
    END IF;
  END IF;

  SELECT * INTO v_reversal
  FROM public.journal_entries e
  WHERE e.reverses_entry_id = v_sale_entry.entry_id
  LIMIT 1;
  IF FOUND THEN
    RETURN public.fn_foundation_result_ok(
      public.fn_journal_entry_summary(v_reversal.entry_id)
      || jsonb_build_object('already_posted', true)
    );
  END IF;

  v_entry_date := (v_void.voided_at AT TIME ZONE 'Asia/Jakarta')::DATE;

  RETURN public.fn_journal_reverse(
    v_sale_entry.entry_id,
    v_void.reason,
    v_entry_date,
    v_void.voided_by
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_jrn_post_receivable_payment(p_payment_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_rp public.receivable_payments%ROWTYPE;
  v_lines JSONB;
  v_entry_date DATE;
BEGIN
  IF p_payment_id IS NULL THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'payment_id wajib diisi.',
      jsonb_build_object('payment_id', p_payment_id)
    );
  END IF;

  SELECT * INTO v_rp FROM public.receivable_payments WHERE id = p_payment_id;
  IF NOT FOUND THEN
    RETURN public.fn_ledger_deny(
      'JRN03', 'Pembayaran piutang tidak ditemukan.',
      jsonb_build_object('payment_id', p_payment_id)
    );
  END IF;

  v_lines := jsonb_build_array(
    jsonb_build_object(
      'account_code', CASE WHEN v_rp.method = 'CASH' THEN '1100' ELSE '1120' END,
      'debit', v_rp.amount, 'credit', 0
    ),
    jsonb_build_object(
      'account_code', '1300', 'debit', 0, 'credit', v_rp.amount
    )
  );

  v_entry_date := (v_rp.paid_at AT TIME ZONE 'Asia/Jakarta')::DATE;

  RETURN public.fn_journal_post(
    v_entry_date,
    'Pembayaran piutang ' || v_rp.payment_number,
    'RECEIVABLE_PAYMENT',
    v_rp.id,
    'POSTED',
    v_lines,
    v_rp.received_by
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 2. Fungsi pemicu + constraint trigger deferred pada 4 tabel sumber.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_jrn_sales_trigger()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_res JSONB;
BEGIN
  IF TG_TABLE_NAME = 'sales' THEN
    v_res := public.fn_jrn_post_sale(NEW.id);
  ELSIF TG_TABLE_NAME = 'sale_returns' THEN
    v_res := public.fn_jrn_post_sale_return(NEW.id);
  ELSIF TG_TABLE_NAME = 'sale_voids' THEN
    v_res := public.fn_jrn_post_sale_void(NEW.id);
  ELSIF TG_TABLE_NAME = 'receivable_payments' THEN
    v_res := public.fn_jrn_post_receivable_payment(NEW.id);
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

CREATE CONSTRAINT TRIGGER trg_jrn_after_sales
  AFTER INSERT ON public.sales
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.fn_jrn_sales_trigger();

CREATE CONSTRAINT TRIGGER trg_jrn_after_sale_returns
  AFTER INSERT ON public.sale_returns
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.fn_jrn_sales_trigger();

CREATE CONSTRAINT TRIGGER trg_jrn_after_sale_voids
  AFTER INSERT ON public.sale_voids
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.fn_jrn_sales_trigger();

CREATE CONSTRAINT TRIGGER trg_jrn_after_receivable_payments
  AFTER INSERT ON public.receivable_payments
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.fn_jrn_sales_trigger();

-- sale_create menulis seluruh sale_items lebih dulu, baru sale_payments.
-- Saat baris pembayaran pertama masuk, paksa trigger deferred SALE berjalan
-- lalu kembalikan ke deferred: jurnal SALE langsung terbentuk lengkap dan
-- tidak ada event deferred menggantung di tabel sales (DDL seperti ALTER
-- TABLE sales pada transaksi yang sama tetap diizinkan). Penjualan tanpa
-- baris sale_payments tetap diposting oleh constraint trigger saat COMMIT.
CREATE OR REPLACE FUNCTION public.fn_jrn_flush_sale_trigger()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  SET CONSTRAINTS public.trg_jrn_after_sales IMMEDIATE;
  SET CONSTRAINTS public.trg_jrn_after_sales DEFERRED;
  RETURN NULL;
END;
$$;

CREATE TRIGGER trg_jrn_flush_after_sale_payment
  AFTER INSERT ON public.sale_payments
  FOR EACH ROW EXECUTE FUNCTION public.fn_jrn_flush_sale_trigger();

-- ---------------------------------------------------------------------------
-- 3. Backfill transaksi lama (idempoten, urut waktu, SALE lebih dulu).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_journal_backfill_sales()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_row RECORD;
  v_res JSONB;
  v_n_sales INTEGER := 0;
  v_n_returns INTEGER := 0;
  v_n_voids INTEGER := 0;
  v_n_payments INTEGER := 0;
  v_new BOOLEAN;
BEGIN
  FOR v_row IN
    SELECT s.id
    FROM public.sales s
    WHERE NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
      WHERE e.source_type = 'SALE'
        AND e.source_id = s.id
        AND e.source_event = 'POSTED'
    )
    ORDER BY s.sold_at ASC, s.id ASC
  LOOP
    v_res := public.fn_jrn_post_sale(v_row.id);
    IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'Backfill jurnal penjualan % gagal [%]: %',
        v_row.id,
        COALESCE(v_res->>'code', v_res->'error'->>'code', 'JRN00'),
        COALESCE(v_res->>'message', v_res->'error'->>'message', 'hasil tidak valid')
        USING ERRCODE = 'P0001';
    END IF;
    v_new := COALESCE((v_res #>> '{data,already_posted}')::BOOLEAN, false);
    IF NOT v_new THEN
      v_n_sales := v_n_sales + 1;
    END IF;
  END LOOP;

  FOR v_row IN
    SELECT ev.kind, ev.id, ev.ts
    FROM (
      SELECT 'SALE_RETURN'::TEXT AS kind, sr.id, sr.returned_at AS ts
      FROM public.sale_returns sr
      WHERE NOT EXISTS (
        SELECT 1 FROM public.journal_entries e
        WHERE e.source_type = 'SALE_RETURN'
          AND e.source_id = sr.id
          AND e.source_event = 'POSTED'
      )
      UNION ALL
      SELECT 'RECEIVABLE_PAYMENT'::TEXT, rp.id, rp.paid_at
      FROM public.receivable_payments rp
      WHERE NOT EXISTS (
        SELECT 1 FROM public.journal_entries e
        WHERE e.source_type = 'RECEIVABLE_PAYMENT'
          AND e.source_id = rp.id
          AND e.source_event = 'POSTED'
      )
      UNION ALL
      SELECT 'SALE_VOID'::TEXT, sv.id, sv.voided_at
      FROM public.sale_voids sv
      WHERE NOT EXISTS (
        SELECT 1
        FROM public.journal_entries sale_e
        JOIN public.journal_entries rev
          ON rev.reverses_entry_id = sale_e.entry_id
        WHERE sale_e.source_type = 'SALE'
          AND sale_e.source_id = sv.sale_id
          AND sale_e.source_event = 'POSTED'
      )
    ) ev
    ORDER BY ev.ts ASC, ev.kind ASC, ev.id ASC
  LOOP
    IF v_row.kind = 'SALE_RETURN' THEN
      v_res := public.fn_jrn_post_sale_return(v_row.id);
    ELSIF v_row.kind = 'RECEIVABLE_PAYMENT' THEN
      v_res := public.fn_jrn_post_receivable_payment(v_row.id);
    ELSE
      v_res := public.fn_jrn_post_sale_void(v_row.id);
    END IF;

    IF v_res->>'ok' IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'Backfill jurnal % % gagal [%]: %',
        v_row.kind, v_row.id,
        COALESCE(v_res->>'code', v_res->'error'->>'code', 'JRN00'),
        COALESCE(v_res->>'message', v_res->'error'->>'message', 'hasil tidak valid')
        USING ERRCODE = 'P0001';
    END IF;

    v_new := COALESCE((v_res #>> '{data,already_posted}')::BOOLEAN, false);
    IF NOT v_new THEN
      IF v_row.kind = 'SALE_RETURN' THEN
        v_n_returns := v_n_returns + 1;
      ELSIF v_row.kind = 'RECEIVABLE_PAYMENT' THEN
        v_n_payments := v_n_payments + 1;
      ELSE
        v_n_voids := v_n_voids + 1;
      END IF;
    END IF;
  END LOOP;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'sales', v_n_sales,
    'sale_returns', v_n_returns,
    'sale_voids', v_n_voids,
    'receivable_payments', v_n_payments,
    'total_posted', v_n_sales + v_n_returns + v_n_voids + v_n_payments
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 4. ACL: seluruh fungsi internal tanpa GRANT klien.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_jrn_post_sale(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_jrn_post_sale_return(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_jrn_post_sale_void(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_jrn_post_receivable_payment(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_jrn_sales_trigger()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_jrn_flush_sale_trigger()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_journal_backfill_sales()
  FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 5. Backfill sekali untuk transaksi lama.
-- ---------------------------------------------------------------------------
SELECT public.fn_journal_backfill_sales();
