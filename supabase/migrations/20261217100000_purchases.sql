-- ============================================================================
-- 20261217100000_purchases.sql
-- Tahap 6a: pembelian dari supplier (database + RPC, tanpa UI).
--
-- Pembelian dicatat langsung DITERIMA: batch baru dibuat per baris di lokasi
-- pilihan, stok bertambah lewat fn_stock_apply_movement (PURCHASE,
-- reference_type='PURCHASE', reference_id=id pembelian), batch source=
-- 'PURCHASE' source_ref=nomor pembelian. Pembayaran awal dicatat sebagai
-- baris pertama supplier_payments; pembayaran lanjutan adalah Tahap 6b.
-- Dokumen pembelian append-only; hanya paid_total/payment_status boleh
-- berubah lewat fungsi internal (ditandai GUC lokal app.purchase_pay).
--
-- Pembulatan (exact, untuk jurnal Tahap 9):
--   line_total    = round(quantity x unit_price)                  (BIGINT)
--   subtotal      = SUM(line_total)
--   diskon nota dialokasikan proporsional terhadap line_total dengan metode
--   sisa terbesar sehingga SUM(alokasi) = diskon PERSIS.
--   line_net      = line_total - alokasi
--   unit_cost     = round(line_net / base_quantity)               (BIGINT, per satuan dasar)
--   rounding_diff = line_net - round(unit_cost x base_quantity)   (BIGINT, bisa negatif)
--   total         = subtotal - diskon = SUM(line_net)
-- round() NUMERIC PostgreSQL adalah setengah menjauhi nol.
-- Modal acuan: product_costs.reference_cost diperbarui ke unit_cost pembelian
-- TERBARU yang dicatat (pembelian terbaru menang), dengan audit jejak
-- "PEMBELIAN <nomor>" per baris mengikuti pola master_cost_set (old/new).
-- Jurnal akuntansi BUKAN tugas ini (Tahap 9). Pembatalan/koreksi/retur
-- pembelian adalah Tahap 8. Produk tidak memiliki flag wajib kedaluwarsa di
-- skema master data, jadi expires_at opsional untuk semua produk (bila diisi
-- tetap divalidasi tidak sudah lewat).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. purchases: header pembelian.
-- ---------------------------------------------------------------------------
CREATE TABLE public.purchases (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  doc_number TEXT NOT NULL UNIQUE
    CHECK (doc_number ~ '^PUR-[0-9]{6}-[0-9]{3,}$'),
  purchase_date DATE NOT NULL,
  supplier_id UUID REFERENCES public.suppliers(id),
  supplier_name TEXT
    CHECK (supplier_name IS NULL OR length(btrim(supplier_name)) BETWEEN 1 AND 120),
  supplier_invoice TEXT CHECK (supplier_invoice IS NULL OR length(supplier_invoice) <= 60),
  location_id UUID NOT NULL REFERENCES public.stock_locations(id),
  subtotal BIGINT NOT NULL CHECK (subtotal >= 0),
  discount BIGINT NOT NULL DEFAULT 0,
  total BIGINT NOT NULL CHECK (total >= 0),
  paid_total BIGINT NOT NULL DEFAULT 0,
  payment_status TEXT NOT NULL DEFAULT 'UNPAID'
    CHECK (payment_status IN ('UNPAID', 'PARTIAL', 'PAID')),
  note TEXT CHECK (note IS NULL OR length(note) <= 500),
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id),

  CONSTRAINT chk_purchases_one_supplier
    CHECK (num_nonnulls(supplier_id, supplier_name) = 1),
  CONSTRAINT chk_purchases_discount
    CHECK (discount >= 0 AND ((subtotal = 0 AND discount = 0) OR discount < subtotal)),
  CONSTRAINT chk_purchases_total
    CHECK (total = subtotal - discount),
  CONSTRAINT chk_purchases_paid_range
    CHECK (paid_total >= 0 AND paid_total <= total),
  CONSTRAINT chk_purchases_payment_status
    CHECK (
      (paid_total = 0 AND total > 0 AND payment_status = 'UNPAID')
      OR (paid_total > 0 AND paid_total < total AND payment_status = 'PARTIAL')
      OR (paid_total = total AND payment_status = 'PAID')
    )
);

CREATE INDEX idx_purchases_supplier ON public.purchases (supplier_id);
CREATE INDEX idx_purchases_date ON public.purchases (purchase_date DESC);
CREATE INDEX idx_purchases_payment_status ON public.purchases (payment_status);
CREATE INDEX idx_purchases_location ON public.purchases (location_id);

-- ---------------------------------------------------------------------------
-- 2. purchase_items: satu baris = satu produk = satu batch baru.
-- ---------------------------------------------------------------------------
CREATE TABLE public.purchase_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  purchase_id UUID NOT NULL REFERENCES public.purchases(id) ON DELETE CASCADE,
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  unit_id UUID NOT NULL REFERENCES public.units(id) ON DELETE RESTRICT,
  quantity NUMERIC(18,3) NOT NULL CHECK (quantity > 0),
  factor_to_base NUMERIC(20,8) NOT NULL CHECK (factor_to_base > 0),
  base_quantity NUMERIC(18,3) NOT NULL CHECK (base_quantity > 0),
  unit_price BIGINT NOT NULL CHECK (unit_price >= 0),
  line_total BIGINT NOT NULL CHECK (line_total >= 0),
  discount_allocated BIGINT NOT NULL DEFAULT 0 CHECK (discount_allocated >= 0),
  line_net BIGINT NOT NULL CHECK (line_net >= 0),
  unit_cost BIGINT NOT NULL CHECK (unit_cost >= 0),
  rounding_diff BIGINT NOT NULL DEFAULT 0,
  expires_at DATE,
  batch_id UUID NOT NULL REFERENCES public.inventory_batches(id) ON DELETE RESTRICT,
  UNIQUE (purchase_id, product_id),

  CONSTRAINT chk_purchase_items_line_net
    CHECK (line_net = line_total - discount_allocated),
  CONSTRAINT chk_purchase_items_discount_within_line
    CHECK (discount_allocated <= line_total)
);

CREATE INDEX idx_purchase_items_purchase ON public.purchase_items (purchase_id);
CREATE INDEX idx_purchase_items_product ON public.purchase_items (product_id);
CREATE INDEX idx_purchase_items_batch ON public.purchase_items (batch_id);

-- ---------------------------------------------------------------------------
-- 3. supplier_payments: pembayaran (awal di 6a; lanjutan di 6b). Append-only.
-- ---------------------------------------------------------------------------
CREATE TABLE public.supplier_payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  purchase_id UUID NOT NULL REFERENCES public.purchases(id) ON DELETE CASCADE,
  amount BIGINT NOT NULL CHECK (amount > 0),
  method TEXT NOT NULL CHECK (method IN ('CASH', 'TRANSFER')),
  paid_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  note TEXT CHECK (note IS NULL OR length(note) <= 500),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id)
);

CREATE INDEX idx_supplier_payments_purchase ON public.supplier_payments (purchase_id);

-- ---------------------------------------------------------------------------
-- 4. Trigger: dokumen append-only; paid_total/payment_status hanya lewat GUC.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_purchases_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_expected TEXT;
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
    RAISE EXCEPTION 'Dokumen pembelian bersifat append-only: kolom selain pembayaran tidak dapat diubah.'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.paid_total IS DISTINCT FROM OLD.paid_total
     OR NEW.payment_status IS DISTINCT FROM OLD.payment_status THEN
    IF current_setting('app.purchase_pay', true) IS DISTINCT FROM 'on' THEN
      RAISE EXCEPTION 'paid_total/payment_status hanya boleh diubah lewat fungsi pembayaran internal.'
        USING ERRCODE = '42501';
    END IF;

    IF NEW.paid_total < 0 OR NEW.paid_total > NEW.total THEN
      RAISE EXCEPTION 'paid_total di luar rentang 0..total'
        USING ERRCODE = '23514';
    END IF;

    v_expected := CASE
      WHEN NEW.paid_total = 0 AND NEW.total > 0 THEN 'UNPAID'
      WHEN NEW.paid_total < NEW.total THEN 'PARTIAL'
      ELSE 'PAID'
    END;
    IF NEW.payment_status <> v_expected THEN
      RAISE EXCEPTION 'payment_status tidak konsisten dengan paid_total/total.'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;
CREATE TRIGGER trg_purchases_guard
  BEFORE UPDATE OR DELETE ON public.purchases
  FOR EACH ROW EXECUTE FUNCTION public.fn_purchases_guard();

CREATE OR REPLACE FUNCTION public.fn_purchase_items_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'purchase_items bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;
CREATE TRIGGER trg_purchase_items_append_only
  BEFORE UPDATE OR DELETE ON public.purchase_items
  FOR EACH ROW EXECUTE FUNCTION public.fn_purchase_items_append_only();

CREATE OR REPLACE FUNCTION public.fn_supplier_payments_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'supplier_payments bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;
CREATE TRIGGER trg_supplier_payments_append_only
  BEFORE UPDATE OR DELETE ON public.supplier_payments
  FOR EACH ROW EXECUTE FUNCTION public.fn_supplier_payments_append_only();

-- ---------------------------------------------------------------------------
-- 5. Penomoran dokumen PUR-YYYYMM-NNN (pola counter yang sama; tanpa GRANT).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_purchase_next_doc_number()
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_period TEXT := to_char(clock_timestamp() AT TIME ZONE 'Asia/Jakarta', 'YYYYMM');
  v_value INTEGER;
BEGIN
  INSERT INTO public.stock_document_counters (prefix, period, last_value)
  VALUES ('PUR', v_period, 1)
  ON CONFLICT (prefix, period)
  DO UPDATE SET last_value = public.stock_document_counters.last_value + 1
  RETURNING last_value INTO v_value;

  RETURN 'PUR-' || v_period || '-' || lpad(v_value::TEXT, 3, '0');
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. RLS dan hak akses tabel.
-- ---------------------------------------------------------------------------
ALTER TABLE public.purchases ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchases FORCE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_items FORCE ROW LEVEL SECURITY;
ALTER TABLE public.supplier_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.supplier_payments FORCE ROW LEVEL SECURITY;

CREATE POLICY purchases_select_owner_admin ON public.purchases
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

CREATE POLICY purchase_items_select_owner_admin ON public.purchase_items
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

CREATE POLICY supplier_payments_select_owner_admin ON public.supplier_payments
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

REVOKE ALL ON TABLE public.purchases, public.purchase_items, public.supplier_payments
FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE public.purchases, public.purchase_items, public.supplier_payments
TO authenticated;

-- ---------------------------------------------------------------------------
-- 7. Fungsi internal rencana pembelian (validasi + hitungan, tanpa penulisan).
--    Dipakai preview dan create. Penolakan memakai fn_foundation_result_deny
--    langsung (MD02/MD03) tanpa audit; RPC pemanggil yang mencatat audit DENIED.
--    Termasuk alokasi diskon sisa terbesar dan modal acuan saat ini per produk.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_purchase_plan_items(
  p_items JSONB,
  p_discount BIGINT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_today DATE := (now() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_discount BIGINT := COALESCE(p_discount, 0);
  v_count INTEGER;
  v_index INTEGER := 0;
  v_item JSONB;
  v_product_id UUID;
  v_product public.products%ROWTYPE;
  v_unit_id UUID;
  v_unit public.units%ROWTYPE;
  v_factor NUMERIC(20,8);
  v_quantity_text TEXT;
  v_quantity NUMERIC(18,3);
  v_price_text TEXT;
  v_unit_price BIGINT;
  v_base_quantity NUMERIC;
  v_line_total BIGINT;
  v_expires_text TEXT;
  v_expires DATE;
  v_normalized JSONB := '[]'::JSONB;
  v_subtotal NUMERIC := 0;
  v_floor_sum NUMERIC := 0;
  v_remainder INTEGER;
  v_row RECORD;
  v_alloc INTEGER;
  v_items_out JSONB := '[]'::JSONB;
  v_line_net BIGINT;
  v_unit_cost BIGINT;
  v_rounding_diff BIGINT;
  v_current_cost BIGINT;
  v_change_pct NUMERIC;
  v_total BIGINT;
BEGIN
  IF v_discount < 0 THEN
    RETURN public.fn_foundation_result_deny(
      'MD02', 'Diskon tidak boleh negatif.',
      jsonb_build_object('discount', p_discount)
    );
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' THEN
    RETURN public.fn_foundation_result_deny(
      'MD02', 'p_items harus berupa array.',
      jsonb_build_object('items_type', jsonb_typeof(p_items))
    );
  END IF;

  v_count := jsonb_array_length(p_items);
  IF v_count < 1 OR v_count > 50 THEN
    RETURN public.fn_foundation_result_deny(
      'MD02', 'Jumlah item harus 1-50.',
      jsonb_build_object('count', v_count)
    );
  END IF;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_items)
  LOOP
    v_index := v_index + 1;

    IF jsonb_typeof(v_item) <> 'object' THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Setiap item harus berupa objek.',
        jsonb_build_object('item', v_item)
      );
    END IF;

    v_product_id := public.fn_stock_parse_uuid(v_item->>'product_id');
    IF v_product_id IS NULL THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'product_id wajib berupa UUID valid.',
        jsonb_build_object('product_id', v_item->>'product_id')
      );
    END IF;

    IF EXISTS (
      SELECT 1 FROM jsonb_array_elements(v_normalized) e
      WHERE e->>'product_id' = v_product_id::TEXT
    ) THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Produk yang sama tidak boleh muncul lebih dari satu kali dalam satu nota.',
        jsonb_build_object('product_id', v_product_id)
      );
    END IF;

    SELECT * INTO v_product FROM public.products WHERE id = v_product_id;
    IF NOT FOUND THEN
      RETURN public.fn_foundation_result_deny(
        'MD03', 'Produk tidak ditemukan.',
        jsonb_build_object('product_id', v_product_id)
      );
    END IF;
    IF NOT v_product.is_active THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Produk tidak aktif.',
        jsonb_build_object('product_id', v_product_id)
      );
    END IF;

    v_unit_id := public.fn_stock_parse_uuid(v_item->>'unit_id');
    IF v_unit_id IS NULL THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'unit_id wajib berupa UUID valid.',
        jsonb_build_object('product_id', v_product_id, 'unit_id', v_item->>'unit_id')
      );
    END IF;

    SELECT * INTO v_unit FROM public.units WHERE id = v_unit_id;
    IF NOT FOUND THEN
      RETURN public.fn_foundation_result_deny(
        'MD03', 'Satuan tidak ditemukan.',
        jsonb_build_object('product_id', v_product_id, 'unit_id', v_unit_id)
      );
    END IF;
    IF NOT v_unit.is_active THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Satuan tidak aktif.',
        jsonb_build_object('product_id', v_product_id, 'unit_id', v_unit_id)
      );
    END IF;

    IF v_unit_id = v_product.base_unit_id THEN
      v_factor := 1;
    ELSE
      SELECT factor_to_base INTO v_factor
      FROM public.product_unit_conversions
      WHERE product_id = v_product_id AND unit_id = v_unit_id;
      IF NOT FOUND THEN
        RETURN public.fn_foundation_result_deny(
          'MD02', 'Satuan tidak memiliki konversi untuk produk ini.',
          jsonb_build_object('product_id', v_product_id, 'unit_id', v_unit_id)
        );
      END IF;
    END IF;

    v_quantity_text := btrim(COALESCE(v_item->>'quantity', ''));
    IF v_quantity_text !~ '^[0-9]{1,15}(\.[0-9]{1,3})?$' THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Kuantitas harus lebih dari 0 dan maksimal tiga angka desimal.',
        jsonb_build_object('product_id', v_product_id, 'quantity', v_item->>'quantity')
      );
    END IF;
    v_quantity := public.fn_stock_parse_numeric(v_quantity_text);
    IF v_quantity IS NULL OR v_quantity <= 0 OR v_quantity <> round(v_quantity, 3) THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Kuantitas harus lebih dari 0 dan maksimal tiga angka desimal.',
        jsonb_build_object('product_id', v_product_id, 'quantity', v_item->>'quantity')
      );
    END IF;
    IF NOT v_unit.allow_fraction AND v_quantity <> trunc(v_quantity) THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Kuantitas pecahan tidak diizinkan untuk satuan ini.',
        jsonb_build_object('product_id', v_product_id, 'quantity', v_quantity, 'unit_code', v_unit.code)
      );
    END IF;

    v_base_quantity := v_quantity * v_factor;
    IF v_base_quantity <> round(v_base_quantity, 3) THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Konversi menghasilkan pecahan lebih dari 3 desimal.',
        jsonb_build_object(
          'product_id', v_product_id, 'quantity', v_quantity,
          'factor_to_base', v_factor, 'base_quantity', v_base_quantity
        )
      );
    END IF;
    IF v_base_quantity <= 0 OR v_base_quantity > 999999999999999.999 THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Kuantitas dasar di luar rentang NUMERIC(18,3).',
        jsonb_build_object('product_id', v_product_id, 'base_quantity', v_base_quantity)
      );
    END IF;

    v_price_text := btrim(COALESCE(v_item->>'unit_price', ''));
    IF v_price_text !~ '^[0-9]{1,18}$' THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Harga beli per satuan wajib bilangan bulat Rupiah >= 0.',
        jsonb_build_object('product_id', v_product_id, 'unit_price', v_item->>'unit_price')
      );
    END IF;
    v_unit_price := v_price_text::BIGINT;

    IF v_quantity * v_unit_price > 9223372036854775807 THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Nilai baris melebihi batas BIGINT.',
        jsonb_build_object('product_id', v_product_id, 'quantity', v_quantity, 'unit_price', v_unit_price)
      );
    END IF;
    v_line_total := round(v_quantity * v_unit_price)::BIGINT;

    v_expires_text := NULLIF(btrim(COALESCE(v_item->>'expires_at', '')), '');
    IF v_expires_text IS NULL THEN
      v_expires := NULL;
    ELSE
      v_expires := public.fn_stock_parse_date(v_expires_text);
      IF v_expires IS NULL THEN
        RETURN public.fn_foundation_result_deny(
          'MD02', 'expires_at tidak valid.',
          jsonb_build_object('product_id', v_product_id, 'expires_at', v_item->>'expires_at')
        );
      END IF;
      IF v_expires < v_today THEN
        RETURN public.fn_foundation_result_deny(
          'MD02', 'Tanggal kedaluwarsa tidak boleh sudah lewat.',
          jsonb_build_object('product_id', v_product_id, 'expires_at', v_expires, 'today', v_today)
        );
      END IF;
    END IF;

    v_subtotal := v_subtotal + v_line_total;
    IF v_subtotal > 9223372036854775807 THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Subtotal melebihi batas BIGINT.',
        jsonb_build_object('subtotal', v_subtotal)
      );
    END IF;

    v_normalized := v_normalized || jsonb_build_array(jsonb_build_object(
      'index', v_index,
      'product_id', v_product_id,
      'product_name', v_product.name,
      'sku', v_product.sku,
      'unit_id', v_unit_id,
      'unit_code', v_unit.code,
      'unit_name', v_unit.name,
      'quantity', v_quantity,
      'factor_to_base', v_factor,
      'base_quantity', v_base_quantity,
      'unit_price', v_unit_price,
      'line_total', v_line_total,
      'expires_at', v_expires
    ));
  END LOOP;

  IF v_discount > 0 AND v_subtotal = 0 THEN
    RETURN public.fn_foundation_result_deny(
      'MD02', 'Diskon tidak boleh dipakai bila subtotal nol.',
      jsonb_build_object('discount', v_discount, 'subtotal', 0)
    );
  END IF;
  IF v_discount >= v_subtotal AND v_subtotal > 0 THEN
    RETURN public.fn_foundation_result_deny(
      'MD02', 'Diskon harus lebih kecil dari subtotal.',
      jsonb_build_object('discount', v_discount, 'subtotal', v_subtotal::BIGINT)
    );
  END IF;

  -- Alokasi diskon: lantai proporsional + sisa terbesar (pecahan terbesar,
  -- lalu urutan input), sehingga jumlah alokasi persis sama dengan diskon.
  IF v_discount = 0 OR v_subtotal = 0 THEN
    v_remainder := 0;
  ELSE
    SELECT count(*)::INT INTO v_remainder
    FROM jsonb_array_elements(v_normalized) e;
    -- v_remainder dihitung ulang di bawah sebagai diskon - jumlah lantai.
    v_remainder := 0;
    FOR v_row IN
      SELECT (e->>'index')::INT AS idx,
             floor(v_discount * (e->>'line_total')::NUMERIC / v_subtotal)::BIGINT AS net_floor
      FROM jsonb_array_elements(v_normalized) e
    LOOP
      v_floor_sum := v_floor_sum + v_row.net_floor;
    END LOOP;
    v_remainder := (v_discount - v_floor_sum)::INT;
  END IF;

  FOR v_row IN
    SELECT
      (e->>'index')::INT AS idx,
      e->>'product_id' AS product_id_text,
      e->>'product_name' AS product_name,
      e->>'sku' AS sku,
      e->>'unit_id' AS unit_id_text,
      e->>'unit_code' AS unit_code,
      e->>'unit_name' AS unit_name,
      (e->>'quantity')::NUMERIC AS quantity,
      (e->>'factor_to_base')::NUMERIC AS factor_to_base,
      (e->>'base_quantity')::NUMERIC AS base_quantity,
      (e->>'unit_price')::BIGINT AS unit_price,
      (e->>'line_total')::BIGINT AS line_total,
      NULLIF(e->>'expires_at', '')::DATE AS expires_at
    FROM jsonb_array_elements(v_normalized) e
    ORDER BY (e->>'index')::INT
  LOOP
    IF v_discount = 0 OR v_subtotal = 0 THEN
      v_alloc := 0;
    ELSE
      v_alloc := floor(v_discount * v_row.line_total / v_subtotal)::BIGINT;
      -- Beri +1 kepada baris dengan sisa pecahan terbesar hingga sisa habis:
      -- peringkat dihitung dari seluruh baris pada putaran ini.
      IF (
        SELECT count(*) FROM (
          SELECT (e2->>'index')::INT AS idx2,
                 (v_discount * (e2->>'line_total')::NUMERIC / v_subtotal)
                   - floor(v_discount * (e2->>'line_total')::NUMERIC / v_subtotal) AS frac2
          FROM jsonb_array_elements(v_normalized) e2
        ) ranked
        WHERE frac2 > (v_discount * v_row.line_total / v_subtotal)
                        - floor(v_discount * v_row.line_total / v_subtotal)
           OR (frac2 = (v_discount * v_row.line_total / v_subtotal)
                        - floor(v_discount * v_row.line_total / v_subtotal)
               AND idx2 < v_row.idx)
      ) < v_remainder THEN
        v_alloc := v_alloc + 1;
      END IF;
    END IF;

    v_line_net := v_row.line_total - v_alloc;

    IF round(v_line_net / v_row.base_quantity) > 9223372036854775807 THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Harga pokok per satuan dasar melebihi batas BIGINT.',
        jsonb_build_object('product_id', v_row.product_id_text, 'line_net', v_line_net)
      );
    END IF;
    v_unit_cost := round(v_line_net / v_row.base_quantity)::BIGINT;
    v_rounding_diff := v_line_net - round(v_unit_cost * v_row.base_quantity)::BIGINT;

    SELECT reference_cost INTO v_current_cost
    FROM public.product_costs WHERE product_id = v_row.product_id_text::UUID;

    v_change_pct := CASE
      WHEN v_current_cost IS NULL OR v_current_cost = 0 THEN NULL
      ELSE round((v_unit_cost - v_current_cost) * 100.0 / v_current_cost, 2)
    END;

    v_items_out := v_items_out || jsonb_build_array(jsonb_build_object(
      'index', v_row.idx,
      'product_id', v_row.product_id_text,
      'product_name', v_row.product_name,
      'sku', v_row.sku,
      'unit_id', v_row.unit_id_text,
      'unit_code', v_row.unit_code,
      'unit_name', v_row.unit_name,
      'quantity', v_row.quantity,
      'factor_to_base', v_row.factor_to_base,
      'base_quantity', v_row.base_quantity,
      'unit_price', v_row.unit_price,
      'line_total', v_row.line_total,
      'discount_allocated', v_alloc,
      'line_net', v_line_net,
      'unit_cost', v_unit_cost,
      'rounding_diff', v_rounding_diff,
      'expires_at', v_row.expires_at,
      'current_reference_cost', v_current_cost,
      'cost_change_percent', v_change_pct
    ));
  END LOOP;

  v_total := (v_subtotal - v_discount)::BIGINT;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'items', v_items_out,
    'subtotal', v_subtotal::BIGINT,
    'discount', v_discount,
    'total', v_total
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 8. RPC purchase_preview (ADMIN, baca-saja, tanpa penulisan apa pun).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.purchase_preview(
  p_items JSONB,
  p_discount BIGINT DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'purchase_preview';
  v_denial JSONB;
  v_plan JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'purchases', NULL, 'ADMIN',
    jsonb_build_object('discount', p_discount)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_plan := public.fn_purchase_plan_items(p_items, p_discount);
  IF v_plan->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL,
      COALESCE(v_plan #>> '{error,code}', 'MD02'),
      COALESCE(v_plan #>> '{error,message}', 'Item pembelian tidak valid.'),
      NULL,
      COALESCE(v_plan #> '{error}', '{}'::JSONB) - 'code' - 'message'
    );
  END IF;

  RETURN v_plan;
END;
$$;

-- ---------------------------------------------------------------------------
-- 9. RPC purchase_create (ADMIN, atomik, idempoten).
--    Supplier tetap (aktif) atau sementara (nama bebas, wajib lunas penuh).
--    Batch baru per baris (source PURCHASE), stok lewat PURCHASE movement,
--    product_costs diperbarui ke unit_cost pembelian terbaru yang dicatat
--    dengan audit jejak "PEMBELIAN <nomor>" per baris.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.purchase_create(
  p_supplier_id UUID DEFAULT NULL,
  p_supplier_name TEXT DEFAULT NULL,
  p_supplier_invoice TEXT DEFAULT NULL,
  p_location TEXT DEFAULT 'WAREHOUSE',
  p_purchase_date DATE DEFAULT NULL,
  p_items JSONB DEFAULT NULL,
  p_discount BIGINT DEFAULT 0,
  p_paid_amount BIGINT DEFAULT 0,
  p_payment_method TEXT DEFAULT NULL,
  p_note TEXT DEFAULT NULL,
  p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'purchase_create';
  v_scope CONSTANT TEXT := 'purchase_create';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID;
  v_today DATE := (now() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_location TEXT := upper(btrim(COALESCE(p_location, '')));
  v_location_id UUID;
  v_supplier_name TEXT := NULLIF(btrim(COALESCE(p_supplier_name, '')), '');
  v_supplier_invoice TEXT := NULLIF(btrim(COALESCE(p_supplier_invoice, '')), '');
  v_note TEXT := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_discount BIGINT := COALESCE(p_discount, 0);
  v_paid BIGINT := COALESCE(p_paid_amount, 0);
  v_method TEXT := upper(btrim(COALESCE(p_payment_method, '')));
  v_purchase_date DATE := COALESCE(p_purchase_date, v_today);
  v_is_temporary BOOLEAN;
  v_plan JSONB;
  v_doc_number TEXT;
  v_purchase_id UUID;
  v_item JSONB;
  v_batch_id UUID;
  v_batch_code TEXT;
  v_move JSONB;
  v_items_out JSONB := '[]'::JSONB;
  v_total BIGINT;
  v_status TEXT;
  v_old_cost BIGINT;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'purchases', NULL, 'ADMIN',
    jsonb_build_object(
      'supplier_id', p_supplier_id, 'supplier_name', p_supplier_name,
      'location', p_location, 'purchase_date', p_purchase_date,
      'discount', p_discount, 'paid_amount', p_paid_amount
    )
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF num_nonnulls(p_supplier_id, v_supplier_name) <> 1 THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'Isi tepat satu: supplier_id (supplier tetap) atau supplier_name (supplier sementara).',
      NULL, jsonb_build_object('supplier_id', p_supplier_id, 'supplier_name', p_supplier_name)
    );
  END IF;
  v_is_temporary := p_supplier_id IS NULL;

  IF v_supplier_name IS NOT NULL AND length(v_supplier_name) > 120 THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'Nama supplier sementara maksimal 120 karakter.',
      NULL, jsonb_build_object('supplier_name_length', length(v_supplier_name))
    );
  END IF;

  IF v_supplier_invoice IS NOT NULL AND length(v_supplier_invoice) > 60 THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'Nomor nota supplier maksimal 60 karakter.',
      NULL, jsonb_build_object('supplier_invoice_length', length(v_supplier_invoice))
    );
  END IF;

  IF v_note IS NOT NULL AND length(v_note) > 500 THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'Catatan maksimal 500 karakter.',
      NULL, jsonb_build_object('note_length', length(v_note))
    );
  END IF;

  IF v_location NOT IN ('WAREHOUSE', 'STORE') THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'Lokasi harus WAREHOUSE atau STORE.',
      NULL, jsonb_build_object('location', p_location)
    );
  END IF;

  IF v_purchase_date > v_today THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'Tanggal pembelian tidak boleh di masa depan.',
      NULL, jsonb_build_object('purchase_date', v_purchase_date, 'today', v_today)
    );
  END IF;

  IF v_discount < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'Diskon tidak boleh negatif.', NULL, jsonb_build_object('discount', v_discount)
    );
  END IF;

  IF v_paid < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'Jumlah bayar awal tidak boleh negatif.',
      NULL, jsonb_build_object('paid_amount', v_paid)
    );
  END IF;

  IF v_paid > 0 AND v_method NOT IN ('CASH', 'TRANSFER') THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'Metode pembayaran wajib CASH atau TRANSFER bila ada pembayaran awal.',
      NULL, jsonb_build_object('payment_method', p_payment_method)
    );
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_request_hash := md5(jsonb_build_object(
    'supplier_id', p_supplier_id, 'supplier_name', v_supplier_name,
    'supplier_invoice', v_supplier_invoice, 'location', v_location,
    'purchase_date', v_purchase_date, 'items', p_items,
    'discount', v_discount, 'paid_amount', v_paid,
    'payment_method', CASE WHEN v_paid > 0 THEN v_method ELSE NULL END,
    'note', v_note
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  v_actor := auth.uid();

  SELECT id INTO v_location_id FROM public.stock_locations WHERE code = v_location;
  IF v_location_id IS NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD03',
      'Lokasi tidak ditemukan.', NULL, jsonb_build_object('location', p_location)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF p_supplier_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public.suppliers WHERE id = p_supplier_id) THEN
      v_denial := public.fn_stock_deny(
        v_action, 'purchases', NULL, 'MD03',
        'Supplier tidak ditemukan.', NULL, jsonb_build_object('supplier_id', p_supplier_id)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.suppliers WHERE id = p_supplier_id AND is_active) THEN
      v_denial := public.fn_stock_deny(
        v_action, 'purchases', NULL, 'MD02',
        'Supplier tidak aktif.', NULL, jsonb_build_object('supplier_id', p_supplier_id)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
  END IF;

  v_plan := public.fn_purchase_plan_items(p_items, v_discount);
  IF v_plan->>'ok' IS DISTINCT FROM 'true' THEN
    v_denial := public.fn_stock_deny(
      v_action, 'purchases', NULL,
      COALESCE(v_plan #>> '{error,code}', 'MD02'),
      COALESCE(v_plan #>> '{error,message}', 'Item pembelian tidak valid.'),
      NULL,
      COALESCE(v_plan #> '{error}', '{}'::JSONB) - 'code' - 'message'
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  v_total := (v_plan #>> '{data,total}')::BIGINT;

  IF v_paid > v_total THEN
    v_denial := public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'Jumlah bayar awal tidak boleh melebihi total pembelian.',
      NULL, jsonb_build_object('paid_amount', v_paid, 'total', v_total)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_is_temporary AND v_paid <> v_total THEN
    v_denial := public.fn_stock_deny(
      v_action, 'purchases', NULL, 'MD02',
      'Supplier sementara wajib lunas penuh saat dicatat.',
      NULL, jsonb_build_object('paid_amount', v_paid, 'total', v_total)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  v_status := CASE
    WHEN v_paid = 0 AND v_total > 0 THEN 'UNPAID'
    WHEN v_paid < v_total THEN 'PARTIAL'
    ELSE 'PAID'
  END;

  v_doc_number := public.fn_purchase_next_doc_number();

  INSERT INTO public.purchases (
    doc_number, purchase_date, supplier_id, supplier_name, supplier_invoice,
    location_id, subtotal, discount, total, paid_total, payment_status, note, created_by
  ) VALUES (
    v_doc_number, v_purchase_date, p_supplier_id,
    CASE WHEN v_is_temporary THEN v_supplier_name ELSE NULL END,
    v_supplier_invoice, v_location_id,
    (v_plan #>> '{data,subtotal}')::BIGINT, v_discount, v_total,
    v_paid, v_status, v_note, v_actor
  ) RETURNING id INTO v_purchase_id;

  FOR v_item IN SELECT value FROM jsonb_array_elements(v_plan #> '{data,items}')
  LOOP
    INSERT INTO public.inventory_batches (
      batch_code, product_id, source, source_ref, unit_cost, quantity_received,
      received_at, expires_at, status, notes, created_by, updated_by
    ) VALUES (
      '', (v_item->>'product_id')::UUID, 'PURCHASE', v_doc_number,
      (v_item->>'unit_cost')::BIGINT, (v_item->>'base_quantity')::NUMERIC,
      clock_timestamp(), (v_item->>'expires_at')::DATE,
      'AVAILABLE', NULL, v_actor, v_actor
    ) RETURNING id, batch_code INTO v_batch_id, v_batch_code;

    v_move := public.fn_stock_apply_movement(
      v_batch_id, v_location_id, 'PURCHASE',
      (v_item->>'base_quantity')::NUMERIC,
      'PURCHASE', v_purchase_id::TEXT, v_note
    );
    IF v_move->>'ok' IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'Gagal mencatat stok masuk pembelian: %', v_move::TEXT
        USING ERRCODE = '22000';
    END IF;

    INSERT INTO public.purchase_items (
      purchase_id, product_id, unit_id, quantity, factor_to_base, base_quantity,
      unit_price, line_total, discount_allocated, line_net, unit_cost,
      rounding_diff, expires_at, batch_id
    ) VALUES (
      v_purchase_id,
      (v_item->>'product_id')::UUID,
      (v_item->>'unit_id')::UUID,
      (v_item->>'quantity')::NUMERIC,
      (v_item->>'factor_to_base')::NUMERIC,
      (v_item->>'base_quantity')::NUMERIC,
      (v_item->>'unit_price')::BIGINT,
      (v_item->>'line_total')::BIGINT,
      (v_item->>'discount_allocated')::BIGINT,
      (v_item->>'line_net')::BIGINT,
      (v_item->>'unit_cost')::BIGINT,
      (v_item->>'rounding_diff')::BIGINT,
      (v_item->>'expires_at')::DATE,
      v_batch_id
    );

    -- Modal acuan: pembelian terbaru yang dicatat menang, dengan jejak audit.
    SELECT reference_cost INTO v_old_cost
    FROM public.product_costs WHERE product_id = (v_item->>'product_id')::UUID;

    INSERT INTO public.product_costs (product_id, reference_cost, updated_by)
    VALUES ((v_item->>'product_id')::UUID, (v_item->>'unit_cost')::BIGINT, v_actor)
    ON CONFLICT (product_id) DO UPDATE
      SET reference_cost = EXCLUDED.reference_cost,
          updated_at = clock_timestamp(),
          updated_by = EXCLUDED.updated_by;

    PERFORM public.fn_stock_audit_write(
      v_action, 'product_costs', (v_item->>'product_id')::TEXT, 'SUCCESS',
      CASE WHEN v_old_cost IS NULL THEN NULL
           ELSE jsonb_build_object('reference_cost', v_old_cost) END,
      jsonb_build_object('reference_cost', (v_item->>'unit_cost')::BIGINT),
      'PEMBELIAN ' || v_doc_number
    );

    v_items_out := v_items_out || jsonb_build_array(jsonb_build_object(
      'product_id', (v_item->>'product_id')::UUID,
      'product_name', v_item->>'product_name',
      'sku', v_item->>'sku',
      'unit_id', (v_item->>'unit_id')::UUID,
      'unit_code', v_item->>'unit_code',
      'quantity', (v_item->>'quantity')::NUMERIC,
      'factor_to_base', (v_item->>'factor_to_base')::NUMERIC,
      'base_quantity', (v_item->>'base_quantity')::NUMERIC,
      'unit_price', (v_item->>'unit_price')::BIGINT,
      'line_total', (v_item->>'line_total')::BIGINT,
      'discount_allocated', (v_item->>'discount_allocated')::BIGINT,
      'line_net', (v_item->>'line_net')::BIGINT,
      'unit_cost', (v_item->>'unit_cost')::BIGINT,
      'rounding_diff', (v_item->>'rounding_diff')::BIGINT,
      'batch_id', v_batch_id,
      'batch_code', v_batch_code,
      'expires_at', (v_item->>'expires_at')::DATE
    ));
  END LOOP;

  IF v_paid > 0 THEN
    INSERT INTO public.supplier_payments (purchase_id, amount, method, note, created_by)
    VALUES (v_purchase_id, v_paid, v_method, NULL, v_actor);
  END IF;

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'purchase_id', v_purchase_id,
    'doc_number', v_doc_number,
    'purchase_date', v_purchase_date,
    'supplier_id', p_supplier_id,
    'supplier_name', CASE WHEN v_is_temporary THEN v_supplier_name ELSE NULL END,
    'supplier_invoice', v_supplier_invoice,
    'location_code', v_location,
    'location_id', v_location_id,
    'subtotal', (v_plan #>> '{data,subtotal}')::BIGINT,
    'discount', v_discount,
    'total', v_total,
    'paid_total', v_paid,
    'remaining', v_total - v_paid,
    'payment_status', v_status,
    'note', v_note,
    'items', v_items_out,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.fn_stock_audit_write(
    v_action, 'purchases', v_purchase_id::TEXT, 'SUCCESS',
    NULL,
    jsonb_build_object(
      'doc_number', v_doc_number,
      'supplier_id', p_supplier_id,
      'supplier_name', CASE WHEN v_is_temporary THEN v_supplier_name ELSE NULL END,
      'total', v_total,
      'paid_total', v_paid,
      'payment_status', v_status,
      'item_count', jsonb_array_length(v_items_out)
    ),
    v_note
  );

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 10. RPC purchase_list (OWNER/ADMIN).
--     `counts` dihitung atas himpunan terfilter pencarian/supplier/tanggal
--     (mengabaikan p_payment_status); `total` adalah jumlah terfilter penuh.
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
        'remaining', p.total - p.paid_total,
        'payment_status', p.payment_status,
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
-- 11. RPC purchase_get (OWNER/ADMIN).
-- ---------------------------------------------------------------------------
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
    'remaining', p.total - p.paid_total,
    'payment_status', p.payment_status,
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
-- 12. ACL: fungsi internal tanpa GRANT klien; empat RPC publik diberi
--     GRANT EXECUTE kepada authenticated (peran ditegakkan di dalam RPC).
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_purchases_guard()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_purchase_items_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_supplier_payments_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_purchase_next_doc_number()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_purchase_plan_items(JSONB, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.purchase_preview(JSONB, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.purchase_preview(JSONB, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.purchase_create(UUID, TEXT, TEXT, TEXT, DATE, JSONB, BIGINT, BIGINT, TEXT, TEXT, UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.purchase_create(UUID, TEXT, TEXT, TEXT, DATE, JSONB, BIGINT, BIGINT, TEXT, TEXT, UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.purchase_list(TEXT, UUID, TEXT, DATE, DATE, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.purchase_list(TEXT, UUID, TEXT, DATE, DATE, INTEGER, INTEGER) TO authenticated;

REVOKE ALL ON FUNCTION public.purchase_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.purchase_get(UUID) TO authenticated;
