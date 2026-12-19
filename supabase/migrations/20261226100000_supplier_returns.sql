-- ============================================================================
-- 20261226100000_supplier_returns.sql
-- Tahap 8b-2: retur supplier (database + RPC saja, TANPA UI).
--
-- Migration ini TIDAK mengubah berkas migration lama. Perubahan objek lama
-- dilakukan lewat CREATE OR REPLACE / ALTER di sini:
--   - Tabel baru purchase_returns, purchase_return_items,
--     purchase_return_allocations (append-only, RLS ENABLE+FORCE, SELECT
--     langsung hanya OWNER/ADMIN, tanpa GRANT tulis).
--   - Tabel purchases: tambah kolom returned_total + CHECK
--     paid_total + returned_total <= total; payment_status diperluas agar
--     PAID bila paid_total + returned_total = total (DROP/ADD constraint).
--   - fn_purchases_guard (CREATE OR REPLACE): izinkan perubahan
--     returned_total/payment_status lewat GUC app.purchase_return = 'on';
--     jalur app.purchase_pak tetap berfungsi persis.
--   - purchase_get & purchase_list (CREATE OR REPLACE, tanda tangan sama):
--     tambah returned_total + return_status; sisa utang =
--     total − paid_total − returned_total.
--   - fn_stock_next_doc_number (CREATE OR REPLACE): terima prefiks PRT
--     (format PRT-YYYYMM-NNN); semua prefiks lama tetap diizinkan.
--
-- Aturan retur supplier:
--   - Hanya OWNER/ADMIN; kasir -> AUTH2. Wajib alasan 3..500 karakter
--     setelah btrim -> PRT04.
--   - Retur mengacu purchase_items pembelian asal. Parsial dan berkali-kali
--     boleh. Tidak ada batas hari.
--   - Stok keluar dari batch pembelian itu sendiri (purchase_items.batch_id)
--     lewat fn_stock_apply_movement('RETURN_OUT', ...,
--     reference_type='PURCHASE_RETURN', reference_id=id retur) urut tetap
--     (product_id, batch_id, location_id); ambil dari lokasi tempat batch
--     masih punya saldo; bila total saldo batch kurang -> PRT03 (sertakan
--     available dalam error); jangan pernah saldo negatif.
--   - Nilai retur per baris = ROUND(line_net * qty_retur / quantity)
--     (setengah naik), dibatasi sisa nilai baris; bila retur habiskan seluruh
--     sisa kuantitas baris, nilai = sisa nilai persis.
--   - Penyelesaian otomatis: payable_reduction = LEAST(nilai_retur,
--     sisa_utang) dengan sisa_utang = total − paid_total − returned_total;
--     sisanya refund_received (dicatat saja, tidak menyentuh laci kas).
--   - Utang pembelian: returned_total ditambah; payment_status PAID bila
--     paid_total + returned_total = total.
--   - Idempotensi api_idempotency_reserve/complete; seluruh tulisan atomik.
--   - Audit PURCHASE_RETURN (nomor retur, nomor pembelian, total, alasan;
--     tanpa HPP/PIN).
-- Kode baru: PRT01 (pembelian/baris tidak valid), PRT02 (kuantitas > sisa),
-- PRT03 (stok batch tidak cukup), PRT04 (alasan/kuantitas/input tidak valid).
-- Kode lama dipakai ulang: MD02, MD03, AUTH1/2/3, IDE01.
-- Utang teknis: penggantian barang oleh supplier, jurnal & notifikasi
-- (Tahap 9) belum ada.

-- ---------------------------------------------------------------------------
-- 1. Tabel purchase_returns.
-- ---------------------------------------------------------------------------
CREATE TABLE public.purchase_returns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  return_number TEXT NOT NULL UNIQUE
    CHECK (return_number ~ '^PRT-[0-9]{6}-[0-9]{3,}$'),
  purchase_id UUID NOT NULL REFERENCES public.purchases(id) ON DELETE RESTRICT,
  returned_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  returned_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  reason TEXT NOT NULL CHECK (length(btrim(reason)) BETWEEN 3 AND 500),
  total_value BIGINT NOT NULL CHECK (total_value >= 0),
  payable_reduction BIGINT NOT NULL CHECK (payable_reduction >= 0),
  refund_received BIGINT NOT NULL CHECK (refund_received >= 0),
  CONSTRAINT chk_purchase_returns_value_split
    CHECK (payable_reduction + refund_received = total_value)
);

CREATE INDEX idx_purchase_returns_purchase ON public.purchase_returns (purchase_id);
CREATE INDEX idx_purchase_returns_returned_at ON public.purchase_returns (returned_at DESC);

-- ---------------------------------------------------------------------------
-- 2. Tabel purchase_return_items.
-- ---------------------------------------------------------------------------
CREATE TABLE public.purchase_return_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  return_id UUID NOT NULL REFERENCES public.purchase_returns(id) ON DELETE RESTRICT,
  purchase_item_id UUID NOT NULL REFERENCES public.purchase_items(id) ON DELETE RESTRICT,
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  batch_id UUID NOT NULL REFERENCES public.inventory_batches(id) ON DELETE RESTRICT,
  quantity NUMERIC(18,3) NOT NULL CHECK (quantity > 0),
  base_quantity NUMERIC(18,3) NOT NULL CHECK (base_quantity > 0),
  value BIGINT NOT NULL CHECK (value >= 0),
  UNIQUE (return_id, purchase_item_id)
);

CREATE INDEX idx_purchase_return_items_return ON public.purchase_return_items (return_id);
CREATE INDEX idx_purchase_return_items_item ON public.purchase_return_items (purchase_item_id);

-- ---------------------------------------------------------------------------
-- 3. Tabel purchase_return_allocations.
-- ---------------------------------------------------------------------------
CREATE TABLE public.purchase_return_allocations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  return_item_id UUID NOT NULL REFERENCES public.purchase_return_items(id) ON DELETE RESTRICT,
  location_id UUID NOT NULL REFERENCES public.stock_locations(id) ON DELETE RESTRICT,
  quantity NUMERIC(18,3) NOT NULL CHECK (quantity > 0),
  stock_movement_id UUID REFERENCES public.stock_movements(id) ON DELETE RESTRICT
);

CREATE INDEX idx_purchase_return_allocations_item ON public.purchase_return_allocations (return_item_id);

-- ---------------------------------------------------------------------------
-- 4. Append-only guard: 3 tabel baru.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_purchase_returns_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'Data retur supplier bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;

CREATE TRIGGER trg_purchase_returns_append_only
  BEFORE UPDATE OR DELETE ON public.purchase_returns
  FOR EACH ROW EXECUTE FUNCTION public.fn_purchase_returns_append_only();
CREATE TRIGGER trg_purchase_returns_no_truncate
  BEFORE TRUNCATE ON public.purchase_returns
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_purchase_returns_append_only();

CREATE OR REPLACE FUNCTION public.fn_purchase_return_items_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'Item retur supplier bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;

CREATE TRIGGER trg_purchase_return_items_append_only
  BEFORE UPDATE OR DELETE ON public.purchase_return_items
  FOR EACH ROW EXECUTE FUNCTION public.fn_purchase_return_items_append_only();
CREATE TRIGGER trg_purchase_return_items_no_truncate
  BEFORE TRUNCATE ON public.purchase_return_items
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_purchase_return_items_append_only();

CREATE OR REPLACE FUNCTION public.fn_purchase_return_allocations_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'Alokasi retur supplier bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;

CREATE TRIGGER trg_purchase_return_allocations_append_only
  BEFORE UPDATE OR DELETE ON public.purchase_return_allocations
  FOR EACH ROW EXECUTE FUNCTION public.fn_purchase_return_allocations_append_only();
CREATE TRIGGER trg_purchase_return_allocations_no_truncate
  BEFORE TRUNCATE ON public.purchase_return_allocations
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_purchase_return_allocations_append_only();

-- ---------------------------------------------------------------------------
-- 5. RLS ENABLE+FORCE; SELECT langsung hanya OWNER/ADMIN; tanpa GRANT tulis.
-- ---------------------------------------------------------------------------
ALTER TABLE public.purchase_returns ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_returns FORCE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_return_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_return_items FORCE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_return_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_return_allocations FORCE ROW LEVEL SECURITY;

CREATE POLICY purchase_returns_select_owner_admin ON public.purchase_returns
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));
CREATE POLICY purchase_return_items_select_owner_admin ON public.purchase_return_items
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));
CREATE POLICY purchase_return_allocations_select_owner_admin ON public.purchase_return_allocations
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

REVOKE ALL ON TABLE public.purchase_returns, public.purchase_return_items, public.purchase_return_allocations
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.purchase_returns, public.purchase_return_items, public.purchase_return_allocations
  TO authenticated;

-- ---------------------------------------------------------------------------
-- 6. purchases: tambah returned_total; payment_status memperhitungkan
--    returned_total; returned_total hanya lewat GUC app.purchase_return.
-- ---------------------------------------------------------------------------
ALTER TABLE public.purchases
  ADD COLUMN IF NOT EXISTS returned_total BIGINT NOT NULL DEFAULT 0;

ALTER TABLE public.purchases
  DROP CONSTRAINT IF EXISTS chk_purchases_payment_status;
ALTER TABLE public.purchases
  ADD CONSTRAINT chk_purchases_payment_status
    CHECK (
      (paid_total = 0 AND returned_total = 0 AND total > 0 AND payment_status = 'UNPAID')
      OR (paid_total + returned_total > 0 AND paid_total + returned_total < total AND payment_status = 'PARTIAL')
      OR (paid_total + returned_total = total AND payment_status = 'PAID')
      OR (total = 0 AND payment_status = 'PAID')
    );

ALTER TABLE public.purchases
  DROP CONSTRAINT IF EXISTS chk_purchases_paid_range;
ALTER TABLE public.purchases
  ADD CONSTRAINT chk_purchases_paid_range
    CHECK (paid_total >= 0 AND paid_total <= total
           AND returned_total >= 0 AND returned_total <= total
           AND paid_total + returned_total <= total);

-- ---------------------------------------------------------------------------
-- 7. fn_purchases_guard (CREATE OR REPLACE): izinkan perubahan
--    returned_total/payment_status lewat GUC app.purchase_return = 'on';
--    jalur app.purchase_pak tetap berfungsi persis.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_purchases_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_expected TEXT;
  v_pay_change BOOLEAN;
  v_ret_change BOOLEAN;
  v_status_change BOOLEAN;
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'purchases bersifat append-only: DELETE tidak diizinkan'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.doc_number IS DISTINCT FROM OLD.doc_number
     OR NEW.purchase_date IS DISTINCT FROM OLD.purchase_date
     OR NEW.supplier_id IS DISTINCT FROM OLD.supplier_id
     OR NEW.supplier_name IS DISTINCT FROM OLD.supplier_name
     OR NEW.supplier_invoice IS DISTINCT FROM OLD.supplier_invoice
     OR NEW.location_id IS DISTINCT FROM OLD.location_id
     OR NEW.subtotal IS DISTINCT FROM OLD.subtotal
     OR NEW.discount IS DISTINCT FROM OLD.discount
     OR NEW.total IS DISTINCT FROM OLD.total
     OR NEW.note IS DISTINCT FROM OLD.note
     OR NEW.created_at IS DISTINCT FROM OLD.created_at
     OR NEW.created_by IS DISTINCT FROM OLD.created_by THEN
    RAISE EXCEPTION 'Dokumen pembelian bersifat append-only: kolom selain pembayaran dan retur tidak dapat diubah.'
      USING ERRCODE = '42501';
  END IF;

  v_pay_change := NEW.paid_total IS DISTINCT FROM OLD.paid_total;
  v_ret_change := NEW.returned_total IS DISTINCT FROM OLD.returned_total;
  v_status_change := NEW.payment_status IS DISTINCT FROM OLD.payment_status;

  -- Perubahan paid_total -> jalur pembayaran (app.purchase_pay).
  IF v_pay_change THEN
    IF current_setting('app.purchase_pay', true) IS DISTINCT FROM 'on' THEN
      RAISE EXCEPTION 'paid_total hanya boleh diubah lewat fungsi pembayaran internal.'
        USING ERRCODE = '42501';
    END IF;
    IF NEW.paid_total < 0 OR NEW.paid_total > NEW.total THEN
      RAISE EXCEPTION 'paid_total di luar rentang 0..total'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  -- Perubahan returned_total -> jalur retur supplier (app.purchase_return).
  IF v_ret_change THEN
    IF current_setting('app.purchase_return', true) IS DISTINCT FROM 'on' THEN
      RAISE EXCEPTION 'returned_total hanya boleh diubah lewat fungsi retur supplier internal.'
        USING ERRCODE = '42501';
    END IF;
    IF NEW.returned_total < 0 OR NEW.returned_total > NEW.total THEN
      RAISE EXCEPTION 'returned_total di luar rentang 0..total'
        USING ERRCODE = '23514';
    END IF;
    IF NEW.paid_total + NEW.returned_total > NEW.total THEN
      RAISE EXCEPTION 'paid_total + returned_total melebihi total'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  -- Perubahan payment_status: diizinkan hanya lewat salah satu jalur di atas.
  IF v_status_change THEN
    IF NOT ( (v_pay_change AND current_setting('app.purchase_pay', true) = 'on')
          OR (v_ret_change AND current_setting('app.purchase_return', true) = 'on') ) THEN
      RAISE EXCEPTION 'payment_status hanya boleh diubah lewat fungsi internal pembayaran atau retur.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Konsistensi payment_status dengan paid_total + returned_total (rumus baru).
  IF v_pay_change OR v_ret_change OR v_status_change THEN
    v_expected := CASE
      WHEN NEW.paid_total = 0 AND NEW.returned_total = 0 AND NEW.total > 0 THEN 'UNPAID'
      WHEN NEW.paid_total + NEW.returned_total < NEW.total THEN 'PARTIAL'
      ELSE 'PAID'
    END;
    IF NEW.payment_status <> v_expected THEN
      RAISE EXCEPTION 'payment_status tidak konsisten dengan paid_total/returned_total/total.'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

-- ---------------------------------------------------------------------------
-- 8. fn_stock_next_doc_number (CREATE OR REPLACE): terima prefiks PRT;
--    semua prefiks lama tetap diizinkan.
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
  IF v_prefix NOT IN ('TRF', 'REQ', 'RET', 'VOID', 'PRT') THEN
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
-- 9. Fungsi internal hitung retur supplier (satu sumber untuk preview &
--    create). Tidak menulis apa pun. Pelanggaran bisnis dikembalikan sebagai
--    data.violation agar caller memutuskan kode galat.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_purchase_return_calculate(
  p_purchase_id UUID,
  p_items JSONB,
  p_actor UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'purchase_return_calculate';
  v_purchase public.purchases%ROWTYPE;
  v_today DATE := (clock_timestamp() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_item JSONB;
  v_idx INTEGER := 0;
  v_pi public.purchase_items%ROWTYPE;
  v_returned_qty NUMERIC(18,3) := 0;
  v_returned_value BIGINT := 0;
  v_remaining_qty NUMERIC(18,3);
  v_remaining_value BIGINT;
  v_qty_retur NUMERIC(18,3);
  v_base_retur NUMERIC(18,3);
  v_value_retur BIGINT;
  v_total_value BIGINT := 0;
  v_sisa_utang BIGINT;
  v_payable_reduction BIGINT := 0;
  v_refund_received BIGINT := 0;
  v_items_out JSONB := '[]'::JSONB;
  v_violation TEXT := NULL;
  v_loc_stock RECORD;
  v_loc_total NUMERIC(18,3) := 0;
  v_alloc_plan JSONB := '[]'::JSONB;
  v_receiving_loc_id UUID;
  v_still_open INTEGER := 0;
BEGIN
  IF p_purchase_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchase_returns', NULL, 'PRT01',
      'purchase_id wajib diisi.', NULL, jsonb_build_object('purchase_id', p_purchase_id)
    );
  END IF;

  SELECT * INTO v_purchase FROM public.purchases WHERE id = p_purchase_id;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchase_returns', p_purchase_id::TEXT, 'PRT01',
      'Pembelian tidak ditemukan.', NULL, jsonb_build_object('purchase_id', p_purchase_id)
    );
  END IF;

  IF v_purchase.supplier_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchase_returns', p_purchase_id::TEXT, 'PRT01',
      'Pembelian supplier sementara tidak memiliki utang yang dapat diretur.',
      NULL, jsonb_build_object('purchase_id', p_purchase_id)
    );
  END IF;

  v_sisa_utang := v_purchase.total - v_purchase.paid_total - v_purchase.returned_total;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchase_returns', p_purchase_id::TEXT, 'PRT01',
      'p_items harus berupa array.', NULL, jsonb_build_object('p_items', p_items)
    );
  END IF;

  IF jsonb_array_length(p_items) < 1 THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchase_returns', p_purchase_id::TEXT, 'PRT01',
      'Minimal satu item wajib diretur.', NULL, jsonb_build_object('item_count', 0)
    );
  END IF;

  SELECT location_id INTO v_receiving_loc_id FROM public.purchases WHERE id = p_purchase_id;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_items) ORDER BY (value->>'purchase_item_id') NULLS FIRST
  LOOP
    v_idx := v_idx + 1;

    IF jsonb_typeof(v_item) <> 'object' THEN
      RETURN public.fn_stock_deny(
        v_action, 'purchase_returns', p_purchase_id::TEXT, 'PRT01',
        'Setiap item harus berupa objek.', NULL, jsonb_build_object('item', v_item)
      );
    END IF;

    v_pi.id := public.fn_stock_parse_uuid(v_item->>'purchase_item_id');
    IF v_pi.id IS NULL THEN
      RETURN public.fn_stock_deny(
        v_action, 'purchase_returns', p_purchase_id::TEXT, 'PRT01',
        'purchase_item_id wajib berupa UUID valid.',
        NULL, jsonb_build_object('purchase_item_id', v_item->>'purchase_item_id')
      );
    END IF;

    SELECT * INTO v_pi FROM public.purchase_items WHERE id = v_pi.id AND purchase_id = p_purchase_id;
    IF NOT FOUND THEN
      RETURN public.fn_stock_deny(
        v_action, 'purchase_returns', p_purchase_id::TEXT, 'PRT01',
        'Baris pembelian tidak ditemukan atau bukan milik pembelian ini.',
        NULL, jsonb_build_object('purchase_item_id', v_pi.id::TEXT, 'purchase_id', p_purchase_id)
      );
    END IF;

    -- Cek duplikat purchase_item_id dalam satu permintaan.
    IF EXISTS (
      SELECT 1 FROM jsonb_array_elements(v_items_out) e WHERE e->>'purchase_item_id' = v_pi.id::TEXT
    ) THEN
      RETURN public.fn_stock_deny(
        v_action, 'purchase_returns', p_purchase_id::TEXT, 'PRT01',
        'Baris pembelian yang sama tidak boleh muncul lebih dari sekali.',
        NULL, jsonb_build_object('purchase_item_id', v_pi.id::TEXT)
      );
    END IF;

    -- Sisa yang dapat diretur (kuantitas - sudah diretur).
    SELECT COALESCE(SUM(quantity), 0) INTO v_returned_qty
    FROM public.purchase_return_items pri
    JOIN public.purchase_returns pr ON pr.id = pri.return_id
    WHERE pri.purchase_item_id = v_pi.id;

    v_remaining_qty := v_pi.quantity - v_returned_qty;
    v_remaining_value := v_pi.line_net - COALESCE((
      SELECT SUM(pri.value) FROM public.purchase_return_items pri
      JOIN public.purchase_returns pr ON pr.id = pri.return_id
      WHERE pri.purchase_item_id = v_pi.id
    ), 0);

    v_qty_retur := public.fn_stock_parse_numeric(v_item->>'quantity');
    IF v_qty_retur IS NULL OR v_qty_retur <= 0 OR v_qty_retur <> round(v_qty_retur, 3) THEN
      RETURN public.fn_stock_deny(
        v_action, 'purchase_returns', p_purchase_id::TEXT, 'PRT04',
        'Kuantitas retur harus lebih dari 0 dan maksimal tiga angka desimal.',
        NULL, jsonb_build_object('purchase_item_id', v_pi.id::TEXT, 'quantity', v_item->>'quantity')
      );
    END IF;

    IF v_qty_retur > v_remaining_qty THEN
      RETURN public.fn_stock_deny(
        v_action, 'purchase_returns', p_purchase_id::TEXT, 'PRT02',
        'Kuantitas retur melebihi sisa yang dapat diretur.',
        NULL, jsonb_build_object(
          'purchase_item_id', v_pi.id::TEXT,
          'quantity_requested', v_qty_retur,
          'quantity_returnable', v_remaining_qty
        )
      );
    END IF;

    v_base_retur := v_qty_retur * v_pi.factor_to_base;
    IF v_base_retur <> round(v_base_retur, 3) THEN
      RETURN public.fn_stock_deny(
        v_action, 'purchase_returns', p_purchase_id::TEXT, 'PRT04',
        'Konversi kuantitas retur menghasilkan pecahan lebih dari 3 desimal.',
        NULL, jsonb_build_object('purchase_item_id', v_pi.id::TEXT, 'base_quantity', v_base_retur)
      );
    END IF;

    -- Nilai retur proporsional (setengah naik), dibatasi sisa nilai baris.
    IF v_qty_retur >= v_remaining_qty THEN
      v_value_retur := v_remaining_value;
    ELSE
      v_value_retur := round(v_pi.line_net * v_qty_retur / v_pi.quantity)::BIGINT;
    END IF;

    -- Stok batch tersedia (jumlah semua lokasi), urutan: lokasi penerimaan dulu.
    v_loc_total := 0;
    v_alloc_plan := '[]'::JSONB;
    FOR v_loc_stock IN
      SELECT ibb.location_id, sl.code, ibb.quantity
      FROM public.inventory_batch_balances ibb
      JOIN public.stock_locations sl ON sl.id = ibb.location_id
      WHERE ibb.batch_id = v_pi.batch_id
      ORDER BY (ibb.location_id = v_receiving_loc_id) DESC, sl.code
    LOOP
      v_loc_total := v_loc_total + v_loc_stock.quantity;
    END LOOP;

    IF v_loc_total < v_base_retur THEN
      v_violation := 'PRT03';
      EXIT;
    END IF;

    v_total_value := v_total_value + v_value_retur;

    v_items_out := v_items_out || jsonb_build_array(jsonb_build_object(
      'purchase_item_id', v_pi.id,
      'product_id', v_pi.product_id,
      'unit_id', v_pi.unit_id,
      'batch_id', v_pi.batch_id,
      'quantity_retur', v_qty_retur,
      'base_quantity_retur', v_base_retur,
      'value_retur', v_value_retur,
      'quantity_beli', v_pi.quantity,
      'line_net', v_pi.line_net,
      'quantity_sisa', v_remaining_qty,
      'value_sisa', v_remaining_value,
      'stok_tersedia', v_loc_total,
      'allocasi', '[]'::JSONB
    ));
  END LOOP;

  -- is_full_return: setiap baris pembelian telah diretur hingga habis.
  SELECT count(*) INTO v_still_open
  FROM public.purchase_items pi
  WHERE pi.purchase_id = p_purchase_id
    AND pi.quantity > COALESCE((
      SELECT SUM(pri.quantity) FROM public.purchase_return_items pri
      JOIN public.purchase_returns pr ON pr.id = pri.return_id
      WHERE pri.purchase_item_id = pi.id
    ), 0);

  IF v_violation IS NOT NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchase_returns', p_purchase_id::TEXT, v_violation,
      'Stok batch tidak mencukupi untuk kuantitas retur.',
      NULL, jsonb_build_object('purchase_id', p_purchase_id, 'available', v_loc_total)
    );
  END IF;

  v_payable_reduction := LEAST(v_total_value, v_sisa_utang);
  v_refund_received := v_total_value - v_payable_reduction;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'purchase_id', v_purchase.id,
    'doc_number', v_purchase.doc_number,
    'total_value', v_total_value,
    'payable_reduction', v_payable_reduction,
    'refund_received', v_refund_received,
    'is_full_return', v_still_open = 0,
    'sisa_utang_sebelum', v_sisa_utang,
    'items', v_items_out
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 10. RPC purchase_return_preview (OWNER/ADMIN, baca-saja).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.purchase_return_preview(
  p_purchase_id UUID DEFAULT NULL,
  p_items JSONB DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'purchase_return_preview';
  v_denial JSONB;
  v_calc JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'purchase_returns', p_purchase_id::TEXT, 'ADMIN',
    jsonb_build_object('purchase_id', p_purchase_id, 'items', p_items)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_calc := public.fn_purchase_return_calculate(p_purchase_id, p_items, auth.uid());
  IF v_calc->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_calc;
  END IF;

  RETURN public.fn_foundation_result_ok(v_calc -> 'data');
END;
$$;

-- ---------------------------------------------------------------------------
-- 11. RPC purchase_return_create (OWNER/ADMIN, atomik, idempoten).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.purchase_return_create(
  p_purchase_id UUID DEFAULT NULL,
  p_items JSONB DEFAULT NULL,
  p_reason TEXT DEFAULT NULL,
  p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'purchase_return_create';
  v_scope CONSTANT TEXT := 'purchase_return_create';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID;
  v_reason TEXT := NULLIF(btrim(COALESCE(p_reason, '')), '');
  v_calc JSONB;
  v_data JSONB;
  v_return_id UUID;
  v_return_number TEXT;
  v_returned_at TIMESTAMPTZ;
  v_ret_row public.purchase_returns%ROWTYPE;
  v_total_value BIGINT;
  v_payable_reduction BIGINT;
  v_refund_received BIGINT;
  v_item JSONB;
  v_pi public.purchase_items%ROWTYPE;
  v_qty_retur NUMERIC(18,3);
  v_base_retur NUMERIC(18,3);
  v_value_retur BIGINT;
  v_loc_stock RECORD;
  v_loc_total NUMERIC(18,3);
  v_move JSONB;
  v_alloc_loc_id UUID;
  v_alloc_qty NUMERIC(18,3);
  v_alloc_remaining NUMERIC(18,3);
  v_item_row public.purchase_return_items%ROWTYPE;
  v_sisa_utang BIGINT;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'purchase_returns', p_purchase_id::TEXT, 'ADMIN',
    jsonb_build_object('purchase_id', p_purchase_id, 'items', p_items, 'reason', p_reason)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF v_reason IS NULL OR length(v_reason) < 3 OR length(v_reason) > 500 THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchase_returns', p_purchase_id::TEXT, 'PRT04',
      'Alasan retur wajib diisi minimal 3 karakter dan maksimal 500 karakter.',
      NULL, jsonb_build_object('reason', p_reason)
    );
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchase_returns', p_purchase_id::TEXT, 'MD02',
      'idempotency_key wajib diisi.', NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_request_hash := md5(jsonb_build_object(
    'purchase_id', p_purchase_id,
    'items', p_items,
    'reason', v_reason
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  v_actor := auth.uid();

  v_calc := public.fn_purchase_return_calculate(p_purchase_id, p_items, v_actor);
  IF v_calc->>'ok' IS DISTINCT FROM 'true' THEN
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_calc);
    RETURN v_calc;
  END IF;
  v_data := v_calc -> 'data';

  -- Kunci baris pembelian dan item terkait untuk mencegah race condition.
  PERFORM 1 FROM public.purchases WHERE id = p_purchase_id FOR UPDATE;
  PERFORM 1 FROM public.purchase_items pi
    WHERE pi.purchase_id = p_purchase_id
      AND pi.id = ANY (
        SELECT (elem->>'purchase_item_id')::UUID
        FROM jsonb_array_elements(v_data -> 'items') elem
      )
    ORDER BY pi.id FOR UPDATE;

  v_total_value := (v_data ->> 'total_value')::BIGINT;
  v_payable_reduction := (v_data ->> 'payable_reduction')::BIGINT;
  v_refund_received := (v_data ->> 'refund_received')::BIGINT;

  v_sisa_utang := (SELECT total - paid_total - returned_total
                   FROM public.purchases WHERE id = p_purchase_id FOR UPDATE);

  v_return_id := gen_random_uuid();
  v_return_number := public.fn_stock_next_doc_number('PRT');
  v_returned_at := clock_timestamp();

  INSERT INTO public.purchase_returns (
    id, return_number, purchase_id, returned_at, returned_by,
    reason, total_value, payable_reduction, refund_received
  ) VALUES (
    v_return_id, v_return_number, p_purchase_id, v_returned_at, v_actor,
    v_reason, v_total_value, v_payable_reduction, v_refund_received
  ) RETURNING * INTO v_ret_row;

  FOR v_item IN SELECT value FROM jsonb_array_elements(v_data -> 'items')
  LOOP
    v_pi.id := (v_item->>'purchase_item_id')::UUID;
    SELECT * INTO v_pi FROM public.purchase_items WHERE id = v_pi.id;
    v_qty_retur := (v_item->>'quantity_retur')::NUMERIC;
    v_base_retur := (v_item->>'base_quantity_retur')::NUMERIC;
    v_value_retur := (v_item->>'value_retur')::BIGINT;

    INSERT INTO public.purchase_return_items (
      id, return_id, purchase_item_id, product_id, batch_id,
      quantity, base_quantity, value
    ) VALUES (
      gen_random_uuid(), v_return_id, v_pi.id, v_pi.product_id, v_pi.batch_id,
      v_qty_retur, v_base_retur, v_value_retur
    ) RETURNING * INTO v_item_row;

    -- Ambil stok dari lokasi penerimaan dulu, lalu kode lokasi, urutan tetap.
    v_alloc_remaining := v_base_retur;
    FOR v_loc_stock IN
      SELECT ibb.location_id, sl.code, ibb.quantity
      FROM public.inventory_batch_balances ibb
      JOIN public.stock_locations sl ON sl.id = ibb.location_id
      WHERE ibb.batch_id = v_pi.batch_id
      ORDER BY (ibb.location_id = (SELECT location_id FROM public.purchases WHERE id = p_purchase_id)) DESC, sl.code
      FOR UPDATE
    LOOP
      EXIT WHEN v_alloc_remaining <= 0;
      v_alloc_qty := LEAST(v_loc_stock.quantity, v_alloc_remaining);
      v_alloc_loc_id := v_loc_stock.location_id;

      v_move := public.fn_stock_apply_movement(
        v_pi.batch_id, v_alloc_loc_id, 'RETURN_OUT', -v_alloc_qty,
        'PURCHASE_RETURN', v_return_id::TEXT, v_reason
      );
      IF v_move->>'ok' IS DISTINCT FROM 'true' THEN
        RAISE EXCEPTION 'Gagal mencetak stok keluar retur: %', v_move::TEXT
          USING ERRCODE = '22000';
      END IF;

      INSERT INTO public.purchase_return_allocations (
        id, return_item_id, location_id, quantity, stock_movement_id
      ) VALUES (
        gen_random_uuid(), v_item_row.id, v_alloc_loc_id, v_alloc_qty,
        (v_move ->> 'movement_id')::UUID
      );

      v_alloc_remaining := v_alloc_remaining - v_alloc_qty;
    END LOOP;

    IF v_alloc_remaining > 0 THEN
      RAISE EXCEPTION 'Stok batch tidak mencukupi saat alokasi retur.'
        USING ERRCODE = '23514';
    END IF;
  END LOOP;

  -- Update returned_total + payment_status pembelian lewat GUC.
  -- returned_total bertambah hanya oleh bagian yang mengurangi utang
  -- (payable_reduction); bagian refund_received tidak menyentuh utang.
  PERFORM set_config('app.purchase_return', 'on', true);
  UPDATE public.purchases
  SET returned_total = returned_total + v_payable_reduction,
      payment_status = CASE
        WHEN (paid_total + returned_total + v_payable_reduction) = 0 AND total > 0 THEN 'UNPAID'
        WHEN (paid_total + returned_total + v_payable_reduction) < total THEN 'PARTIAL'
        ELSE 'PAID'
      END
  WHERE id = p_purchase_id;
  PERFORM set_config('app.purchase_return', 'off', true);

  PERFORM public.fn_stock_audit_write(
    'PURCHASE_RETURN', 'purchase_returns', v_return_id::TEXT, 'SUCCESS',
    NULL,
    jsonb_build_object(
      'return_id', v_return_id,
      'return_number', v_return_number,
      'purchase_id', p_purchase_id,
      'doc_number', v_data ->> 'doc_number',
      'total_value', v_total_value,
      'payable_reduction', v_payable_reduction,
      'refund_received', v_refund_received,
      'reason', v_reason,
      'has_approval', false
    ),
    v_reason,
    jsonb_build_object('return_number', v_return_number)
  );

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'return_id', v_return_id,
    'return_number', v_return_number,
    'purchase_id', p_purchase_id,
    'doc_number', v_data ->> 'doc_number',
    'returned_at', v_returned_at,
    'returned_by', v_actor,
    'reason', v_reason,
    'total_value', v_total_value,
    'payable_reduction', v_payable_reduction,
    'refund_received', v_refund_received,
    'is_full_return', v_data ->> 'is_full_return',
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 12. RPC purchase_return_get (OWNER/ADMIN).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.purchase_return_get(
  p_return_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'purchase_return_get';
  v_denial JSONB;
  v_ret public.purchase_returns%ROWTYPE;
  v_purchase public.purchases%ROWTYPE;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'purchase_returns', p_return_id::TEXT, 'ADMIN',
    jsonb_build_object('return_id', p_return_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_return_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchase_returns', NULL, 'MD02',
      'return_id wajib diisi.', NULL, jsonb_build_object('return_id', p_return_id)
    );
  END IF;

  SELECT * INTO v_ret FROM public.purchase_returns WHERE id = p_return_id;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchase_returns', p_return_id::TEXT, 'MD03',
      'Retur supplier tidak ditemukan.', NULL, jsonb_build_object('return_id', p_return_id)
    );
  END IF;

  SELECT * INTO v_purchase FROM public.purchases WHERE id = v_ret.purchase_id;

  SELECT jsonb_build_object(
    'return_id', v_ret.id,
    'return_number', v_ret.return_number,
    'purchase_id', v_ret.purchase_id,
    'doc_number', v_purchase.doc_number,
    'returned_at', v_ret.returned_at,
    'returned_by', v_ret.returned_by,
    'reason', v_ret.reason,
    'total_value', v_ret.total_value,
    'payable_reduction', v_ret.payable_reduction,
    'refund_received', v_ret.refund_received,
    'is_full_return', (
      SELECT count(*) = 0 FROM public.purchase_items pi
      WHERE pi.purchase_id = v_ret.purchase_id
        AND pi.quantity > COALESCE((
          SELECT SUM(pri.quantity) FROM public.purchase_return_items pri
          JOIN public.purchase_returns pr ON pr.id = pri.return_id
          WHERE pri.purchase_item_id = pi.id
        ), 0)
    ),
    'items', COALESCE((
      SELECT jsonb_agg(item ORDER BY item->>'purchase_item_id')
      FROM (
        SELECT jsonb_build_object(
          'purchase_return_item_id', pri.id,
          'purchase_item_id', pri.purchase_item_id,
          'product_id', pri.product_id,
          'batch_id', pri.batch_id,
          'quantity', pri.quantity,
          'base_quantity', pri.base_quantity,
          'value', pri.value
        ) AS item
        FROM public.purchase_return_items pri
        WHERE pri.return_id = v_ret.id
      ) x
    ), '[]'::JSONB),
    'allocations', COALESCE((
      SELECT jsonb_agg(alloc ORDER BY alloc->>'location_id')
      FROM (
        SELECT jsonb_build_object(
          'purchase_return_allocation_id', pra.id,
          'purchase_return_item_id', pra.return_item_id,
          'location_id', pra.location_id,
          'quantity', pra.quantity,
          'stock_movement_id', pra.stock_movement_id
        ) AS alloc
        FROM public.purchase_return_allocations pra
        JOIN public.purchase_return_items pri ON pri.id = pra.return_item_id
        WHERE pri.return_id = v_ret.id
      ) y
    ), '[]'::JSONB)
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 13. RPC purchase_return_list (OWNER/ADMIN).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.purchase_return_list(
  p_purchase_id UUID DEFAULT NULL,
  p_from DATE DEFAULT NULL,
  p_to DATE DEFAULT NULL,
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'purchase_return_list';
  v_denial JSONB;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'purchase_returns', NULL, 'ADMIN',
    jsonb_build_object('purchase_id', p_purchase_id, 'from', p_from, 'to', p_to,
      'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchase_returns', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  WITH filtered AS (
    SELECT pr.*, p.doc_number
    FROM public.purchase_returns pr
    JOIN public.purchases p ON p.id = pr.purchase_id
    WHERE (p_purchase_id IS NULL OR pr.purchase_id = p_purchase_id)
      AND (p_from IS NULL OR pr.returned_at::DATE >= p_from)
      AND (p_to IS NULL OR pr.returned_at::DATE <= p_to)
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY returned_at DESC, id DESC
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'return_id', pg.id,
        'return_number', pg.return_number,
        'purchase_id', pg.purchase_id,
        'doc_number', pg.doc_number,
        'returned_at', pg.returned_at,
        'returned_by', pg.returned_by,
        'reason', pg.reason,
        'total_value', pg.total_value,
        'payable_reduction', pg.payable_reduction,
        'refund_received', pg.refund_received
      ) ORDER BY pg.returned_at DESC, pg.id DESC)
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
-- 14. purchase_list (CREATE OR REPLACE, tanda tangan sama): tambah
--     returned_total dan return_status; sisa utang = total − paid_total −
--     returned_total.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.purchase_list(
  p_search TEXT DEFAULT NULL,
  p_supplier_id UUID DEFAULT NULL,
  p_payment_status TEXT DEFAULT 'ALL',
  p_date_from DATE DEFAULT NULL,
  p_date_to DATE DEFAULT NULL,
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'purchase_list';
  v_denial JSONB;
  v_status TEXT := upper(btrim(COALESCE(p_payment_status, '')));
  v_search TEXT := NULLIF(btrim(p_search), '');
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'purchases', NULL, 'MANAGER',
    jsonb_build_object('search', p_search, 'supplier_id', p_supplier_id,
      'payment_status', p_payment_status, 'date_from', p_date_from,
      'date_to', p_date_to, 'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF v_status NOT IN ('ALL', 'UNPAID', 'PARTIAL', 'PAID') THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'Status pembayaran harus ALL, UNPAID, PARTIAL, atau PAID.',
      NULL, jsonb_build_object('payment_status', p_payment_status)
    );
  END IF;

  IF p_date_from IS NOT NULL AND p_date_to IS NOT NULL AND p_date_from > p_date_to THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'Tanggal mulai tidak boleh setelah tanggal selesai.',
      NULL, jsonb_build_object('date_from', p_date_from, 'date_to', p_date_to)
    );
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  IF v_search IS NOT NULL THEN
    v_search := replace(replace(replace(v_search, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_');
  END IF;

  WITH base_filtered AS (
    SELECT p.*
    FROM public.purchases p
    WHERE (p_supplier_id IS NULL OR p.supplier_id = p_supplier_id)
      AND (p_date_from IS NULL OR p.purchase_date >= p_date_from)
      AND (p_date_to IS NULL OR p.purchase_date <= p_date_to)
      AND (
        v_search IS NULL
        OR p.doc_number ILIKE '%' || v_search || '%' ESCAPE E'\\'
        OR p.supplier_name ILIKE '%' || v_search || '%' ESCAPE E'\\'
        OR COALESCE(p.supplier_invoice, '') ILIKE '%' || v_search || '%' ESCAPE E'\\'
        OR EXISTS (
          SELECT 1 FROM public.suppliers s
          WHERE s.id = p.supplier_id
            AND s.name ILIKE '%' || v_search || '%' ESCAPE E'\\'
        )
      )
  ),
  filtered AS (
    SELECT * FROM base_filtered
    WHERE v_status = 'ALL' OR payment_status = v_status
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY purchase_date DESC, created_at DESC, id DESC
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'purchase_id', p.id,
        'doc_number', p.doc_number,
        'purchase_date', p.purchase_date,
        'supplier_id', p.supplier_id,
        'supplier_name', COALESCE(s.name, p.supplier_name),
        'supplier_is_temporary', p.supplier_id IS NULL,
        'supplier_invoice', p.supplier_invoice,
        'location_code', loc.code,
        'location_name', loc.name,
        'location_id', p.location_id,
        'subtotal', p.subtotal,
        'discount', p.discount,
        'total', p.total,
        'paid_total', p.paid_total,
        'returned_total', p.returned_total,
        'remaining', p.total - p.paid_total - p.returned_total,
        'payment_status', p.payment_status,
        'return_status', CASE
          WHEN p.returned_total = 0 THEN 'NONE'
          WHEN p.returned_total < p.total THEN 'PARTIAL'
          ELSE 'FULL'
        END,
        'note', p.note,
        'created_at', p.created_at,
        'created_by', p.created_by,
        'created_by_name', pr.full_name,
        'item_count', (SELECT count(*) FROM public.purchase_items i WHERE i.purchase_id = p.id)
      ) ORDER BY p.purchase_date DESC, p.created_at DESC, p.id DESC)
      FROM page p
      JOIN public.stock_locations loc ON loc.id = p.location_id
      LEFT JOIN public.suppliers s ON s.id = p.supplier_id
      LEFT JOIN public.profiles pr ON pr.user_id = p.created_by
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'counts', (
      SELECT jsonb_build_object(
        'all', count(*),
        'unpaid', count(*) FILTER (WHERE payment_status = 'UNPAID'),
        'partial', count(*) FILTER (WHERE payment_status = 'PARTIAL'),
        'paid', count(*) FILTER (WHERE payment_status = 'PAID')
      )
      FROM base_filtered
    ),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 15. supplier_payment_record (CREATE OR REPLACE): sisa utang menghitung
--     returned_total; pembayaran melebihi sisa baru ditolak (galat lama).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.supplier_payment_record(
  p_purchase_id UUID DEFAULT NULL,
  p_amount BIGINT DEFAULT NULL,
  p_method TEXT DEFAULT NULL,
  p_note TEXT DEFAULT NULL,
  p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'supplier_payment_record';
  v_scope CONSTANT TEXT := 'supplier_payment_record';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID;
  v_method TEXT := upper(btrim(COALESCE(p_method, '')));
  v_note TEXT := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_purchase public.purchases%ROWTYPE;
  v_remaining BIGINT;
  v_new_paid BIGINT;
  v_new_status TEXT;
  v_payment_id UUID;
  v_paid_at TIMESTAMPTZ;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'purchases', p_purchase_id::TEXT, 'ADMIN',
    jsonb_build_object('purchase_id', p_purchase_id, 'amount', p_amount, 'method', p_method)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_purchase_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'purchase_id wajib diisi.', NULL, jsonb_build_object('purchase_id', p_purchase_id)
    );
  END IF;

  IF p_amount IS NULL OR p_amount <= 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD02',
      'Jumlah bayar harus bilangan bulat Rupiah lebih dari 0.',
      NULL, jsonb_build_object('amount', p_amount)
    );
  END IF;

  IF v_method NOT IN ('CASH', 'TRANSFER') THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD02',
      'Metode pembayaran harus CASH atau TRANSFER.',
      NULL, jsonb_build_object('method', p_method)
    );
  END IF;

  IF v_note IS NOT NULL AND length(v_note) > 500 THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD02',
      'Catatan maksimal 500 karakter.',
      NULL, jsonb_build_object('note_length', length(v_note))
    );
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD02',
      'idempotency_key wajib diisi.', NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_request_hash := md5(jsonb_build_object(
    'purchase_id', p_purchase_id, 'amount', p_amount, 'method', v_method, 'note', v_note
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  v_actor := auth.uid();

  SELECT * INTO v_purchase FROM public.purchases WHERE id = p_purchase_id FOR UPDATE;
  IF NOT FOUND THEN
    v_denial := public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD03',
      'Pembelian tidak ditemukan.', NULL, jsonb_build_object('purchase_id', p_purchase_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_purchase.supplier_id IS NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD02',
      'Pembelian supplier sementara tidak memiliki utang.',
      to_jsonb(v_purchase), jsonb_build_object('purchase_id', p_purchase_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  v_remaining := v_purchase.total - v_purchase.paid_total - v_purchase.returned_total;
  IF v_remaining <= 0 THEN
    v_denial := public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD02',
      'Pembelian sudah lunas.',
      to_jsonb(v_purchase),
      jsonb_build_object('purchase_id', p_purchase_id, 'remaining', v_remaining)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF p_amount > v_remaining THEN
    v_denial := public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD02',
      'Jumlah bayar melebihi sisa utang pembelian.',
      NULL,
      jsonb_build_object(
        'purchase_id', p_purchase_id, 'amount', p_amount, 'remaining', v_remaining
      )
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  INSERT INTO public.supplier_payments (purchase_id, amount, method, paid_at, note, created_by)
  VALUES (p_purchase_id, p_amount, v_method, clock_timestamp(), v_note, v_actor)
  RETURNING id, paid_at INTO v_payment_id, v_paid_at;

  v_new_paid := v_purchase.paid_total + p_amount;
  v_new_status := CASE
    WHEN v_new_paid = 0 AND v_purchase.returned_total = 0 AND v_purchase.total > 0 THEN 'UNPAID'
    WHEN v_new_paid + v_purchase.returned_total < v_purchase.total THEN 'PARTIAL'
    ELSE 'PAID'
  END;

  PERFORM set_config('app.purchase_pay', 'on', true);
  UPDATE public.purchases
  SET paid_total = v_new_paid, payment_status = v_new_status
  WHERE id = p_purchase_id;
  PERFORM set_config('app.purchase_pay', 'off', true);

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'payment_id', v_payment_id,
    'purchase_id', p_purchase_id,
    'doc_number', v_purchase.doc_number,
    'amount', p_amount,
    'method', v_method,
    'paid_at', v_paid_at,
    'note', v_note,
    'paid_total', v_new_paid,
    'remaining', v_purchase.total - v_new_paid - v_purchase.returned_total,
    'payment_status', v_new_status,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.fn_stock_audit_write(
    v_action, 'purchases', p_purchase_id::TEXT, 'SUCCESS',
    jsonb_build_object('paid_total', v_purchase.paid_total, 'payment_status', v_purchase.payment_status),
    jsonb_build_object('paid_total', v_new_paid, 'payment_status', v_new_status, 'payment_id', v_payment_id),
    v_note
  );

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 16. supplier_payment_allocate (CREATE OR REPLACE): sisa utang menghitung
--     returned_total.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.supplier_payment_allocate(
  p_supplier_id UUID DEFAULT NULL,
  p_amount BIGINT DEFAULT NULL,
  p_method TEXT DEFAULT NULL,
  p_note TEXT DEFAULT NULL,
  p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'supplier_payment_allocate';
  v_scope CONSTANT TEXT := 'supplier_payment_allocate';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID;
  v_method TEXT := upper(btrim(COALESCE(p_method, '')));
  v_note TEXT := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_row RECORD;
  v_total_outstanding BIGINT := 0;
  v_left BIGINT;
  v_pay BIGINT;
  v_new_paid BIGINT;
  v_new_status TEXT;
  v_payment_id UUID;
  v_group_id UUID := gen_random_uuid();
  v_allocations JSONB := '[]'::JSONB;
  v_touched INTEGER := 0;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'suppliers', p_supplier_id::TEXT, 'ADMIN',
    jsonb_build_object('supplier_id', p_supplier_id, 'amount', p_amount, 'method', p_method)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_supplier_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', NULL, 'MD02',
      'supplier_id wajib diisi.', NULL, jsonb_build_object('supplier_id', p_supplier_id)
    );
  END IF;

  IF p_amount IS NULL OR p_amount <= 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD02',
      'Jumlah bayar harus bilangan bulat Rupiah lebih dari 0.',
      NULL, jsonb_build_object('amount', p_amount)
    );
  END IF;

  IF v_method NOT IN ('CASH', 'TRANSFER') THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD02',
      'Metode pembayaran harus CASH atau TRANSFER.',
      NULL, jsonb_build_object('method', p_method)
    );
  END IF;

  IF v_note IS NOT NULL AND length(v_note) > 500 THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD02',
      'Catatan maksimal 500 karakter.',
      NULL, jsonb_build_object('note_length', length(v_note))
    );
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD02',
      'idempotency_key wajib diisi.', NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_request_hash := md5(jsonb_build_object(
    'supplier_id', p_supplier_id, 'amount', p_amount, 'method', v_method, 'note', v_note
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  v_actor := auth.uid();

  IF NOT EXISTS (SELECT 1 FROM public.suppliers WHERE id = p_supplier_id) THEN
    v_denial := public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD03',
      'Supplier tidak ditemukan.', NULL, jsonb_build_object('supplier_id', p_supplier_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  PERFORM set_config('app.purchase_pay', 'on', true);

  FOR v_row IN
    SELECT id, doc_number, purchase_date, total, paid_total, returned_total
    FROM public.purchases
    WHERE supplier_id = p_supplier_id AND total > paid_total + returned_total
    ORDER BY purchase_date, created_at, id
    FOR UPDATE
  LOOP
    v_total_outstanding := v_total_outstanding + (v_row.total - v_row.paid_total - v_row.returned_total);
  END LOOP;

  IF v_total_outstanding = 0 THEN
    PERFORM set_config('app.purchase_pay', 'off', true);
    v_denial := public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD02',
      'Supplier tidak memiliki utang.',
      NULL, jsonb_build_object('supplier_id', p_supplier_id, 'total_outstanding', 0)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF p_amount > v_total_outstanding THEN
    PERFORM set_config('app.purchase_pay', 'off', true);
    v_denial := public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD02',
      'Jumlah bayar melebihi total utang supplier.',
      NULL,
      jsonb_build_object(
        'supplier_id', p_supplier_id, 'amount', p_amount,
        'total_outstanding', v_total_outstanding
      )
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  v_left := p_amount;

  FOR v_row IN
    SELECT id, doc_number, purchase_date, total, paid_total, returned_total
    FROM public.purchases
    WHERE supplier_id = p_supplier_id AND total > paid_total + returned_total
    ORDER BY purchase_date, created_at, id
    FOR UPDATE
  LOOP
    EXIT WHEN v_left <= 0;

    v_pay := LEAST(v_row.total - v_row.paid_total - v_row.returned_total, v_left);
    v_new_paid := v_row.paid_total + v_pay;
    v_new_status := CASE
      WHEN v_new_paid = 0 AND v_row.returned_total = 0 AND v_row.total > 0 THEN 'UNPAID'
      WHEN v_new_paid + v_row.returned_total < v_row.total THEN 'PARTIAL'
      ELSE 'PAID'
    END;

    INSERT INTO public.supplier_payments (
      purchase_id, amount, method, paid_at, note, created_by, payment_group_id
    ) VALUES (
      v_row.id, v_pay, v_method, clock_timestamp(), v_note, v_actor, v_group_id
    ) RETURNING id INTO v_payment_id;

    UPDATE public.purchases
    SET paid_total = v_new_paid, payment_status = v_new_status
    WHERE id = v_row.id;

    v_allocations := v_allocations || jsonb_build_array(jsonb_build_object(
      'payment_id', v_payment_id,
      'purchase_id', v_row.id,
      'doc_number', v_row.doc_number,
      'purchase_date', v_row.purchase_date,
      'amount', v_pay,
      'paid_total', v_new_paid,
      'remaining', v_row.total - v_new_paid - v_row.returned_total,
      'payment_status', v_new_status
    ));
    v_touched := v_touched + 1;
    v_left := v_left - v_pay;
  END LOOP;

  PERFORM set_config('app.purchase_pay', 'off', true);

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'payment_group_id', v_group_id,
    'supplier_id', p_supplier_id,
    'amount', p_amount,
    'method', v_method,
    'note', v_note,
    'allocations', v_allocations,
    'purchase_count', v_touched,
    'total_outstanding_before', v_total_outstanding,
    'remaining_total_after', v_total_outstanding - p_amount,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.fn_stock_audit_write(
    v_action, 'suppliers', p_supplier_id::TEXT, 'SUCCESS',
    NULL,
    jsonb_build_object(
      'payment_group_id', v_group_id,
      'amount', p_amount,
      'purchase_count', v_touched,
      'total_outstanding_before', v_total_outstanding
    ),
    v_note
  );

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 17. supplier_payable_summary_list (CREATE OR REPLACE): outstanding
--     menghitung returned_total.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.supplier_payable_summary_list(
  p_search TEXT DEFAULT NULL,
  p_status TEXT DEFAULT 'OPEN',
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'supplier_payable_summary_list';
  v_denial JSONB;
  v_status TEXT := upper(btrim(COALESCE(p_status, 'OPEN')));
  v_search TEXT := NULLIF(btrim(p_search), '');
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'suppliers', NULL, 'MANAGER',
    jsonb_build_object('search', p_search, 'status', p_status, 'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF v_status NOT IN ('OPEN', 'ALL') THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', NULL, 'MD02',
      'Status harus OPEN atau ALL.', NULL, jsonb_build_object('status', p_status)
    );
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  IF v_search IS NOT NULL THEN
    v_search := replace(replace(replace(v_search, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_');
  END IF;

  WITH per_supplier AS (
    SELECT
      s.id AS supplier_id,
      s.name AS supplier_name,
      count(p.id) AS purchase_count,
      count(*) FILTER (WHERE p.total > p.paid_total + p.returned_total) AS open_purchase_count,
      COALESCE(SUM(p.total), 0)::BIGINT AS total_purchase_amount,
      COALESCE(SUM(p.paid_total), 0)::BIGINT AS total_paid,
      COALESCE(SUM(p.total - p.paid_total - p.returned_total), 0)::BIGINT AS total_outstanding,
      MIN(p.purchase_date) FILTER (WHERE p.total > p.paid_total + p.returned_total) AS oldest_open_date
    FROM public.suppliers s
    JOIN public.purchases p ON p.supplier_id = s.id
    WHERE v_search IS NULL OR s.name ILIKE '%' || v_search || '%' ESCAPE E'\\'
    GROUP BY s.id, s.name
  ),
  filtered AS (
    SELECT * FROM per_supplier
    WHERE v_status = 'ALL' OR total_outstanding > 0
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY total_outstanding DESC, supplier_name, supplier_id
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'supplier_id', pg.supplier_id,
        'supplier_name', pg.supplier_name,
        'open_purchase_count', pg.open_purchase_count,
        'purchase_count', pg.purchase_count,
        'total_purchase_amount', pg.total_purchase_amount,
        'total_paid', pg.total_paid,
        'total_outstanding', pg.total_outstanding,
        'oldest_open_date', pg.oldest_open_date
      ) ORDER BY pg.total_outstanding DESC, pg.supplier_name, pg.supplier_id)::JSONB
      FROM page pg
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'totals', (
      SELECT jsonb_build_object(
        'total_outstanding', COALESCE(SUM(total - paid_total - returned_total), 0)::BIGINT,
        'open_purchase_count', count(*) FILTER (WHERE total > paid_total + returned_total)
      )
      FROM public.purchases
      WHERE supplier_id IS NOT NULL
    ),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 18. supplier_payable_list (CREATE OR REPLACE): hanya pembelian belum lunas
--     (total > paid_total + returned_total); sisa menghitung returned_total.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.supplier_payable_list(
  p_supplier_id UUID DEFAULT NULL,
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'supplier_payable_list';
  v_denial JSONB;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'suppliers', p_supplier_id::TEXT, 'MANAGER',
    jsonb_build_object('supplier_id', p_supplier_id, 'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_supplier_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', NULL, 'MD02',
      'supplier_id wajib diisi.', NULL, jsonb_build_object('supplier_id', p_supplier_id)
    );
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.suppliers WHERE id = p_supplier_id) THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD03',
      'Supplier tidak ditemukan.', NULL, jsonb_build_object('supplier_id', p_supplier_id)
    );
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'suppliers', p_supplier_id::TEXT, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  WITH open_purchases AS (
    SELECT * FROM public.purchases
    WHERE supplier_id = p_supplier_id AND total > paid_total + returned_total
  ),
  page AS (
    SELECT * FROM open_purchases
    ORDER BY purchase_date, created_at, id
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'purchase_id', pg.id,
        'doc_number', pg.doc_number,
        'purchase_date', pg.purchase_date,
        'supplier_invoice', pg.supplier_invoice,
        'total', pg.total,
        'paid_total', pg.paid_total,
        'returned_total', pg.returned_total,
        'remaining', pg.total - pg.paid_total - pg.returned_total,
        'payment_status', pg.payment_status
      ) ORDER BY pg.purchase_date, pg.created_at, pg.id)
      FROM page pg
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM open_purchases),
    'summary', (
      SELECT jsonb_build_object(
        'total_outstanding', COALESCE(SUM(total - paid_total - returned_total), 0)::BIGINT,
        'open_purchase_count', count(*)
      )
      FROM open_purchases
    ),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

CREATE OR REPLACE FUNCTION public.purchase_get(
  p_purchase_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'purchase_get';
  v_denial JSONB;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'purchases', p_purchase_id::TEXT, 'MANAGER',
    jsonb_build_object('purchase_id', p_purchase_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_purchase_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'purchase_id wajib diisi.', NULL, jsonb_build_object('purchase_id', p_purchase_id)
    );
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.purchases WHERE id = p_purchase_id) THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', p_purchase_id::TEXT, 'MD03',
      'Pembelian tidak ditemukan.', NULL, jsonb_build_object('purchase_id', p_purchase_id)
    );
  END IF;

  SELECT jsonb_build_object(
    'purchase_id', p.id,
    'doc_number', p.doc_number,
    'purchase_date', p.purchase_date,
    'supplier_id', p.supplier_id,
    'supplier_name', COALESCE(s.name, p.supplier_name),
    'supplier_is_temporary', p.supplier_id IS NULL,
    'supplier_invoice', p.supplier_invoice,
    'location_id', p.location_id,
    'location_code', loc.code,
    'location_name', loc.name,
    'subtotal', p.subtotal,
    'discount', p.discount,
    'total', p.total,
    'paid_total', p.paid_total,
    'returned_total', p.returned_total,
    'remaining', p.total - p.paid_total - p.returned_total,
    'payment_status', p.payment_status,
    'return_status', CASE
      WHEN p.returned_total = 0 THEN 'NONE'
      WHEN p.returned_total < p.total THEN 'PARTIAL'
      ELSE 'FULL'
    END,
    'note', p.note,
    'created_at', p.created_at,
    'created_by', p.created_by,
    'created_by_name', pr.full_name,
    'items', COALESCE((
      SELECT jsonb_agg(item ORDER BY item->>'sku')
      FROM (
        SELECT jsonb_build_object(
          'purchase_item_id', i.id,
          'product_id', i.product_id,
          'product_name', prod.name,
          'sku', prod.sku,
          'unit_id', i.unit_id,
          'unit_code', u.code,
          'unit_name', u.name,
          'quantity', i.quantity,
          'unit_price', i.unit_price,
          'factor_to_base', i.factor_to_base,
          'base_quantity', i.base_quantity,
          'line_total', i.line_total,
          'discount_allocated', i.discount_allocated,
          'line_net', i.line_net,
          'unit_cost', i.unit_cost,
          'rounding_diff', i.rounding_diff,
          'expires_at', i.expires_at,
          'batch_id', i.batch_id,
          'batch_code', b.batch_code,
          'batch_status', b.status
        ) AS item
        FROM public.purchase_items i
        JOIN public.products prod ON prod.id = i.product_id
        JOIN public.units u ON u.id = i.unit_id
        JOIN public.inventory_batches b ON b.id = i.batch_id
        WHERE i.purchase_id = p.id
      ) x
    ), '[]'::JSONB),
    'payments', COALESCE((
      SELECT jsonb_agg(pay ORDER BY pay->>'paid_at')
      FROM (
        SELECT jsonb_build_object(
          'payment_id', sp.id,
          'amount', sp.amount,
          'method', sp.method,
          'paid_at', sp.paid_at,
          'note', sp.note,
          'created_by', sp.created_by,
          'created_by_name', spr.full_name
        ) AS pay
        FROM public.supplier_payments sp
        LEFT JOIN public.profiles spr ON spr.user_id = sp.created_by
        WHERE sp.purchase_id = p.id
      ) y
    ), '[]'::JSONB),
    'item_count', (SELECT count(*) FROM public.purchase_items i WHERE i.purchase_id = p.id)
  ) INTO v_data
  FROM public.purchases p
  JOIN public.stock_locations loc ON loc.id = p.location_id
  LEFT JOIN public.suppliers s ON s.id = p.supplier_id
  LEFT JOIN public.profiles pr ON pr.user_id = p.created_by
  WHERE p.id = p_purchase_id;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 19. ACL: fungsi internal tanpa GRANT klien; empat RPC publik diberi
--     GRANT EXECUTE kepada authenticated (peran ditegakkan di dalam RPC).
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_purchase_returns_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_purchase_return_items_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_purchase_return_allocations_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_purchase_return_calculate(UUID, JSONB, UUID)
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.purchase_return_preview(UUID, JSONB)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.purchase_return_preview(UUID, JSONB) TO authenticated;

REVOKE ALL ON FUNCTION public.purchase_return_create(UUID, JSONB, TEXT, UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.purchase_return_create(UUID, JSONB, TEXT, UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.purchase_return_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.purchase_return_get(UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.purchase_return_list(UUID, DATE, DATE, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.purchase_return_list(UUID, DATE, DATE, INTEGER, INTEGER) TO authenticated;
