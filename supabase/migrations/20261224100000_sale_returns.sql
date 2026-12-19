-- ============================================================================
-- 20261224100000_sale_returns.sql
-- Tahap 8a: retur penjualan pelanggan + refund (database + RPC saja, TANPA UI).
--
-- Migration ini TIDAK mengubah berkas migration lama. Perubahan objek lama
-- dilakukan lewat CREATE OR REPLACE / ALTER di sini:
--   - receivables.returned_total BIGINT NOT NULL DEFAULT 0 (baris lama 0),
--     CHECK pembayaran/retur diganti: paid_total + returned_total <=
--     original_amount; status PAID bila paid_total + returned_total =
--     original_amount. fn_receivables_guard diperluas dengan GUC baru
--     `app.receivable_return` (GUC `app.receivable_pay` tetap berfungsi).
--   - fn_stock_next_doc_number menerima prefiks RET (format RET-YYYYMM-NNN).
--   - sale_get: tambah `returned_quantity` per baris dan `return_status`
--     header (NONE/PARTIAL/FULL); sisa piutang memakai returned_total.
--   - sale_list, receivable_summary_list, receivable_customer_get,
--     receivable_payment_record: semua rumus sisa piutang menjadi
--     original_amount - paid_total - returned_total; alokasi pembayaran
--     memakai sisa baru; status PAID bila paid_total + returned_total =
--     original_amount.
--
-- Tabel baru (append-only, RLS ENABLE+FORCE, SELECT langsung hanya
-- OWNER/ADMIN, tanpa GRANT tulis):
--   - sale_returns: header retur per penjualan.
--   - sale_return_items: baris retur (mengacu sale_items asli).
--   - sale_return_allocations: pemetaan qty retur ke alokasi batch asli dan
--     batch baru hasil retur.
--
-- Aturan bisnis:
--   - Retur hanya untuk sales.status = 'POSTED' dan maksimal 5 hari kalender
--     WIB: today - sold_date <= 5; hari ke-6 -> RET01.
--   - Retur mengacu sale_items asli; kumulatif qty retur per baris <=
--     sale_items.quantity (RET02); satuan sama dengan satuan baris penjualan;
--     parsial dan berkali-kali diperbolehkan.
--   - Rumus refund baris (satu sumber: fn_sale_return_calculate):
--       proporsional = ROUND(line_net * qty_retur / quantity)  (NUMERIC round,
--                      setengah naik / half away from zero)
--       refund       = proporsional, DIBATASI sisa nilai baris
--                      (line_net - SUM(refund_amount sebelumnya)); bila
--                      kumulatif qty retur baris mencapai 100% maka
--                      refund = sisa nilai baris persis.
--       refund_total = SUM(refund baris) + rounding_refunded
--       rounding_refunded = sales.rounding_amount HANYA bila retur ini
--                      membuat seluruh baris penjualan 100% (full return) dan
--                      pembulatan belum pernah dikembalikan; retur parsial 0.
--       credit_reduction = LEAST(refund_total, sisa piutang penjualan)
--                      dengan sisa piutang = original_amount - paid_total -
--                      returned_total (0 bila penjualan tanpa piutang).
--       payout_amount = refund_total - credit_reduction.
--     refund_method: CASH atau TRANSFER (QRIS dicatat TRANSFER di UI).
--     CASH wajib ada cash_sessions OPEN (CSH03), saldo laci >= payout_amount
--     (CSH02); TRANSFER tidak menyentuh laci. Bila payout_amount = 0 tidak ada
--     pergerakan kas.
--   - Kondisi per baris:
--       SELLABLE   : batch baru source='RETURN', source_ref=nomor retur,
--                    status AVAILABLE, unit_cost=HPP alokasi asli,
--                    expires_at=salinan batch asli; dialokasikan berurutan
--                    sesuai urutan alokasi asli (b.received_at, b.id); satu
--                    batch baru per alokasi asli tersentuh; stok hanya lewat
--                    fn_stock_apply_movement('RETURN_IN', reference_type
--                    'SALE_RETURN', reference_id id retur).
--       UNSELLABLE : batch baru status DAMAGED, RETURN_IN lalu DAMAGE (saldo
--                    bersih 0); loss_amount = ROUND(SUM(qty_base_tersentuh *
--                    unit_cost alokasi asli)) disimpan di baris retur dan
--                    header; tanpa jurnal.
--   - Alasan wajib semua peran: btrim >= 3 karakter dan <= 500 -> RET04.
--     KASIR wajib persetujuan action RETURN (subject deterministik di bawah);
--     OWNER/ADMIN tanpa persetujuan. Konsumsi persetujuan dilakukan di dalam
--     savepoint bersama seluruh tulisan (gagal mana pun tidak membakar
--     persetujuan dan tidak memajukan nomor retur).
--   - KASIR hanya untuk penjualan miliknya (cashier_user_id = auth.uid()),
--     wajib sesi kasir aktif (p_cashier_session_id + p_epoch; SES02/SES03
--     dikembalikan sebagai {ok:false}); OWNER/ADMIN semua penjualan. Hasil
--     untuk KASIR tanpa biaya/HPP/laba/batch/loss; loss_amount dan alokasi
--     batch hanya OWNER/ADMIN.
--
-- Subjek persetujuan RETURN (subject_hash approval_grants = md5(subject::TEXT)):
--   subject = jsonb_build_object(
--     'op', 'SALE_RETURN',
--     'sale_id', p_sale_id,
--     'items_hash', <items_hash>,
--     'method', 'CASH' | 'TRANSFER'
--   )
--   items_hash = md5(string_agg(
--     product_id::TEXT || '|' || sale_item_id::TEXT || '|' ||
--     to_char(quantity, 'FM9999999999999990.000') || '|' || condition,
--     E'\n' ORDER BY product_id, sale_item_id))
--   Item kanonik memakai sale_item_id dari sale_items asli, quantity dalam
--   satuan jual baris (3 desimal), condition 'SELLABLE'/'UNSELLABLE'.
--   Amount persetujuan = refund_total. Preview dan create memakai fungsi
--   internal yang sama sehingga subject/amount identik.
--
-- Kode baru: RET01 lewat 5 hari; RET02 melebihi sisa qty baris; RET03
-- penjualan/baris tidak valid (tidak ada, bukan POSTED, bukan milik kasir,
-- baris bukan milik penjualan, qty duplikat baris); RET04 alasan/metode/
-- kondisi/kuantitas tidak valid. Kode lama tetap: MD02, MD03, AUTH1/2/3,
-- SES02/03, IDE01, APR01-04, CSH02/CSH03, RCV01/RCV02. SAL02 tetap
-- dicadangkan.
--
-- Utang teknis (V1): tukar barang bukan RPC khusus; pembatalan/koreksi/retur
-- supplier dikerjakan 8b; jurnal & notifikasi tahap 9; uji konkurensi paralel
-- nyata belum ada (verifier menguji urutan berurutan).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Tabel sale_returns, sale_return_items, sale_return_allocations.
-- ---------------------------------------------------------------------------
CREATE TABLE public.sale_returns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  return_number TEXT NOT NULL UNIQUE
    CHECK (return_number ~ '^RET-[0-9]{6}-[0-9]{3,}$'),
  sale_id UUID NOT NULL REFERENCES public.sales(id) ON DELETE RESTRICT,
  returned_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  returned_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  cashier_session_id UUID REFERENCES public.cashier_sessions(id) ON DELETE RESTRICT,
  cash_session_id UUID REFERENCES public.cash_sessions(id) ON DELETE RESTRICT,
  customer_id UUID REFERENCES public.customers(id) ON DELETE RESTRICT,
  reason TEXT NOT NULL CHECK (length(btrim(reason)) BETWEEN 3 AND 500),
  refund_method TEXT NOT NULL CHECK (refund_method IN ('CASH', 'TRANSFER')),
  refund_total BIGINT NOT NULL CHECK (refund_total >= 0),
  credit_reduction BIGINT NOT NULL DEFAULT 0 CHECK (credit_reduction >= 0),
  payout_amount BIGINT NOT NULL DEFAULT 0 CHECK (payout_amount >= 0),
  rounding_refunded BIGINT NOT NULL DEFAULT 0 CHECK (rounding_refunded >= 0),
  loss_amount BIGINT NOT NULL DEFAULT 0 CHECK (loss_amount >= 0),
  approval_id UUID REFERENCES public.approval_grants(id) ON DELETE RESTRICT,
  CONSTRAINT chk_sale_returns_refund_balance
    CHECK (credit_reduction + payout_amount = refund_total)
);

CREATE INDEX idx_sale_returns_sale ON public.sale_returns (sale_id);
CREATE INDEX idx_sale_returns_returned_at ON public.sale_returns (returned_at DESC);

CREATE TABLE public.sale_return_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  return_id UUID NOT NULL REFERENCES public.sale_returns(id) ON DELETE RESTRICT,
  sale_item_id UUID NOT NULL REFERENCES public.sale_items(id) ON DELETE RESTRICT,
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  quantity NUMERIC(18,3) NOT NULL CHECK (quantity > 0),
  base_quantity NUMERIC(18,3) NOT NULL CHECK (base_quantity > 0),
  condition TEXT NOT NULL CHECK (condition IN ('SELLABLE', 'UNSELLABLE')),
  refund_amount BIGINT NOT NULL CHECK (refund_amount >= 0),
  loss_amount BIGINT NOT NULL DEFAULT 0 CHECK (loss_amount >= 0),
  UNIQUE (return_id, sale_item_id)
);

CREATE INDEX idx_sale_return_items_return ON public.sale_return_items (return_id);
CREATE INDEX idx_sale_return_items_sale_item ON public.sale_return_items (sale_item_id);

CREATE TABLE public.sale_return_allocations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  return_item_id UUID NOT NULL REFERENCES public.sale_return_items(id) ON DELETE RESTRICT,
  sale_batch_allocation_id UUID NOT NULL
    REFERENCES public.sale_batch_allocations(id) ON DELETE RESTRICT,
  new_batch_id UUID NOT NULL REFERENCES public.inventory_batches(id) ON DELETE RESTRICT,
  quantity NUMERIC(18,3) NOT NULL CHECK (quantity > 0),
  unit_cost BIGINT NOT NULL CHECK (unit_cost >= 0)
);

CREATE INDEX idx_sale_return_allocations_item
  ON public.sale_return_allocations (return_item_id);
CREATE INDEX idx_sale_return_allocations_new_batch
  ON public.sale_return_allocations (new_batch_id);

-- ---------------------------------------------------------------------------
-- 2. Append-only guard ketiga tabel retur.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_sale_returns_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'Data retur penjualan bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;

CREATE TRIGGER trg_sale_returns_append_only
  BEFORE UPDATE OR DELETE ON public.sale_returns
  FOR EACH ROW EXECUTE FUNCTION public.fn_sale_returns_append_only();
CREATE TRIGGER trg_sale_returns_no_truncate
  BEFORE TRUNCATE ON public.sale_returns
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_sale_returns_append_only();
CREATE TRIGGER trg_sale_return_items_append_only
  BEFORE UPDATE OR DELETE ON public.sale_return_items
  FOR EACH ROW EXECUTE FUNCTION public.fn_sale_returns_append_only();
CREATE TRIGGER trg_sale_return_items_no_truncate
  BEFORE TRUNCATE ON public.sale_return_items
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_sale_returns_append_only();
CREATE TRIGGER trg_sale_return_allocations_append_only
  BEFORE UPDATE OR DELETE ON public.sale_return_allocations
  FOR EACH ROW EXECUTE FUNCTION public.fn_sale_returns_append_only();
CREATE TRIGGER trg_sale_return_allocations_no_truncate
  BEFORE TRUNCATE ON public.sale_return_allocations
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_sale_returns_append_only();

-- ---------------------------------------------------------------------------
-- 3. RLS ENABLE+FORCE; SELECT langsung hanya OWNER/ADMIN; tanpa GRANT tulis.
-- ---------------------------------------------------------------------------
ALTER TABLE public.sale_returns ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sale_returns FORCE ROW LEVEL SECURITY;
ALTER TABLE public.sale_return_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sale_return_items FORCE ROW LEVEL SECURITY;
ALTER TABLE public.sale_return_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sale_return_allocations FORCE ROW LEVEL SECURITY;

CREATE POLICY sale_returns_select_owner_admin ON public.sale_returns
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));
CREATE POLICY sale_return_items_select_owner_admin ON public.sale_return_items
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));
CREATE POLICY sale_return_allocations_select_owner_admin ON public.sale_return_allocations
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

REVOKE ALL ON TABLE public.sale_returns
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.sale_return_items
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.sale_return_allocations
  FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE public.sale_returns TO authenticated;
GRANT SELECT ON TABLE public.sale_return_items TO authenticated;
GRANT SELECT ON TABLE public.sale_return_allocations TO authenticated;

-- ---------------------------------------------------------------------------
-- 4. Perluasan receivables.returned_total + CHECK baru.
-- ---------------------------------------------------------------------------
ALTER TABLE public.receivables
  ADD COLUMN returned_total BIGINT NOT NULL DEFAULT 0
  CHECK (returned_total >= 0);

-- Ganti CHECK lama yang melibatkan paid_total (status & rentang) dengan versi
-- baru yang menyertakan returned_total. Nama dicari dari katalog.
DO $drop_receivable_checks$
DECLARE
  v_name TEXT;
BEGIN
  FOR v_name IN
    SELECT c.conname
    FROM pg_constraint c
    WHERE c.conrelid = 'public.receivables'::REGCLASS
      AND c.contype = 'c'
      AND pg_get_constraintdef(c.oid) LIKE '%paid_total%'
  LOOP
    EXECUTE format('ALTER TABLE public.receivables DROP CONSTRAINT %I', v_name);
  END LOOP;
END;
$drop_receivable_checks$;

ALTER TABLE public.receivables
  ADD CONSTRAINT receivables_check
  CHECK (paid_total >= 0 AND returned_total >= 0
         AND paid_total + returned_total <= original_amount);
ALTER TABLE public.receivables
  ADD CONSTRAINT chk_receivables_status
  CHECK (
    (paid_total + returned_total < original_amount AND status = 'OPEN')
    OR (paid_total + returned_total = original_amount AND status = 'PAID')
  );

-- Guard piutang: paid_total/status lewat GUC `app.receivable_pay` (tetap),
-- returned_total/status lewat GUC `app.receivable_return`.
CREATE OR REPLACE FUNCTION public.fn_receivables_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_expected TEXT;
  v_pay_changed BOOLEAN := NEW.paid_total IS DISTINCT FROM OLD.paid_total;
  v_ret_changed BOOLEAN := NEW.returned_total IS DISTINCT FROM OLD.returned_total;
  v_status_changed BOOLEAN := NEW.status IS DISTINCT FROM OLD.status;
  v_pay_slot BOOLEAN := current_setting('app.receivable_pay', true) = 'on';
  v_ret_slot BOOLEAN := current_setting('app.receivable_return', true) = 'on';
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'receivables bersifat append-only: DELETE tidak diizinkan'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.sale_id IS DISTINCT FROM OLD.sale_id
     OR NEW.customer_id IS DISTINCT FROM OLD.customer_id
     OR NEW.original_amount IS DISTINCT FROM OLD.original_amount
     OR NEW.created_at IS DISTINCT FROM OLD.created_at
     OR NEW.created_by IS DISTINCT FROM OLD.created_by THEN
    RAISE EXCEPTION 'Piutang bersifat append-only: kolom selain pembayaran/retur tidak dapat diubah.'
      USING ERRCODE = '42501';
  END IF;

  -- paid_total hanya lewat GUC app.receivable_pay; returned_total hanya lewat
  -- GUC app.receivable_return; status hanya bila salah satu GUC aktif.
  IF v_pay_changed AND NOT v_pay_slot THEN
    RAISE EXCEPTION 'paid_total piutang hanya boleh diubah lewat fungsi pembayaran internal.'
      USING ERRCODE = '42501';
  END IF;
  IF v_ret_changed AND NOT v_ret_slot THEN
    RAISE EXCEPTION 'returned_total piutang hanya boleh diubah lewat fungsi retur internal.'
      USING ERRCODE = '42501';
  END IF;
  IF v_status_changed AND NOT (v_pay_slot OR v_ret_slot) THEN
    RAISE EXCEPTION 'status piutang hanya boleh diubah lewat fungsi pembayaran/retur internal.'
      USING ERRCODE = '42501';
  END IF;

  IF v_pay_changed OR v_ret_changed OR v_status_changed THEN
    IF NEW.paid_total < 0 OR NEW.returned_total < 0
       OR NEW.paid_total > NEW.original_amount
       OR NEW.returned_total > NEW.original_amount
       OR NEW.paid_total + NEW.returned_total > NEW.original_amount THEN
      RAISE EXCEPTION 'paid_total/returned_total di luar rentang 0..original_amount'
        USING ERRCODE = '23514';
    END IF;

    v_expected := CASE
      WHEN NEW.paid_total + NEW.returned_total = NEW.original_amount THEN 'PAID'
      ELSE 'OPEN'
    END;
    IF NEW.status <> v_expected THEN
      RAISE EXCEPTION 'status piutang tidak konsisten dengan paid_total/returned_total/original_amount.'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

-- ---------------------------------------------------------------------------
-- 5. Penomoran dokumen stok: izinkan prefiks RET (format RET-YYYYMM-NNN).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_stock_next_doc_number(p_prefix text)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_prefix TEXT := upper(btrim(COALESCE(p_prefix, '')));
  v_period TEXT := to_char(clock_timestamp() AT TIME ZONE 'Asia/Jakarta', 'YYYYMM');
  v_value INTEGER;
BEGIN
  IF v_prefix NOT IN ('TRF', 'REQ', 'RET') THEN
    RAISE EXCEPTION 'Prefiks nomor dokumen tidak valid: %', p_prefix
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.stock_document_counters (prefix, period, last_value)
  VALUES (v_prefix, v_period, 1)
  ON CONFLICT (prefix, period)
  DO UPDATE SET last_value = public.stock_document_counters.last_value + 1
  RETURNING last_value INTO v_value;

  RETURN v_prefix || '-' || v_period || '-' || lpad(v_value::TEXT, 3, '0');
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. Fungsi internal kalkulasi retur (satu sumber untuk preview & create):
--    validasi + hitung refund/rounding/kredit/kas + pemetaan alokasi batch.
--    Tidak menulis apa pun (kecuali audit DENIED lewat fn_stock_deny saat
--    validasi gagal, pola RPC lain). Tanpa GRANT klien.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_sale_return_calculate(
  p_sale_id UUID,
  p_items JSONB,
  p_refund_method TEXT,
  p_actor UUID,
  p_role TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_return_calculate';
  v_method TEXT := upper(btrim(COALESCE(p_refund_method, '')));
  v_sale public.sales%ROWTYPE;
  v_is_manager BOOLEAN := p_role IN ('OWNER', 'ADMIN');
  v_today DATE := (clock_timestamp() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_sold_date DATE;
  v_el JSONB;
  v_seen TEXT[] := ARRAY[]::TEXT[];
  v_sid UUID;
  v_qty NUMERIC;
  v_cond TEXT;
  v_si RECORD;
  v_prev_qty NUMERIC;
  v_prev_val BIGINT;
  v_rem_qty NUMERIC;
  v_offset NUMERIC;
  v_cum NUMERIC;
  v_take NUMERIC;
  v_taken_sum NUMERIC;
  v_base NUMERIC;
  v_alloc RECORD;
  v_allocations JSONB;
  v_loss NUMERIC;
  v_item_loss BIGINT;
  v_rem_val BIGINT;
  v_refund BIGINT;
  v_refund_num NUMERIC;
  v_lines JSONB := '[]'::JSONB;
  v_hash_items JSONB := '[]'::JSONB;
  v_norm JSONB := '[]'::JSONB;
  v_sum_refund BIGINT := 0;
  v_loss_total BIGINT := 0;
  v_incomplete INTEGER;
  v_full BOOLEAN;
  v_rounding BIGINT := 0;
  v_refund_total BIGINT;
  v_rcv public.receivables%ROWTYPE;
  v_rcv_remaining BIGINT := 0;
  v_credit BIGINT;
  v_payout_amount BIGINT;
  v_items_hash TEXT;
  v_subject JSONB;
  v_qty_txt TEXT;
BEGIN
  IF p_sale_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_returns', NULL, 'MD02',
      'sale_id wajib diisi.', NULL, jsonb_build_object('sale_id', p_sale_id)
    );
  END IF;

  IF v_method NOT IN ('CASH', 'TRANSFER') THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_returns', p_sale_id::TEXT, 'RET04',
      'Metode refund harus CASH atau TRANSFER.', NULL,
      jsonb_build_object('sale_id', p_sale_id, 'refund_method', p_refund_method)
    );
  END IF;

  SELECT * INTO v_sale FROM public.sales WHERE id = p_sale_id;
  IF NOT FOUND OR v_sale.status <> 'POSTED' THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_returns', p_sale_id::TEXT, 'RET03',
      'Penjualan tidak ditemukan atau tidak berstatus POSTED.', NULL,
      jsonb_build_object('sale_id', p_sale_id)
    );
  END IF;

  IF NOT v_is_manager AND v_sale.cashier_user_id IS DISTINCT FROM p_actor THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_returns', p_sale_id::TEXT, 'RET03',
      'Kasir hanya boleh meretur penjualan miliknya sendiri.', NULL,
      jsonb_build_object('sale_id', p_sale_id, 'role', p_role)
    );
  END IF;

  v_sold_date := (v_sale.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE;
  IF v_today > v_sold_date + 5 THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_returns', p_sale_id::TEXT, 'RET01',
      'Retur melewati batas 5 hari kalender sejak tanggal penjualan.', NULL,
      jsonb_build_object('sale_id', p_sale_id, 'sold_date', v_sold_date, 'today', v_today)
    );
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array'
     OR jsonb_array_length(p_items) = 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_returns', p_sale_id::TEXT, 'RET04',
      'Daftar baris retur wajib berupa array tidak kosong.', NULL,
      jsonb_build_object('sale_id', p_sale_id)
    );
  END IF;

  FOR v_el IN SELECT value FROM jsonb_array_elements(p_items) LOOP
    IF jsonb_typeof(v_el) <> 'object' THEN
      RETURN public.fn_stock_deny(
        v_action, 'sale_returns', p_sale_id::TEXT, 'RET04',
        'Baris retur tidak valid.', NULL, jsonb_build_object('sale_id', p_sale_id)
      );
    END IF;

    BEGIN
      v_sid := (v_el->>'sale_item_id')::UUID;
    EXCEPTION WHEN others THEN
      v_sid := NULL;
    END;
    IF v_sid IS NULL THEN
      RETURN public.fn_stock_deny(
        v_action, 'sale_returns', p_sale_id::TEXT, 'RET04',
        'sale_item_id baris retur tidak valid.', NULL,
        jsonb_build_object('sale_id', p_sale_id)
      );
    END IF;

    IF v_sid::TEXT = ANY(v_seen) THEN
      RETURN public.fn_stock_deny(
        v_action, 'sale_returns', p_sale_id::TEXT, 'RET03',
        'Baris penjualan duplikat dalam satu retur.', NULL,
        jsonb_build_object('sale_id', p_sale_id, 'sale_item_id', v_sid)
      );
    END IF;

    v_qty := NULL;
    v_qty_txt := v_el->>'quantity';
    BEGIN
      IF v_qty_txt IS NOT NULL THEN
        v_qty := v_qty_txt::NUMERIC;
      END IF;
    EXCEPTION WHEN others THEN
      v_qty := NULL;
    END;
    IF v_qty IS NULL OR v_qty <= 0 OR v_qty <> round(v_qty, 3) THEN
      RETURN public.fn_stock_deny(
        v_action, 'sale_returns', p_sale_id::TEXT, 'RET04',
        'Kuantitas retur harus positif maksimal tiga desimal.', NULL,
        jsonb_build_object('sale_id', p_sale_id, 'sale_item_id', v_sid, 'quantity', v_el->>'quantity')
      );
    END IF;

    v_cond := upper(btrim(COALESCE(v_el->>'condition', '')));
    IF v_cond NOT IN ('SELLABLE', 'UNSELLABLE') THEN
      RETURN public.fn_stock_deny(
        v_action, 'sale_returns', p_sale_id::TEXT, 'RET04',
        'Kondisi retur harus SELLABLE atau UNSELLABLE.', NULL,
        jsonb_build_object('sale_id', p_sale_id, 'sale_item_id', v_sid, 'condition', v_el->>'condition')
      );
    END IF;

    SELECT si.id, si.product_id, si.sku, si.product_name, si.unit_id,
           si.quantity, si.factor_to_base, si.base_quantity, si.line_net,
           u.name AS unit_name
    INTO v_si
    FROM public.sale_items si
    JOIN public.units u ON u.id = si.unit_id
    WHERE si.id = v_sid AND si.sale_id = p_sale_id;
    IF NOT FOUND THEN
      RETURN public.fn_stock_deny(
        v_action, 'sale_returns', p_sale_id::TEXT, 'RET03',
        'Baris penjualan tidak ditemukan pada penjualan ini.', NULL,
        jsonb_build_object('sale_id', p_sale_id, 'sale_item_id', v_sid)
      );
    END IF;

    SELECT COALESCE(SUM(sri.quantity), 0), COALESCE(SUM(sri.refund_amount), 0)
    INTO v_prev_qty, v_prev_val
    FROM public.sale_return_items sri
    WHERE sri.sale_item_id = v_sid;

    v_rem_qty := v_si.quantity - v_prev_qty;
    IF v_qty > v_rem_qty THEN
      RETURN public.fn_stock_deny(
        v_action, 'sale_returns', p_sale_id::TEXT, 'RET02',
        'Kuantitas retur melebihi sisa kuantitas baris penjualan.', NULL,
        jsonb_build_object('sale_id', p_sale_id, 'sale_item_id', v_sid,
          'requested', v_qty, 'remaining', v_rem_qty)
      );
    END IF;

    v_base := round(v_qty * v_si.factor_to_base, 3);
    IF v_base <= 0 OR v_qty * v_si.factor_to_base <> v_base THEN
      RETURN public.fn_stock_deny(
        v_action, 'sale_returns', p_sale_id::TEXT, 'RET04',
        'Kuantitas retur tidak dapat dipetakan ke satuan dasar (maks 3 desimal).', NULL,
        jsonb_build_object('sale_id', p_sale_id, 'sale_item_id', v_sid, 'quantity', v_qty)
      );
    END IF;

    SELECT COALESCE(SUM(sra.quantity), 0)
    INTO v_offset
    FROM public.sale_return_allocations sra
    JOIN public.sale_return_items sri ON sri.id = sra.return_item_id
    WHERE sri.sale_item_id = v_sid;
    IF v_offset + v_base > v_si.base_quantity THEN
      RETURN public.fn_stock_deny(
        v_action, 'sale_returns', p_sale_id::TEXT, 'RET04',
        'Kuantitas retur melebihi kuantitas dasar baris penjualan.', NULL,
        jsonb_build_object('sale_id', p_sale_id, 'sale_item_id', v_sid,
          'offset', v_offset, 'base_quantity', v_base)
      );
    END IF;

    v_cum := 0;
    v_taken_sum := 0;
    v_allocations := '[]'::JSONB;
    v_loss := 0;
    FOR v_alloc IN
      SELECT ba.id AS allocation_id, ba.batch_id, ba.quantity, ba.unit_cost,
             b.batch_code, b.expires_at
      FROM public.sale_batch_allocations ba
      JOIN public.inventory_batches b ON b.id = ba.batch_id
      WHERE ba.sale_item_id = v_sid
      ORDER BY b.received_at, b.id
    LOOP
      v_take := LEAST(v_cum + v_alloc.quantity, v_offset + v_base)
                - GREATEST(v_cum, v_offset);
      IF v_take > 0 THEN
        v_taken_sum := v_taken_sum + v_take;
        v_allocations := v_allocations || jsonb_build_array(jsonb_build_object(
          'sale_batch_allocation_id', v_alloc.allocation_id,
          'original_batch_id', v_alloc.batch_id,
          'batch_code', v_alloc.batch_code,
          'expires_at', v_alloc.expires_at,
          'quantity', v_take,
          'unit_cost', v_alloc.unit_cost
        ));
        IF v_cond = 'UNSELLABLE' THEN
          v_loss := v_loss + (v_take * v_alloc.unit_cost);
        END IF;
      END IF;
      v_cum := v_cum + v_alloc.quantity;
      EXIT WHEN v_cum >= v_offset + v_base;
    END LOOP;

    IF v_taken_sum <> v_base THEN
      RETURN public.fn_stock_deny(
        v_action, 'sale_returns', p_sale_id::TEXT, 'RET04',
        'Alokasi batch asli tidak mencukupi kuantitas retur.', NULL,
        jsonb_build_object('sale_id', p_sale_id, 'sale_item_id', v_sid,
          'base_quantity', v_base, 'mapped', v_taken_sum)
      );
    END IF;

    v_rem_val := v_si.line_net - v_prev_val;
    IF v_rem_val < 0 THEN
      v_rem_val := 0;
    END IF;
    IF v_prev_qty + v_qty = v_si.quantity THEN
      v_refund := v_rem_val;
    ELSE
      v_refund_num := round((v_si.line_net::NUMERIC * v_qty) / v_si.quantity);
      v_refund := LEAST(v_refund_num::BIGINT, v_rem_val);
    END IF;
    IF v_refund < 0 THEN
      v_refund := 0;
    END IF;

    v_item_loss := CASE WHEN v_cond = 'UNSELLABLE' THEN round(v_loss)::BIGINT ELSE 0 END;

    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'sale_item_id', v_sid,
      'product_id', v_si.product_id,
      'sku', v_si.sku,
      'product_name', v_si.product_name,
      'unit_id', v_si.unit_id,
      'unit_name', v_si.unit_name,
      'line_no', NULL,
      'quantity', v_qty,
      'base_quantity', v_base,
      'condition', v_cond,
      'refund_amount', v_refund,
      'loss_amount', v_item_loss,
      'allocations', v_allocations
    ));

    v_hash_items := v_hash_items || jsonb_build_array(jsonb_build_object(
      'product_id', v_si.product_id::TEXT,
      'sale_item_id', v_sid::TEXT,
      'quantity_text', to_char(v_qty, 'FM9999999999999990.000'),
      'condition', v_cond
    ));
    v_norm := v_norm || jsonb_build_array(jsonb_build_object(
      'sale_item_id', v_sid::TEXT,
      'quantity', v_qty
    ));

    v_seen := v_seen || v_sid::TEXT;
    v_sum_refund := v_sum_refund + v_refund;
    v_loss_total := v_loss_total + v_item_loss;
  END LOOP;

  SELECT md5(string_agg(
    (el->>'product_id') || '|' || (el->>'sale_item_id') || '|'
      || (el->>'quantity_text') || '|' || (el->>'condition'),
    E'\n' ORDER BY (el->>'product_id'), (el->>'sale_item_id')
  ))
  INTO v_items_hash
  FROM jsonb_array_elements(v_hash_items) el;

  SELECT count(*) INTO v_incomplete
  FROM public.sale_items si
  WHERE si.sale_id = p_sale_id
    AND (
      si.quantity
      - COALESCE((SELECT SUM(sri.quantity) FROM public.sale_return_items sri
                  WHERE sri.sale_item_id = si.id), 0)
      - COALESCE((SELECT SUM((el->>'quantity')::NUMERIC)
                  FROM jsonb_array_elements(v_norm) el
                  WHERE el->>'sale_item_id' = si.id::TEXT), 0)
    ) > 0;
  v_full := v_incomplete = 0;

  IF v_full AND v_sale.rounding_amount > 0
     AND NOT EXISTS (
       SELECT 1 FROM public.sale_returns sr
       WHERE sr.sale_id = p_sale_id AND sr.rounding_refunded > 0
     ) THEN
    v_rounding := v_sale.rounding_amount;
  END IF;

  v_refund_total := v_sum_refund + v_rounding;

  SELECT * INTO v_rcv FROM public.receivables WHERE sale_id = p_sale_id;
  IF FOUND THEN
    v_rcv_remaining := GREATEST(v_rcv.original_amount - v_rcv.paid_total - v_rcv.returned_total, 0);
  ELSE
    v_rcv_remaining := 0;
  END IF;
  v_credit := LEAST(v_refund_total, v_rcv_remaining);
  v_payout_amount := v_refund_total - v_credit;

  v_subject := jsonb_build_object(
    'op', 'SALE_RETURN',
    'sale_id', p_sale_id,
    'items_hash', v_items_hash,
    'method', v_method
  );

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'sale_id', p_sale_id,
    'sale_number', v_sale.sale_number,
    'sale_status', v_sale.status,
    'sold_at', v_sale.sold_at,
    'return_deadline', v_sold_date + 5,
    'customer_id', v_sale.customer_id,
    'cashier_user_id', v_sale.cashier_user_id,
    'is_full_return', v_full,
    'refund_method', v_method,
    'refund_total', v_refund_total,
    'rounding_refunded', v_rounding,
    'credit_reduction', v_credit,
    'payout_amount', v_payout_amount,
    'receivable_remaining_before', v_rcv_remaining,
    'loss_amount', v_loss_total,
    'items', v_lines,
    'items_hash', v_items_hash,
    'subject', v_subject
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 7. sale_returnable_get: data baris yang dapat diretur (tanpa HPP/batch).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sale_returnable_get(
  p_sale_id UUID DEFAULT NULL,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_returnable_get';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_is_manager BOOLEAN := v_role IN ('OWNER', 'ADMIN');
  v_sale public.sales%ROWTYPE;
  v_today DATE := (clock_timestamp() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_sold_date DATE;
  v_eligible BOOLEAN;
  v_reason TEXT;
  v_items JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sales', p_sale_id::TEXT, 'CASHIER',
    jsonb_build_object('sale_id', p_sale_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_sale_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'sales', NULL, 'MD02',
      'sale_id wajib diisi.', NULL, jsonb_build_object('sale_id', p_sale_id)
    );
  END IF;

  SELECT * INTO v_sale FROM public.sales WHERE id = p_sale_id;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'sales', p_sale_id::TEXT, 'MD03',
      'Penjualan tidak ditemukan.', NULL, jsonb_build_object('sale_id', p_sale_id)
    );
  END IF;

  v_sold_date := (v_sale.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE;
  IF NOT v_is_manager THEN
    IF v_sale.cashier_user_id IS DISTINCT FROM v_actor
       OR v_sold_date < v_today - 6 THEN
      RETURN public.fn_stock_deny(
        v_action, 'sales', p_sale_id::TEXT, 'AUTH2',
        'Kasir hanya boleh melihat penjualannya sendiri dalam 7 hari terakhir.', NULL,
        jsonb_build_object('sale_id', p_sale_id, 'role', v_role)
      );
    END IF;
  END IF;

  v_eligible := v_sale.status = 'POSTED' AND v_today <= v_sold_date + 5;
  v_reason := CASE
    WHEN v_sale.status <> 'POSTED' THEN 'RET03'
    WHEN v_today > v_sold_date + 5 THEN 'RET01'
    ELSE NULL
  END;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'sale_item_id', si.id,
    'line_no', si.line_no,
    'product_id', si.product_id,
    'sku', si.sku,
    'product_name', si.product_name,
    'unit_id', si.unit_id,
    'unit_name', u.name,
    'quantity', si.quantity,
    'returned_quantity', COALESCE(rq.qty, 0),
    'returnable_quantity', GREATEST(si.quantity - COALESCE(rq.qty, 0), 0),
    'unit_price_effective', (si.line_net::NUMERIC / si.quantity),
    'eligible', v_eligible AND (si.quantity - COALESCE(rq.qty, 0)) > 0,
    'reason_code', CASE
      WHEN NOT v_eligible THEN v_reason
      WHEN si.quantity - COALESCE(rq.qty, 0) <= 0 THEN 'RET02'
      ELSE NULL
    END
  ) ORDER BY si.line_no), '[]'::JSONB)
  INTO v_items
  FROM public.sale_items si
  JOIN public.units u ON u.id = si.unit_id
  LEFT JOIN LATERAL (
    SELECT SUM(sri.quantity) AS qty
    FROM public.sale_return_items sri
    WHERE sri.sale_item_id = si.id
  ) rq ON true
  WHERE si.sale_id = p_sale_id;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'sale_id', v_sale.id,
    'sale_number', v_sale.sale_number,
    'sold_at', v_sale.sold_at,
    'status', v_sale.status,
    'return_deadline', v_sold_date + 5,
    'eligible', v_eligible,
    'reason_code', v_reason,
    'items', v_items
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 8. sale_return_preview: baca-saja; validasi & angka sama dengan create.
--    can_submit = payload valid dan syarat kas terpenuhi (persetujuan kasir
--    tetap dikonsumsi saat create).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sale_return_preview(
  p_sale_id UUID DEFAULT NULL,
  p_items JSONB DEFAULT NULL,
  p_refund_method TEXT DEFAULT NULL,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_return_preview';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_calc JSONB;
  v_data JSONB;
  v_method TEXT;
  v_payout_amount BIGINT;
  v_open_session UUID;
  v_cash_open BOOLEAN := false;
  v_cash_ok BOOLEAN := false;
  v_balance BIGINT;
  v_approvals JSONB := '[]'::JSONB;
  v_items JSONB;
  v_can_submit BOOLEAN;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sale_returns', p_sale_id::TEXT, 'CASHIER',
    jsonb_build_object('sale_id', p_sale_id, 'refund_method', p_refund_method)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_calc := public.fn_sale_return_calculate(
    p_sale_id, p_items, p_refund_method, v_actor, v_role
  );
  IF v_calc->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_calc;
  END IF;
  v_data := v_calc -> 'data';
  v_method := v_data ->> 'refund_method';
  v_payout_amount := (v_data ->> 'payout_amount')::BIGINT;

  SELECT id INTO v_open_session
  FROM public.cash_sessions
  WHERE status = 'OPEN'
  ORDER BY opened_at, id
  LIMIT 1;
  v_cash_open := v_open_session IS NOT NULL;

  IF v_method = 'CASH' THEN
    IF v_cash_open THEN
      v_balance := public.fn_cash_session_balance(v_open_session);
      v_cash_ok := v_balance >= v_payout_amount;
    ELSE
      v_cash_ok := false;
    END IF;
  ELSE
    v_cash_ok := true;
  END IF;

  IF v_role = 'CASHIER' THEN
    v_approvals := jsonb_build_array(jsonb_build_object(
      'action', 'RETURN',
      'subject', v_data -> 'subject',
      'amount', (v_data ->> 'refund_total')::BIGINT
    ));
  END IF;

  v_can_submit := (v_method <> 'CASH') OR (v_cash_open AND v_cash_ok);

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'sale_item_id', it -> 'sale_item_id',
    'product_id', it -> 'product_id',
    'sku', it -> 'sku',
    'product_name', it -> 'product_name',
    'unit_id', it -> 'unit_id',
    'unit_name', it -> 'unit_name',
    'quantity', it -> 'quantity',
    'base_quantity', it -> 'base_quantity',
    'condition', it -> 'condition',
    'refund_amount', it -> 'refund_amount'
  )), '[]'::JSONB)
  INTO v_items
  FROM jsonb_array_elements(v_data -> 'items') it;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'sale_id', p_sale_id,
    'sale_number', v_data ->> 'sale_number',
    'refund_method', v_method,
    'items', v_items,
    'refund_total', (v_data ->> 'refund_total')::BIGINT,
    'rounding_refunded', (v_data ->> 'rounding_refunded')::BIGINT,
    'credit_reduction', (v_data ->> 'credit_reduction')::BIGINT,
    'payout_amount', v_payout_amount,
    'receivable_remaining_before', (v_data ->> 'receivable_remaining_before')::BIGINT,
    'is_full_return', (v_data ->> 'is_full_return')::BOOLEAN,
    'cash_session_open', v_cash_open,
    'cash_available_ok', v_cash_ok,
    'approvals_required', v_approvals,
    'can_submit', v_can_submit
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 9. sale_return_create: buat retur + refund; idempoten; approval atomik.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sale_return_create(
  p_sale_id UUID DEFAULT NULL,
  p_items JSONB DEFAULT NULL,
  p_refund_method TEXT DEFAULT NULL,
  p_reason TEXT DEFAULT NULL,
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
  v_action CONSTANT TEXT := 'sale_return_create';
  v_scope CONSTANT TEXT := 'sale_return_create';
  v_denial JSONB;
  v_calc JSONB;
  v_data JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_is_manager BOOLEAN;
  v_reason TEXT := NULLIF(btrim(COALESCE(p_reason, '')), '');
  v_method TEXT := upper(btrim(COALESCE(p_refund_method, '')));
  v_sale public.sales%ROWTYPE;
  v_cash_session public.cash_sessions%ROWTYPE;
  v_return_id UUID := gen_random_uuid();
  v_return_number TEXT;
  v_returned_at TIMESTAMPTZ;
  v_refund_total BIGINT;
  v_credit BIGINT;
  v_payout_amount BIGINT;
  v_rounding BIGINT;
  v_loss_total BIGINT;
  v_is_full BOOLEAN;
  v_store_id UUID;
  v_item JSONB;
  v_alloc JSONB;
  v_item_id UUID;
  v_new_batch_id UUID;
  v_new_batch_code TEXT;
  v_mv JSONB;
  v_post JSONB;
  v_consume JSONB;
  v_fail JSONB;
  v_approval_used UUID := NULL;
  v_lines JSONB;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sale_returns', p_sale_id::TEXT, 'CASHIER',
    jsonb_build_object(
      'sale_id', p_sale_id, 'refund_method', p_refund_method,
      'has_approval', p_approval_id IS NOT NULL
    )
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_returns', p_sale_id::TEXT, 'MD02',
      'idempotency_key wajib diisi.', NULL,
      jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_is_manager := v_role IN ('OWNER', 'ADMIN');

  v_request_hash := md5(jsonb_build_object(
    'sale_id', p_sale_id,
    'items', p_items,
    'refund_method', v_method,
    'reason', v_reason,
    'approval_id', p_approval_id,
    'cashier_session_id', p_cashier_session_id,
    'epoch', p_epoch
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(
    v_scope, p_idempotency_key, v_request_hash
  );
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  IF p_sale_id IS NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'sale_returns', NULL, 'MD02',
      'sale_id wajib diisi.', NULL, jsonb_build_object('sale_id', p_sale_id)
    );
    PERFORM public.api_idempotency_complete(
      v_scope, p_idempotency_key, 400, v_denial
    );
    RETURN v_denial;
  END IF;

  IF v_reason IS NULL OR length(v_reason) < 3 OR length(v_reason) > 500 THEN
    v_denial := public.fn_stock_deny(
      v_action, 'sale_returns', p_sale_id::TEXT, 'RET04',
      'Alasan retur wajib diisi minimal 3 karakter dan maksimal 500 karakter.',
      NULL, jsonb_build_object('sale_id', p_sale_id)
    );
    PERFORM public.api_idempotency_complete(
      v_scope, p_idempotency_key, 400, v_denial
    );
    RETURN v_denial;
  END IF;

  IF v_is_manager AND p_approval_id IS NOT NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'sale_returns', p_sale_id::TEXT, 'MD02',
      'Persetujuan tidak diperlukan untuk retur oleh pemilik atau admin.',
      NULL, jsonb_build_object('approval_id', p_approval_id)
    );
    PERFORM public.api_idempotency_complete(
      v_scope, p_idempotency_key, 400, v_denial
    );
    RETURN v_denial;
  END IF;

  -- Kunci penjualan lalu baris, alokasi batch, dan piutang terkait.
  SELECT * INTO v_sale FROM public.sales WHERE id = p_sale_id FOR UPDATE;
  IF FOUND THEN
    PERFORM 1 FROM public.sale_items
      WHERE sale_id = p_sale_id ORDER BY id FOR UPDATE;
    PERFORM 1 FROM public.sale_batch_allocations ba
      JOIN public.sale_items si ON si.id = ba.sale_item_id
      WHERE si.sale_id = p_sale_id
      ORDER BY ba.sale_item_id, ba.id
      FOR UPDATE OF ba;
    PERFORM 1 FROM public.receivables
      WHERE sale_id = p_sale_id FOR UPDATE;
  END IF;

  -- Validasi + hitung ulang di server (satu sumber dengan preview).
  v_calc := public.fn_sale_return_calculate(
    p_sale_id, p_items, p_refund_method, v_actor, v_role
  );
  IF v_calc->>'ok' IS DISTINCT FROM 'true' THEN
    PERFORM public.api_idempotency_complete(
      v_scope, p_idempotency_key, 400, v_calc
    );
    RETURN v_calc;
  END IF;
  v_data := v_calc -> 'data';
  v_method := v_data ->> 'refund_method';
  v_refund_total := (v_data ->> 'refund_total')::BIGINT;
  v_credit := (v_data ->> 'credit_reduction')::BIGINT;
  v_payout_amount := (v_data ->> 'payout_amount')::BIGINT;
  v_rounding := (v_data ->> 'rounding_refunded')::BIGINT;
  v_loss_total := (v_data ->> 'loss_amount')::BIGINT;
  v_is_full := (v_data ->> 'is_full_return')::BOOLEAN;

  -- Cek kas sebelum savepoint (transaksi ini memegang kunci baris terkait).
  IF v_method = 'CASH' THEN
    SELECT * INTO v_cash_session FROM public.cash_sessions
    WHERE status = 'OPEN'
    ORDER BY opened_at, id
    LIMIT 1
    FOR UPDATE;
    IF NOT FOUND THEN
      v_denial := public.fn_stock_deny(
        v_action, 'sale_returns', p_sale_id::TEXT, 'CSH03',
        'Buka kas terlebih dahulu.', NULL,
        jsonb_build_object('sale_id', p_sale_id, 'refund_method', v_method)
      );
      PERFORM public.api_idempotency_complete(
        v_scope, p_idempotency_key, 400, v_denial
      );
      RETURN v_denial;
    END IF;
    IF v_payout_amount > 0
       AND public.fn_cash_session_balance(v_cash_session.id) < v_payout_amount THEN
      v_denial := public.fn_stock_deny(
        v_action, 'sale_returns', p_sale_id::TEXT, 'CSH02',
        'Saldo kas laci tidak cukup.', NULL,
        jsonb_build_object('sale_id', p_sale_id, 'payout_amount', v_payout_amount)
      );
      PERFORM public.api_idempotency_complete(
        v_scope, p_idempotency_key, 400, v_denial
      );
      RETURN v_denial;
    END IF;
  END IF;

  -- Savepoint: konsumsi approval + seluruh tulisan. Kegagalan sentinel P0001
  -- me-rollback sub-blok; approval, nomor retur, stok, piutang, kas, audit
  -- tidak tertulis sebagian.
  BEGIN
    IF v_role = 'CASHIER' THEN
      v_consume := public.fn_approval_consume(
        p_approval_id, 'RETURN', v_data -> 'subject', v_refund_total,
        'sale_return:' || v_return_id::TEXT
      );
      IF v_consume->>'ok' IS DISTINCT FROM 'true' THEN
        v_fail := v_consume;
        RAISE EXCEPTION 'sale return approval failed' USING ERRCODE = 'P0001';
      END IF;
      v_approval_used := p_approval_id;
    END IF;

    v_return_number := public.fn_stock_next_doc_number('RET');
    v_returned_at := clock_timestamp();
    SELECT id INTO v_store_id FROM public.stock_locations WHERE code = 'STORE';
    IF v_store_id IS NULL THEN
      v_fail := public.fn_foundation_result_deny(
        'MD03', 'Lokasi toko tidak ditemukan.', jsonb_build_object('code', 'STORE')
      );
      RAISE EXCEPTION 'sale return store missing' USING ERRCODE = 'P0001';
    END IF;

    INSERT INTO public.sale_returns (
      id, return_number, sale_id, returned_at, returned_by,
      cashier_session_id, cash_session_id, customer_id, reason,
      refund_method, refund_total, credit_reduction, payout_amount,
      rounding_refunded, loss_amount, approval_id
    ) VALUES (
      v_return_id, v_return_number, p_sale_id, v_returned_at, v_actor,
      p_cashier_session_id,
      CASE WHEN v_method = 'CASH' AND v_payout_amount > 0
        THEN v_cash_session.id ELSE NULL END,
      (v_data ->> 'customer_id')::UUID,
      v_reason, v_method, v_refund_total, v_credit, v_payout_amount,
      v_rounding, v_loss_total, v_approval_used
    );

    FOR v_item IN SELECT value FROM jsonb_array_elements(v_data -> 'items') LOOP
      v_item_id := gen_random_uuid();
      INSERT INTO public.sale_return_items (
        id, return_id, sale_item_id, product_id, quantity, base_quantity,
        condition, refund_amount, loss_amount
      ) VALUES (
        v_item_id, v_return_id, (v_item ->> 'sale_item_id')::UUID,
        (v_item ->> 'product_id')::UUID, (v_item ->> 'quantity')::NUMERIC,
        (v_item ->> 'base_quantity')::NUMERIC, v_item ->> 'condition',
        (v_item ->> 'refund_amount')::BIGINT, (v_item ->> 'loss_amount')::BIGINT
      );

      FOR v_alloc IN SELECT value FROM jsonb_array_elements(v_item -> 'allocations') LOOP
        INSERT INTO public.inventory_batches (
          batch_code, product_id, source, source_ref, unit_cost,
          quantity_received, received_at, expires_at, status, notes,
          created_by, updated_by
        ) VALUES (
          '', (v_item ->> 'product_id')::UUID, 'RETURN', v_return_number,
          (v_alloc ->> 'unit_cost')::BIGINT, (v_alloc ->> 'quantity')::NUMERIC,
          v_returned_at, (v_alloc ->> 'expires_at')::DATE,
          CASE WHEN v_item ->> 'condition' = 'SELLABLE'
            THEN 'AVAILABLE' ELSE 'DAMAGED' END,
          NULL, v_actor, v_actor
        ) RETURNING id, batch_code INTO v_new_batch_id, v_new_batch_code;

        INSERT INTO public.sale_return_allocations (
          return_item_id, sale_batch_allocation_id, new_batch_id,
          quantity, unit_cost
        ) VALUES (
          v_item_id, (v_alloc ->> 'sale_batch_allocation_id')::UUID,
          v_new_batch_id, (v_alloc ->> 'quantity')::NUMERIC,
          (v_alloc ->> 'unit_cost')::BIGINT
        );

        v_mv := public.fn_stock_apply_movement(
          v_new_batch_id, v_store_id, 'RETURN_IN',
          (v_alloc ->> 'quantity')::NUMERIC,
          'SALE_RETURN', v_return_id::TEXT, v_reason
        );
        IF v_mv->>'ok' IS DISTINCT FROM 'true' THEN
          v_fail := v_mv;
          RAISE EXCEPTION 'sale return stock apply failed' USING ERRCODE = 'P0001';
        END IF;

        IF v_item ->> 'condition' = 'UNSELLABLE' THEN
          v_mv := public.fn_stock_apply_movement(
            v_new_batch_id, v_store_id, 'DAMAGE',
            -((v_alloc ->> 'quantity')::NUMERIC),
            'SALE_RETURN', v_return_id::TEXT, v_reason
          );
          IF v_mv->>'ok' IS DISTINCT FROM 'true' THEN
            v_fail := v_mv;
            RAISE EXCEPTION 'sale return damage apply failed' USING ERRCODE = 'P0001';
          END IF;
        END IF;
      END LOOP;
    END LOOP;

    IF v_credit > 0 THEN
      PERFORM set_config('app.receivable_return', 'on', true);
      UPDATE public.receivables
      SET returned_total = returned_total + v_credit,
          status = CASE
            WHEN paid_total + returned_total + v_credit >= original_amount
              THEN 'PAID'
            ELSE 'OPEN'
          END
      WHERE sale_id = p_sale_id;
      PERFORM set_config('app.receivable_return', 'off', true);
    END IF;

    IF v_method = 'CASH' AND v_payout_amount > 0 THEN
      v_post := public.fn_cash_movement_post(
        v_cash_session.id, 'REFUND_CASH', v_payout_amount,
        'SALE_RETURN', v_return_id::TEXT, NULL, v_reason, v_approval_used
      );
      IF v_post->>'ok' IS DISTINCT FROM 'true' THEN
        v_fail := v_post;
        RAISE EXCEPTION 'sale return cash post failed' USING ERRCODE = 'P0001';
      END IF;
    END IF;

    PERFORM public.fn_stock_audit_write(
      'SALE_RETURN', 'sale_returns', v_return_id::TEXT, 'SUCCESS',
      NULL,
      jsonb_build_object(
        'return_id', v_return_id,
        'return_number', v_return_number,
        'sale_id', p_sale_id,
        'refund_method', v_method,
        'refund_total', v_refund_total,
        'credit_reduction', v_credit,
        'payout_amount', v_payout_amount,
        'rounding_refunded', v_rounding,
        'is_full_return', v_is_full,
        'item_count', jsonb_array_length(v_data -> 'items'),
        'has_approval', v_approval_used IS NOT NULL
      ),
      v_reason,
      jsonb_build_object('return_number', v_return_number)
    );
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    PERFORM public.api_idempotency_complete(
      v_scope, p_idempotency_key, 400, v_fail
    );
    RETURN v_fail;
  END;

  IF v_is_manager THEN
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'sale_item_id', it -> 'sale_item_id',
      'product_id', it -> 'product_id',
      'sku', it -> 'sku',
      'product_name', it -> 'product_name',
      'unit_id', it -> 'unit_id',
      'unit_name', it -> 'unit_name',
      'quantity', it -> 'quantity',
      'base_quantity', it -> 'base_quantity',
      'condition', it -> 'condition',
      'refund_amount', it -> 'refund_amount',
      'loss_amount', it -> 'loss_amount',
      'allocations', it -> 'allocations'
    )), '[]'::JSONB)
    INTO v_lines
    FROM jsonb_array_elements(v_data -> 'items') it;
  ELSE
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'sale_item_id', it -> 'sale_item_id',
      'product_id', it -> 'product_id',
      'quantity', it -> 'quantity',
      'condition', it -> 'condition',
      'refund_amount', it -> 'refund_amount'
    )), '[]'::JSONB)
    INTO v_lines
    FROM jsonb_array_elements(v_data -> 'items') it;
  END IF;

  v_result := public.fn_foundation_result_ok(
    jsonb_build_object(
      'return_id', v_return_id,
      'return_number', v_return_number,
      'sale_id', p_sale_id,
      'sale_number', v_data ->> 'sale_number',
      'returned_at', v_returned_at,
      'reason', v_reason,
      'refund_method', v_method,
      'refund_total', v_refund_total,
      'credit_reduction', v_credit,
      'payout_amount', v_payout_amount,
      'rounding_refunded', v_rounding,
      'is_full_return', v_is_full,
      'cash_session_id', CASE WHEN v_method = 'CASH' AND v_payout_amount > 0
        THEN v_cash_session.id ELSE NULL END,
      'items', v_lines
    ) || CASE WHEN v_is_manager
      THEN jsonb_build_object('loss_amount', v_loss_total)
      ELSE '{}'::JSONB END
  );

  PERFORM public.api_idempotency_complete(
    v_scope, p_idempotency_key, 200, v_result
  );
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 10. sale_return_get & sale_return_list: OWNER/ADMIN semua (dengan
--     loss_amount + alokasi batch); KASIR hanya penjualan miliknya dalam
--     7 hari (pola 7d) tanpa data biaya/HPP/batch/loss.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sale_return_get(
  p_return_id UUID DEFAULT NULL,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_return_get';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_is_manager BOOLEAN := v_role IN ('OWNER', 'ADMIN');
  v_today DATE := (clock_timestamp() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_ret public.sale_returns%ROWTYPE;
  v_sale public.sales%ROWTYPE;
  v_returned_by_name TEXT;
  v_items JSONB;
  v_is_full BOOLEAN;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sale_returns', p_return_id::TEXT, 'CASHIER',
    jsonb_build_object('return_id', p_return_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_return_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_returns', NULL, 'MD02',
      'return_id wajib diisi.', NULL, jsonb_build_object('return_id', p_return_id)
    );
  END IF;

  SELECT * INTO v_ret FROM public.sale_returns WHERE id = p_return_id;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_returns', p_return_id::TEXT, 'MD03',
      'Retur penjualan tidak ditemukan.', NULL, jsonb_build_object('return_id', p_return_id)
    );
  END IF;

  SELECT * INTO v_sale FROM public.sales WHERE id = v_ret.sale_id;
  IF NOT v_is_manager THEN
    IF v_sale.cashier_user_id IS DISTINCT FROM v_actor
       OR (v_sale.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE < v_today - 6 THEN
      RETURN public.fn_stock_deny(
        v_action, 'sale_returns', p_return_id::TEXT, 'AUTH2',
        'Kasir hanya boleh melihat retur penjualannya sendiri dalam 7 hari terakhir.', NULL,
        jsonb_build_object('return_id', p_return_id, 'role', v_role)
      );
    END IF;
  END IF;

  SELECT full_name INTO v_returned_by_name
  FROM public.profiles WHERE user_id = v_ret.returned_by;

  IF v_is_manager THEN
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'sale_item_id', sri.sale_item_id,
      'product_id', sri.product_id,
      'sku', si.sku,
      'product_name', si.product_name,
      'quantity', sri.quantity,
      'base_quantity', sri.base_quantity,
      'condition', sri.condition,
      'refund_amount', sri.refund_amount,
      'loss_amount', sri.loss_amount,
      'allocations', COALESCE((
        SELECT jsonb_agg(jsonb_build_object(
          'sale_batch_allocation_id', sra.sale_batch_allocation_id,
          'original_batch_id', ba.batch_id,
          'original_batch_code', ob.batch_code,
          'new_batch_id', sra.new_batch_id,
          'new_batch_code', nb.batch_code,
          'new_batch_status', nb.status,
          'quantity', sra.quantity,
          'unit_cost', sra.unit_cost,
          'expires_at', nb.expires_at
        ) ORDER BY ob.received_at, ob.id)
        FROM public.sale_return_allocations sra
        JOIN public.sale_batch_allocations ba ON ba.id = sra.sale_batch_allocation_id
        JOIN public.inventory_batches ob ON ob.id = ba.batch_id
        JOIN public.inventory_batches nb ON nb.id = sra.new_batch_id
        WHERE sra.return_item_id = sri.id
      ), '[]'::JSONB)
    ) ORDER BY si.line_no), '[]'::JSONB)
    INTO v_items
    FROM public.sale_return_items sri
    JOIN public.sale_items si ON si.id = sri.sale_item_id
    WHERE sri.return_id = v_ret.id;
  ELSE
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'sale_item_id', sri.sale_item_id,
      'product_id', sri.product_id,
      'product_name', si.product_name,
      'quantity', sri.quantity,
      'condition', sri.condition,
      'refund_amount', sri.refund_amount
    ) ORDER BY si.line_no), '[]'::JSONB)
    INTO v_items
    FROM public.sale_return_items sri
    JOIN public.sale_items si ON si.id = sri.sale_item_id
    WHERE sri.return_id = v_ret.id;
  END IF;

  SELECT NOT EXISTS (
    SELECT 1 FROM public.sale_items si
    WHERE si.sale_id = v_ret.sale_id
      AND si.quantity > COALESCE((
        SELECT SUM(sri.quantity) FROM public.sale_return_items sri
        WHERE sri.sale_item_id = si.id
      ), 0)
  ) INTO v_is_full;

  RETURN public.fn_foundation_result_ok(
    jsonb_build_object(
      'return_id', v_ret.id,
      'return_number', v_ret.return_number,
      'sale_id', v_ret.sale_id,
      'sale_number', v_sale.sale_number,
      'returned_at', v_ret.returned_at,
      'returned_by', v_ret.returned_by,
      'returned_by_name', v_returned_by_name,
      'customer_id', v_ret.customer_id,
      'reason', v_ret.reason,
      'refund_method', v_ret.refund_method,
      'refund_total', v_ret.refund_total,
      'credit_reduction', v_ret.credit_reduction,
      'payout_amount', v_ret.payout_amount,
      'rounding_refunded', v_ret.rounding_refunded,
      'is_full_return', v_is_full,
      'items', v_items
    ) || CASE WHEN v_is_manager
      THEN jsonb_build_object('loss_amount', v_ret.loss_amount)
      ELSE '{}'::JSONB END
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.sale_return_list(
  p_sale_id UUID DEFAULT NULL,
  p_from DATE DEFAULT NULL,
  p_to DATE DEFAULT NULL,
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_return_list';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_is_manager BOOLEAN := v_role IN ('OWNER', 'ADMIN');
  v_today DATE := (clock_timestamp() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sale_returns', NULL, 'CASHIER',
    jsonb_build_object('sale_id', p_sale_id, 'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_returns', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.', NULL,
      jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  WITH filtered AS (
    SELECT sr.*, s.sale_number, s.cashier_user_id, s.sold_at,
           pr.full_name AS returned_by_name
    FROM public.sale_returns sr
    JOIN public.sales s ON s.id = sr.sale_id
    JOIN public.profiles pr ON pr.user_id = sr.returned_by
    WHERE (p_sale_id IS NULL OR sr.sale_id = p_sale_id)
      AND (p_from IS NULL
           OR (sr.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE >= p_from)
      AND (p_to IS NULL
           OR (sr.returned_at AT TIME ZONE 'Asia/Jakarta')::DATE <= p_to)
      AND (v_is_manager
           OR (s.cashier_user_id = v_actor
               AND (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE >= v_today - 6))
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY returned_at DESC, id DESC
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(
        (jsonb_build_object(
          'return_id', pg.id,
          'return_number', pg.return_number,
          'sale_id', pg.sale_id,
          'sale_number', pg.sale_number,
          'returned_at', pg.returned_at,
          'returned_by', pg.returned_by,
          'returned_by_name', pg.returned_by_name,
          'refund_method', pg.refund_method,
          'refund_total', pg.refund_total,
          'credit_reduction', pg.credit_reduction,
          'payout_amount', pg.payout_amount,
          'rounding_refunded', pg.rounding_refunded,
          'reason', pg.reason
        ) || CASE WHEN v_is_manager
          THEN jsonb_build_object('loss_amount', pg.loss_amount)
          ELSE '{}'::JSONB END)
        ORDER BY pg.returned_at DESC, pg.id DESC
      )
      FROM page pg
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 11. sale_get (CREATE OR REPLACE, tanda tangan sama): + returned_quantity
--     per baris + return_status header; sisa piutang memakai returned_total.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sale_get(
  p_sale_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_get';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_sale public.sales%ROWTYPE;
  v_is_manager BOOLEAN;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sales', p_sale_id::TEXT, 'CASHIER',
    jsonb_build_object('sale_id', p_sale_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_sale_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'sales', NULL, 'MD02',
      'sale_id wajib diisi.',
      NULL, jsonb_build_object('sale_id', p_sale_id)
    );
  END IF;

  SELECT * INTO v_sale FROM public.sales WHERE id = p_sale_id;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'sales', p_sale_id::TEXT, 'MD03',
      'Penjualan tidak ditemukan.',
      NULL, jsonb_build_object('sale_id', p_sale_id)
    );
  END IF;

  v_is_manager := v_role IN ('OWNER', 'ADMIN');
  IF NOT v_is_manager THEN
    IF v_sale.cashier_user_id IS DISTINCT FROM v_actor
       OR (v_sale.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE
          < (now() AT TIME ZONE 'Asia/Jakarta')::DATE - 6 THEN
      RETURN public.fn_stock_deny(
        v_action, 'sales', p_sale_id::TEXT, 'AUTH2',
        'Kasir hanya boleh melihat penjualannya sendiri dalam 7 hari terakhir.',
        NULL, jsonb_build_object('attempted_role', v_role, 'sale_id', p_sale_id)
      );
    END IF;
  END IF;

  SELECT jsonb_build_object(
    'sale_id', s.id,
    'sale_number', s.sale_number,
    'sold_at', s.sold_at,
    'status', s.status,
    'cashier_user_id', s.cashier_user_id,
    'cashier_user_name', cp.full_name,
    'cash_session_id', s.cash_session_id,
    'customer_id', s.customer_id,
    'customer_name', cu.name,
    'subtotal', s.subtotal,
    'discount_total', s.discount_total,
    'total_exact', s.total_exact,
    'rounding_amount', s.rounding_amount,
    'total_final', s.total_final,
    'cash_received', s.cash_received,
    'cash_due', s.cash_due,
    'change_given', s.change_given,
    'qris_amount', s.qris_amount,
    'transfer_amount', s.transfer_amount,
    'credit_amount', s.credit_amount,
    'receivable_id', r.id,
    'receivable_remaining', CASE WHEN r.id IS NULL THEN NULL
      ELSE r.original_amount - r.paid_total - r.returned_total END,
    'receivable_status', r.status,
    'return_status', CASE
      WHEN NOT EXISTS (
        SELECT 1 FROM public.sale_returns sr WHERE sr.sale_id = s.id
      ) THEN 'NONE'
      WHEN NOT EXISTS (
        SELECT 1 FROM public.sale_items si2
        WHERE si2.sale_id = s.id
          AND si2.quantity > COALESCE((
            SELECT SUM(sri.quantity) FROM public.sale_return_items sri
            WHERE sri.sale_item_id = si2.id
          ), 0)
      ) THEN 'FULL'
      ELSE 'PARTIAL'
    END,
    'has_discount', s.has_discount,
    'has_below_cost', s.has_below_cost,
    'gross_profit', CASE WHEN v_is_manager THEN (
      SELECT COALESCE(SUM(si.line_net - si.cogs_amount), 0)::BIGINT
      FROM public.sale_items si WHERE si.sale_id = s.id
    ) ELSE NULL END,
    'payments', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'method', sp.method, 'amount', sp.amount
      ) ORDER BY sp.method)
      FROM public.sale_payments sp WHERE sp.sale_id = s.id
    ), '[]'::JSONB),
    'lines', COALESCE((
      SELECT jsonb_agg(
        (jsonb_build_object(
          'line_no', si.line_no,
          'product_id', si.product_id,
          'sku', si.sku,
          'product_name', si.product_name,
          'unit_id', si.unit_id,
          'quantity', si.quantity,
          'base_quantity', si.base_quantity,
          'returned_quantity', COALESCE((
            SELECT SUM(sri.quantity) FROM public.sale_return_items sri
            WHERE sri.sale_item_id = si.id
          ), 0),
          'price_source', si.price_source,
          'unit_price', si.unit_price,
          'line_subtotal', si.line_subtotal,
          'discount_amount', si.discount_amount,
          'line_net', si.line_net
        ) || CASE WHEN v_is_manager THEN jsonb_build_object(
          'cogs_amount', si.cogs_amount,
          'gross_profit', si.line_net - si.cogs_amount,
          'below_cost', si.below_cost,
          'allocations', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
              'batch_id', ba.batch_id,
              'batch_code', b.batch_code,
              'quantity', ba.quantity,
              'unit_cost', ba.unit_cost
            ) ORDER BY b.received_at, b.id)
            FROM public.sale_batch_allocations ba
            JOIN public.inventory_batches b ON b.id = ba.batch_id
            WHERE ba.sale_item_id = si.id
          ), '[]'::JSONB)
        ) ELSE '{}'::JSONB END)
        ORDER BY si.line_no
      )
      FROM public.sale_items si WHERE si.sale_id = s.id
    ), '[]'::JSONB)
  ) INTO v_data
  FROM public.sales s
  JOIN public.profiles cp ON cp.user_id = s.cashier_user_id
  LEFT JOIN public.customers cu ON cu.id = s.customer_id
  LEFT JOIN public.receivables r ON r.sale_id = s.id
  WHERE s.id = p_sale_id;

  IF NOT v_is_manager THEN
    v_data := v_data - 'gross_profit';
  END IF;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 12. sale_list (CREATE OR REPLACE, tanda tangan sama): sisa piutang memakai
--     returned_total.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sale_list(
  p_from DATE DEFAULT NULL,
  p_to DATE DEFAULT NULL,
  p_customer_id UUID DEFAULT NULL,
  p_cashier_user_id UUID DEFAULT NULL,
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_list';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_is_manager BOOLEAN;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sales', NULL, 'CASHIER',
    jsonb_build_object('limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'sales', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  v_is_manager := v_role IN ('OWNER', 'ADMIN');

  WITH filtered AS (
    SELECT s.*
    FROM public.sales s
    WHERE CASE WHEN v_is_manager THEN
      (p_from IS NULL OR (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE >= p_from)
      AND (p_to IS NULL OR (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE <= p_to)
      AND (p_customer_id IS NULL OR s.customer_id = p_customer_id)
      AND (p_cashier_user_id IS NULL OR s.cashier_user_id = p_cashier_user_id)
    ELSE
      s.cashier_user_id = v_actor
      AND (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE
          >= (now() AT TIME ZONE 'Asia/Jakarta')::DATE - 6
    END
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY sold_at DESC, id DESC
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(
        (jsonb_build_object(
          'sale_id', pg.id,
          'sale_number', pg.sale_number,
          'sold_at', pg.sold_at,
          'status', pg.status,
          'cashier_user_id', pg.cashier_user_id,
          'cashier_user_name', cp.full_name,
          'cash_session_id', pg.cash_session_id,
          'customer_id', pg.customer_id,
          'customer_name', cu.name,
          'total_exact', pg.total_exact,
          'rounding_amount', pg.rounding_amount,
          'total_final', pg.total_final,
          'credit_amount', pg.credit_amount,
          'receivable_remaining', (
            SELECT r.original_amount - r.paid_total - r.returned_total
            FROM public.receivables r WHERE r.sale_id = pg.id
          ),
          'has_discount', pg.has_discount,
          'has_below_cost', pg.has_below_cost
        ) || CASE WHEN v_is_manager THEN jsonb_build_object(
          'cogs_amount', (
            SELECT COALESCE(SUM(si.cogs_amount), 0)::BIGINT
            FROM public.sale_items si WHERE si.sale_id = pg.id
          ),
          'gross_profit', (
            SELECT COALESCE(SUM(si.line_net - si.cogs_amount), 0)::BIGINT
            FROM public.sale_items si WHERE si.sale_id = pg.id
          )
        ) ELSE '{}'::JSONB END)
        ORDER BY pg.sold_at DESC, pg.id DESC
      )
      FROM page pg
      JOIN public.profiles cp ON cp.user_id = pg.cashier_user_id
      LEFT JOIN public.customers cu ON cu.id = pg.customer_id
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 13. receivable_summary_list & receivable_customer_get (CREATE OR REPLACE):
--     semua sisa/outstanding/terbuka memakai returned_total.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.receivable_summary_list(
  p_search TEXT DEFAULT NULL,
  p_only_outstanding BOOLEAN DEFAULT true,
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'receivable_summary_list';
  v_denial JSONB;
  v_search TEXT := NULLIF(btrim(p_search), '');
  v_phone_search TEXT;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'receivables', NULL, 'CASHIER',
    jsonb_build_object('search', p_search, 'only_outstanding', p_only_outstanding,
      'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'receivables', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  IF v_search IS NOT NULL THEN
    v_search := replace(replace(replace(v_search, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_');
    v_phone_search := regexp_replace(COALESCE(p_search, ''), '[[:space:]().-]', '', 'g');
    IF left(v_phone_search, 3) = '+62' THEN
      v_phone_search := '0' || substring(v_phone_search FROM 4);
    ELSIF left(v_phone_search, 2) = '62' THEN
      v_phone_search := '0' || substring(v_phone_search FROM 3);
    END IF;
  END IF;

  WITH per_customer AS (
    SELECT
      c.id AS customer_id,
      c.name AS customer_name,
      c.phone AS customer_phone,
      COALESCE(SUM(r.original_amount - r.paid_total - r.returned_total), 0)::BIGINT AS outstanding,
      count(r.id) FILTER (
        WHERE r.paid_total + r.returned_total < r.original_amount
      ) AS open_count,
      MIN(r.created_at) FILTER (
        WHERE r.paid_total + r.returned_total < r.original_amount
      ) AS oldest_open_at
    FROM public.customers c
    LEFT JOIN public.receivables r
      ON r.customer_id = c.id
     AND r.paid_total + r.returned_total < r.original_amount
    WHERE v_search IS NULL
       OR c.name ILIKE '%' || v_search || '%' ESCAPE E'\\'
       OR c.phone ILIKE '%' || v_search || '%' ESCAPE E'\\'
       OR c.phone_normalized ILIKE '%' || v_phone_search || '%' ESCAPE E'\\'
    GROUP BY c.id, c.name, c.phone
  ),
  filtered AS (
    SELECT * FROM per_customer
    WHERE COALESCE(p_only_outstanding, true) = false OR outstanding > 0
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY outstanding DESC, customer_name, customer_id
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'customer_id', pg.customer_id,
        'customer_name', pg.customer_name,
        'customer_phone', pg.customer_phone,
        'outstanding', pg.outstanding,
        'open_receivable_count', pg.open_count,
        'oldest_open_date', CASE WHEN pg.oldest_open_at IS NULL THEN NULL
          ELSE (pg.oldest_open_at AT TIME ZONE 'Asia/Jakarta')::DATE END
      ) ORDER BY pg.outstanding DESC, pg.customer_name, pg.customer_id)
      FROM page pg
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'totals', (
      SELECT jsonb_build_object(
        'total_outstanding', COALESCE(SUM(original_amount - paid_total - returned_total), 0)::BIGINT,
        'open_receivable_count', count(*) FILTER (
          WHERE paid_total + returned_total < original_amount
        )
      )
      FROM public.receivables
    ),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

CREATE OR REPLACE FUNCTION public.receivable_customer_get(
  p_customer_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'receivable_customer_get';
  v_denial JSONB;
  v_customer public.customers%ROWTYPE;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'receivables', p_customer_id::TEXT, 'CASHIER',
    jsonb_build_object('customer_id', p_customer_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_customer_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'receivables', NULL, 'MD02',
      'customer_id wajib diisi.',
      NULL, jsonb_build_object('customer_id', p_customer_id)
    );
  END IF;

  SELECT * INTO v_customer FROM public.customers WHERE id = p_customer_id;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'MD03',
      'Pelanggan tidak ditemukan.',
      NULL, jsonb_build_object('customer_id', p_customer_id)
    );
  END IF;

  SELECT jsonb_build_object(
    'customer_id', v_customer.id,
    'customer_name', v_customer.name,
    'customer_phone', v_customer.phone,
    'customer_category', v_customer.category,
    'customer_is_active', v_customer.is_active,
    'outstanding', COALESCE((
      SELECT SUM(r.original_amount - r.paid_total - r.returned_total)::BIGINT
      FROM public.receivables r
      WHERE r.customer_id = v_customer.id
        AND r.paid_total + r.returned_total < r.original_amount
    ), 0),
    'open_receivable_count', (
      SELECT count(*) FROM public.receivables r
      WHERE r.customer_id = v_customer.id
        AND r.paid_total + r.returned_total < r.original_amount
    ),
    'receivables', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'receivable_id', r.id,
        'sale_id', r.sale_id,
        'sale_number', s.sale_number,
        'sold_at', s.sold_at,
        'created_at', r.created_at,
        'original_amount', r.original_amount,
        'paid_total', r.paid_total,
        'returned_total', r.returned_total,
        'remaining', r.original_amount - r.paid_total - r.returned_total,
        'status', r.status
      ) ORDER BY r.created_at, r.id)
      FROM public.receivables r
      JOIN public.sales s ON s.id = r.sale_id
      WHERE r.customer_id = v_customer.id
    ), '[]'::JSONB),
    'payments', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'payment_id', rp.id,
        'payment_group_id', rp.payment_group_id,
        'payment_number', rp.payment_number,
        'receivable_id', rp.receivable_id,
        'sale_number', s.sale_number,
        'amount', rp.amount,
        'method', rp.method,
        'paid_at', rp.paid_at,
        'note', rp.note,
        'received_by_name', pr.full_name
      ) ORDER BY rp.paid_at DESC, rp.id DESC)
      FROM (
        SELECT * FROM public.receivable_payments
        WHERE customer_id = v_customer.id
        ORDER BY paid_at DESC, id DESC
        LIMIT 50
      ) rp
      JOIN public.receivables r ON r.id = rp.receivable_id
      JOIN public.sales s ON s.id = r.sale_id
      JOIN public.profiles pr ON pr.user_id = rp.received_by
    ), '[]'::JSONB)
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 14. receivable_payment_record (CREATE OR REPLACE, tanda tangan sama):
--     kunci & alokasi piutang terbuka memakai sisa
--     original_amount - paid_total - returned_total; status PAID bila
--     paid_total + returned_total = original_amount.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.receivable_payment_record(
  p_customer_id UUID DEFAULT NULL,
  p_amount BIGINT DEFAULT NULL,
  p_method TEXT DEFAULT NULL,
  p_approval_id UUID DEFAULT NULL,
  p_note TEXT DEFAULT NULL,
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
  v_action CONSTANT TEXT := 'receivable_payment_record';
  v_scope CONSTANT TEXT := 'receivable_payment_record';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_method TEXT := upper(btrim(COALESCE(p_method, '')));
  v_note TEXT := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_cash_session public.cash_sessions%ROWTYPE;
  v_row RECORD;
  v_total_outstanding BIGINT := 0;
  v_left BIGINT;
  v_pay BIGINT;
  v_new_paid BIGINT;
  v_new_status TEXT;
  v_group_id UUID := gen_random_uuid();
  v_payment_number TEXT;
  v_paid_at TIMESTAMPTZ;
  v_payment_id UUID;
  v_allocations JSONB := '[]'::JSONB;
  v_touched INTEGER := 0;
  v_subject JSONB;
  v_consume JSONB;
  v_post JSONB;
  v_fail JSONB;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'receivables', p_customer_id::TEXT, 'CASHIER',
    jsonb_build_object('customer_id', p_customer_id, 'amount', p_amount,
      'method', p_method, 'has_approval', p_approval_id IS NOT NULL)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_request_hash := md5(jsonb_build_object(
    'customer_id', p_customer_id,
    'amount', p_amount,
    'method', v_method,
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

  IF p_customer_id IS NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', NULL, 'MD02',
      'customer_id wajib diisi.', NULL, jsonb_build_object('customer_id', p_customer_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF p_amount IS NULL OR p_amount <= 0 THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'MD02',
      'Jumlah pembayaran harus bilangan bulat Rupiah lebih dari 0.',
      NULL, jsonb_build_object('amount', p_amount)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_method NOT IN ('CASH', 'TRANSFER') THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'MD02',
      'Metode pembayaran harus CASH atau TRANSFER.',
      NULL, jsonb_build_object('method', v_method)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_note IS NOT NULL AND length(v_note) > 500 THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'MD02',
      'Catatan maksimal 500 karakter.',
      NULL, jsonb_build_object('note_length', length(v_note))
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.customers WHERE id = p_customer_id) THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'MD03',
      'Pelanggan tidak ditemukan.', NULL, jsonb_build_object('customer_id', p_customer_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_role IN ('OWNER', 'ADMIN') AND p_approval_id IS NOT NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'MD02',
      'Persetujuan tidak diperlukan untuk pembayaran oleh pemilik atau admin.',
      NULL, jsonb_build_object('approval_id', p_approval_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  -- Kunci semua piutang terbuka pelanggan dalam urutan tetap (tertua dulu).
  FOR v_row IN
    SELECT id, original_amount, paid_total, returned_total
    FROM public.receivables
    WHERE customer_id = p_customer_id
      AND paid_total + returned_total < original_amount
    ORDER BY created_at, id
    FOR UPDATE
  LOOP
    v_total_outstanding := v_total_outstanding
      + (v_row.original_amount - v_row.paid_total - v_row.returned_total);
  END LOOP;

  IF v_total_outstanding = 0 THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'RCV01',
      'Tidak ada piutang terbuka untuk pelanggan ini.',
      NULL, jsonb_build_object('customer_id', p_customer_id, 'total_outstanding', 0)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF p_amount > v_total_outstanding THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'RCV02',
      'Pembayaran melebihi saldo piutang pelanggan.',
      NULL, jsonb_build_object(
        'customer_id', p_customer_id, 'amount', p_amount,
        'total_outstanding', v_total_outstanding
      )
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  -- Tunai wajib sesi kas OPEN (CSH03) sebelum persetujuan dikonsumsi.
  IF v_method = 'CASH' THEN
    SELECT * INTO v_cash_session FROM public.cash_sessions
    WHERE status = 'OPEN'
    ORDER BY opened_at, id
    LIMIT 1
    FOR UPDATE;
    IF NOT FOUND THEN
      v_denial := public.fn_stock_deny(
        v_action, 'receivables', p_customer_id::TEXT, 'CSH03',
        'Buka kas terlebih dahulu.',
        NULL, jsonb_build_object()
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
  END IF;

  IF v_role = 'CASHIER' AND p_approval_id IS NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'receivables', p_customer_id::TEXT, 'APR01',
      'Persetujuan tidak ditemukan.',
      NULL, jsonb_build_object('action', 'RECEIVABLE_PAYMENT')
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  v_subject := jsonb_build_object(
    'op', 'RECEIVABLE_PAYMENT',
    'customer_id', p_customer_id,
    'method', v_method
  );

  -- ================================================================
  -- Savepoint: konsumsi persetujuan + seluruh tulisan. Kegagalan
  -- sentinel P0001 me-rollback sub-blok (persetujuan tidak terbakar).
  -- ================================================================
  BEGIN
    IF v_role = 'CASHIER' THEN
      v_consume := public.fn_approval_consume(
        p_approval_id, 'RECEIVABLE_PAYMENT', v_subject, p_amount,
        'receivable:' || v_group_id::TEXT
      );
      IF v_consume->>'ok' IS DISTINCT FROM 'true' THEN
        v_fail := v_consume;
        RAISE EXCEPTION 'receivable approval failed' USING ERRCODE = 'P0001';
      END IF;
    END IF;

    v_payment_number := public.fn_receivable_next_doc_number();
    v_paid_at := clock_timestamp();
    v_left := p_amount;

    FOR v_row IN
      SELECT id, sale_id, original_amount, paid_total, returned_total
      FROM public.receivables
      WHERE customer_id = p_customer_id
        AND paid_total + returned_total < original_amount
      ORDER BY created_at, id
      FOR UPDATE
    LOOP
      EXIT WHEN v_left <= 0;

      v_pay := LEAST(
        v_row.original_amount - v_row.paid_total - v_row.returned_total,
        v_left
      );
      v_new_paid := v_row.paid_total + v_pay;
      v_new_status := CASE
        WHEN v_new_paid + v_row.returned_total >= v_row.original_amount THEN 'PAID'
        ELSE 'OPEN'
      END;

      INSERT INTO public.receivable_payments (
        payment_group_id, payment_number, receivable_id, customer_id, amount,
        method, paid_at, received_by, approval_id, cash_session_id, note
      ) VALUES (
        v_group_id, v_payment_number, v_row.id, p_customer_id, v_pay,
        v_method, v_paid_at, v_actor,
        CASE WHEN v_role = 'CASHIER' THEN p_approval_id ELSE NULL END,
        CASE WHEN v_method = 'CASH' THEN v_cash_session.id ELSE NULL END,
        v_note
      ) RETURNING id INTO v_payment_id;

      PERFORM set_config('app.receivable_pay', 'on', true);
      UPDATE public.receivables
      SET paid_total = v_new_paid, status = v_new_status
      WHERE id = v_row.id;
      PERFORM set_config('app.receivable_pay', 'off', true);

      v_allocations := v_allocations || jsonb_build_array(jsonb_build_object(
        'payment_id', v_payment_id,
        'receivable_id', v_row.id,
        'sale_id', v_row.sale_id,
        'amount', v_pay,
        'paid_total', v_new_paid,
        'remaining', v_row.original_amount - v_new_paid - v_row.returned_total,
        'status', v_new_status
      ));
      v_touched := v_touched + 1;
      v_left := v_left - v_pay;
    END LOOP;

    IF v_method = 'CASH' THEN
      v_post := public.fn_cash_movement_post(
        v_cash_session.id, 'RECEIVABLE_CASH', p_amount,
        'RECEIVABLE_PAYMENT', v_group_id::TEXT, NULL, v_note,
        CASE WHEN v_role = 'CASHIER' THEN p_approval_id ELSE NULL END
      );
      IF v_post->>'ok' IS DISTINCT FROM 'true' THEN
        v_fail := v_post;
        RAISE EXCEPTION 'receivable cash post failed' USING ERRCODE = 'P0001';
      END IF;
    END IF;

    PERFORM public.fn_stock_audit_write(
      'RECEIVABLE_PAYMENT', 'receivables', p_customer_id::TEXT, 'SUCCESS',
      NULL,
      jsonb_build_object(
        'payment_group_id', v_group_id,
        'payment_number', v_payment_number,
        'customer_id', p_customer_id,
        'amount', p_amount,
        'method', v_method,
        'receivable_count', v_touched,
        'total_outstanding_before', v_total_outstanding,
        'remaining_total_after', v_total_outstanding - p_amount
      ),
      v_note
    );
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_fail);
    RETURN v_fail;
  END;

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'payment_group_id', v_group_id,
    'payment_number', v_payment_number,
    'customer_id', p_customer_id,
    'amount', p_amount,
    'method', v_method,
    'paid_at', v_paid_at,
    'note', v_note,
    'allocations', v_allocations,
    'receivable_count', v_touched,
    'total_outstanding_before', v_total_outstanding,
    'remaining_total_after', v_total_outstanding - p_amount,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 15. ACL: fungsi internal tanpa GRANT klien; RPC publik ke authenticated.
--     (CREATE OR REPLACE mempertahankan ACL RPC lama; ditegaskan ulang.)
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_sale_returns_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_sale_return_calculate(UUID, JSONB, TEXT, UUID, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_receivables_guard()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_next_doc_number(TEXT)
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.sale_returnable_get(UUID, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_returnable_get(UUID, UUID, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_return_preview(UUID, JSONB, TEXT, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_return_preview(UUID, JSONB, TEXT, UUID, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_return_create(
  UUID, JSONB, TEXT, TEXT, UUID, UUID, UUID, BIGINT
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_return_create(
  UUID, JSONB, TEXT, TEXT, UUID, UUID, UUID, BIGINT
) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_return_get(UUID, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_return_get(UUID, UUID, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_return_list(
  UUID, DATE, DATE, INTEGER, INTEGER, UUID, BIGINT
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_return_list(
  UUID, DATE, DATE, INTEGER, INTEGER, UUID, BIGINT
) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_get(UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_list(DATE, DATE, UUID, UUID, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_list(DATE, DATE, UUID, UUID, INTEGER, INTEGER) TO authenticated;

REVOKE ALL ON FUNCTION public.receivable_summary_list(TEXT, BOOLEAN, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.receivable_summary_list(TEXT, BOOLEAN, INTEGER, INTEGER) TO authenticated;

REVOKE ALL ON FUNCTION public.receivable_customer_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.receivable_customer_get(UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.receivable_payment_record(
  UUID, BIGINT, TEXT, UUID, TEXT, UUID, UUID, BIGINT
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.receivable_payment_record(
  UUID, BIGINT, TEXT, UUID, TEXT, UUID, UUID, BIGINT
) TO authenticated;

