-- ============================================================================
-- 20261221100000_sale_preview.sql
-- Tahap 7c-1: pratinjau penjualan (database + RPC, TANPA menyimpan apa pun).
--
-- Tahap ini HANYA menghitung: tidak membuat tabel penjualan, tidak memotong
-- stok, tidak menyentuh kas, tidak mengonsumsi approval, tidak menulis audit.
-- Penyimpanan penjualan (tabel sales, FIFO nyata, kas, idempotensi) = 7c-2.
--
-- Satu sumber kebenaran: fungsi INTERNAL `fn_sale_calculate(...)` (tanpa
-- GRANT ke authenticated) yang nanti dipakai ulang persis oleh checkout 7c-2.
-- Ia mengembalikan data publik + rincian internal (HPP per baris dan rencana
-- batch) dalam kunci terpisah `internal`; RPC publik `sale_preview` membuang
-- kunci `internal` itu sehingga TIDAK ADA informasi biaya/batch/HPP di hasil
-- untuk peran apa pun — hanya boolean `below_cost` per baris.
--
-- `fn_stock_fifo_plan` memakai FOR UPDATE sehingga tidak dipakai di preview;
-- `fn_sale_fifo_peek` adalah padanannya baca-saja dengan urutan identik
-- (received_at lalu id; status AVAILABLE; tidak kedaluwarsa; saldo > 0) tanpa
-- FOR UPDATE. Verifier membuktikan keduanya memilih batch yang sama.
--
-- Kontrak `approvals_required` (untuk UI dan konsumsi fn_approval_consume di
-- checkout 7c-2 dengan nilai identik):
--   - DISCOUNT:  subject {"op":"SALE_DISCOUNT","customer_id":<uuid|null>,
--     "lines":[{"product_id","unit_id","quantity","discount_amount"}...]}
--     hanya baris berdiskon, diurutkan product_id, quantity teks kanonik
--     tiga desimal; amount = discount_total.
--   - BELOW_COST_SALE: subject {"op":"SALE_BELOW_COST","customer_id":...,
--     "lines":[{"product_id","unit_id","quantity","line_net"}...]} hanya baris
--     below_cost, diurutkan product_id; amount = SUM(line_net) baris itu.
-- Subjek deterministik: md5(subject::text) sama untuk masukan yang sama.
--
-- Kode: PRC01 harga jual belum diatur; PRC02 syarat grosir belum terpenuhi;
-- PRC03 diskon hanya harga normal; PRC04 diskon melebihi subtotal baris;
-- PAY01 pembayaran tidak seimbang; PAY02 uang tunai kurang; QTY01 kuantitas
-- dasar melebihi tiga desimal; STK02 stok Toko tidak mencukupi (per baris).
-- Gaya meniru 5a/6a/6b/7a/7b: SECURITY DEFINER `search_path = public,
-- pg_temp`, hasil {ok:true,data}/{ok:false,code,message,error}, REVOKE ALL
-- lalu GRANT EXECUTE ke authenticated hanya untuk RPC publik.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Fungsi internal baca-saja fn_sale_fifo_peek: padanan fn_stock_fifo_plan
--    TANPA FOR UPDATE. Mengembalikan stok tersedia, kecukupan, item batch
--    yang akan terpakai, dan biaya FIFO terbulatkan (Rupiah) bila cukup.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_sale_fifo_peek(
  p_product_id UUID,
  p_location_id UUID,
  p_quantity NUMERIC
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_today DATE := (now() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_row RECORD;
  v_take NUMERIC(18,3);
  v_remaining NUMERIC(18,3);
  v_available NUMERIC(18,3) := 0;
  v_cost_sum NUMERIC := 0;
  v_items JSONB := '[]'::JSONB;
  v_sufficient BOOLEAN;
BEGIN
  SELECT COALESCE(SUM(bal.quantity), 0) INTO v_available
  FROM public.inventory_batches b
  JOIN public.inventory_batch_balances bal ON bal.batch_id = b.id
  WHERE b.product_id = p_product_id
    AND bal.location_id = p_location_id
    AND b.status = 'AVAILABLE'
    AND (b.expires_at IS NULL OR b.expires_at >= v_today)
    AND bal.quantity > 0;

  v_sufficient := p_quantity IS NOT NULL AND v_available >= p_quantity;
  v_remaining := COALESCE(p_quantity, 0);

  IF v_sufficient THEN
    FOR v_row IN
      SELECT b.id AS batch_id, b.batch_code, b.unit_cost, b.received_at, b.expires_at,
             bal.quantity
      FROM public.inventory_batches b
      JOIN public.inventory_batch_balances bal ON bal.batch_id = b.id
      WHERE b.product_id = p_product_id
        AND bal.location_id = p_location_id
        AND b.status = 'AVAILABLE'
        AND (b.expires_at IS NULL OR b.expires_at >= v_today)
        AND bal.quantity > 0
      ORDER BY b.received_at, b.id
    LOOP
      EXIT WHEN v_remaining <= 0;
      v_take := LEAST(v_remaining, v_row.quantity);
      v_items := v_items || jsonb_build_array(jsonb_build_object(
        'batch_id', v_row.batch_id,
        'batch_code', v_row.batch_code,
        'quantity', v_take,
        'unit_cost', v_row.unit_cost,
        'received_at', v_row.received_at,
        'expires_at', v_row.expires_at
      ));
      v_cost_sum := v_cost_sum + v_take * v_row.unit_cost;
      v_remaining := v_remaining - v_take;
    END LOOP;
  END IF;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'product_id', p_product_id,
    'location_id', p_location_id,
    'requested', p_quantity,
    'available', v_available,
    'sufficient', v_sufficient,
    'fifo_cost', CASE WHEN v_sufficient THEN round(v_cost_sum)::BIGINT ELSE NULL END,
    'items', v_items
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 2. Fungsi internal fn_sale_calculate: SATU sumber kebenaran hitungan
--    penjualan (dipakai sale_preview sekarang dan checkout 7c-2 nanti).
--    Tidak menulis apa pun. Galat seluruh panggilan (MD02/MD03) memakai
--    fn_foundation_result_deny biasa TANPA audit (preview tidak mengubah
--    apa pun); masalah per baris masuk `issues` tiap baris.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_sale_calculate(
  p_lines JSONB,
  p_customer_id UUID DEFAULT NULL,
  p_payment JSONB DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_store_id UUID;
  v_customer public.customers%ROWTYPE;
  v_elems JSONB;
  v_line_count INTEGER;
  v_item JSONB;
  v_product_id UUID;
  v_unit_id UUID;
  v_product public.products%ROWTYPE;
  v_unit public.units%ROWTYPE;
  v_factor NUMERIC;
  v_qty_text TEXT;
  v_qty NUMERIC(18,3);
  v_base_qty NUMERIC;
  v_qty01 BOOLEAN;
  v_use_wholesale BOOLEAN;
  v_discount_input BIGINT;
  v_price_source TEXT;
  v_unit_price BIGINT;
  v_line_subtotal BIGINT;
  v_applied_discount BIGINT := 0;
  v_line_net BIGINT;
  v_issues JSONB;
  v_has_issue BOOLEAN := false;
  v_peek JSONB;
  v_store_available NUMERIC(18,3);
  v_compare_cost BIGINT;
  v_compare_source TEXT;
  v_ref_cost BIGINT;
  v_below_cost BOOLEAN;
  v_seen UUID[] := '{}';
  v_public_lines JSONB := '[]'::JSONB;
  v_internal_lines JSONB := '[]'::JSONB;
  v_discount_lines JSONB := '[]'::JSONB;
  v_below_lines JSONB := '[]'::JSONB;
  v_below_amount BIGINT := 0;
  v_subtotal BIGINT := 0;
  v_discount_total BIGINT := 0;
  v_total_exact BIGINT := 0;
  v_calc_count INTEGER := 0;
  v_can_checkout BOOLEAN;
  v_cash_received BIGINT := 0;
  v_qris BIGINT := 0;
  v_transfer BIGINT := 0;
  v_non_cash BIGINT := 0;
  v_total_final BIGINT;
  v_rounding BIGINT;
  v_cash_due BIGINT;
  v_change BIGINT;
  v_payment_valid BOOLEAN := NULL;
  v_payment_issue JSONB := NULL;
  v_approvals JSONB := '[]'::JSONB;
  v_cash_open BOOLEAN;
  v_qty_canonical TEXT;
  v_data JSONB;
BEGIN
  SELECT id INTO v_store_id FROM public.stock_locations WHERE code = 'STORE';
  IF v_store_id IS NULL THEN
    RETURN public.fn_foundation_result_deny(
      'MD03', 'Lokasi Toko tidak ditemukan.', jsonb_build_object()
    );
  END IF;

  IF p_customer_id IS NOT NULL THEN
    SELECT * INTO v_customer FROM public.customers WHERE id = p_customer_id;
    IF NOT FOUND THEN
      RETURN public.fn_foundation_result_deny(
        'MD03', 'Pelanggan tidak ditemukan.',
        jsonb_build_object('customer_id', p_customer_id)
      );
    END IF;
    IF NOT v_customer.is_active THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Pelanggan tidak aktif.',
        jsonb_build_object('customer_id', p_customer_id)
      );
    END IF;
  END IF;

  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' THEN
    RETURN public.fn_foundation_result_deny(
      'MD02', 'lines wajib berupa array 1-100 baris.',
      jsonb_build_object('lines_type', jsonb_typeof(p_lines))
    );
  END IF;
  v_elems := p_lines;
  v_line_count := jsonb_array_length(v_elems);
  IF v_line_count < 1 OR v_line_count > 100 THEN
    RETURN public.fn_foundation_result_deny(
      'MD02', 'lines wajib berisi 1-100 baris.',
      jsonb_build_object('line_count', v_line_count)
    );
  END IF;

  -- Pembayaran: validasi bentuk di muka (kunci tak ada = 0).
  IF p_payment IS NOT NULL THEN
    IF jsonb_typeof(p_payment) <> 'object' THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Pembayaran wajib berupa objek JSON.',
        jsonb_build_object('payment_type', jsonb_typeof(p_payment))
      );
    END IF;
    IF (p_payment ? 'cash_received')
       AND (jsonb_typeof(p_payment -> 'cash_received') <> 'number'
         OR (p_payment ->> 'cash_received') !~ '^[0-9]{1,18}$') THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'cash_received harus bilangan bulat Rupiah >= 0.',
        jsonb_build_object('cash_received', p_payment ->> 'cash_received')
      );
    END IF;
    IF (p_payment ? 'qris')
       AND (jsonb_typeof(p_payment -> 'qris') <> 'number'
         OR (p_payment ->> 'qris') !~ '^[0-9]{1,18}$') THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'qris harus bilangan bulat Rupiah >= 0.',
        jsonb_build_object('qris', p_payment ->> 'qris')
      );
    END IF;
    IF (p_payment ? 'transfer')
       AND (jsonb_typeof(p_payment -> 'transfer') <> 'number'
         OR (p_payment ->> 'transfer') !~ '^[0-9]{1,18}$') THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'transfer harus bilangan bulat Rupiah >= 0.',
        jsonb_build_object('transfer', p_payment ->> 'transfer')
      );
    END IF;
    v_cash_received := COALESCE((p_payment ->> 'cash_received')::BIGINT, 0);
    v_qris := COALESCE((p_payment ->> 'qris')::BIGINT, 0);
    v_transfer := COALESCE((p_payment ->> 'transfer')::BIGINT, 0);
  END IF;

  FOR v_item IN SELECT value FROM jsonb_array_elements(v_elems) LOOP
    v_issues := '[]'::JSONB;
    v_qty01 := false;
    v_price_source := NULL;
    v_unit_price := NULL;
    v_line_subtotal := NULL;
    v_line_net := NULL;
    v_applied_discount := 0;
    v_compare_cost := NULL;
    v_compare_source := NULL;
    v_below_cost := NULL;
    v_store_available := 0;

    IF jsonb_typeof(v_item) <> 'object' THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Setiap baris harus berupa objek JSON.', jsonb_build_object()
      );
    END IF;

    v_product_id := public.fn_stock_parse_uuid(v_item ->> 'product_id');
    IF v_product_id IS NULL THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'product_id wajib berupa UUID yang valid.',
        jsonb_build_object('product_id', v_item ->> 'product_id')
      );
    END IF;
    IF v_product_id = ANY (v_seen) THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Satu produk hanya boleh satu baris; gabungkan kuantitasnya.',
        jsonb_build_object('product_id', v_product_id)
      );
    END IF;
    v_seen := v_seen || v_product_id;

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

    v_unit_id := public.fn_stock_parse_uuid(v_item ->> 'unit_id');
    IF v_unit_id IS NULL THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'unit_id wajib berupa UUID yang valid.',
        jsonb_build_object('product_id', v_product_id, 'unit_id', v_item ->> 'unit_id')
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

    v_qty_text := btrim(COALESCE(v_item ->> 'quantity', ''));
    IF v_qty_text !~ '^[0-9]{1,15}(\.[0-9]{1,3})?$' THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Kuantitas harus lebih dari 0 dan maksimal tiga angka desimal.',
        jsonb_build_object('product_id', v_product_id, 'quantity', v_item ->> 'quantity')
      );
    END IF;
    v_qty := public.fn_stock_parse_numeric(v_qty_text)::NUMERIC(18,3);
    IF v_qty IS NULL OR v_qty <= 0 OR v_qty <> round(v_qty, 3) THEN
      RETURN public.fn_foundation_result_deny(
        'MD02', 'Kuantitas harus lebih dari 0 dan maksimal tiga angka desimal.',
        jsonb_build_object('product_id', v_product_id, 'quantity', v_item ->> 'quantity')
      );
    END IF;

    v_base_qty := v_qty * v_factor;
    IF v_base_qty <> round(v_base_qty, 3) THEN
      v_qty01 := true;
    END IF;

    IF v_item ? 'use_wholesale' AND v_item -> 'use_wholesale' IS NOT NULL THEN
      IF jsonb_typeof(v_item -> 'use_wholesale') <> 'boolean' THEN
        RETURN public.fn_foundation_result_deny(
          'MD02', 'use_wholesale harus boolean.',
          jsonb_build_object('product_id', v_product_id)
        );
      END IF;
      v_use_wholesale := (v_item ->> 'use_wholesale') = 'true';
    ELSE
      v_use_wholesale := false;
    END IF;

    IF v_item ? 'discount_amount' AND v_item -> 'discount_amount' IS NOT NULL THEN
      IF jsonb_typeof(v_item -> 'discount_amount') <> 'number'
         OR (v_item ->> 'discount_amount') !~ '^[0-9]{1,18}$' THEN
        RETURN public.fn_foundation_result_deny(
          'MD02', 'discount_amount harus bilangan bulat Rupiah >= 0.',
          jsonb_build_object('product_id', v_product_id, 'discount_amount', v_item ->> 'discount_amount')
        );
      END IF;
      v_discount_input := (v_item ->> 'discount_amount')::BIGINT;
    ELSE
      v_discount_input := 0;
    END IF;

    -- Stok Toko tersedia (selalu boleh dilihat kasir) untuk semua baris.
    SELECT COALESCE(SUM(bal.quantity), 0)::NUMERIC(18,3) INTO v_store_available
    FROM public.inventory_batches b
    JOIN public.inventory_batch_balances bal ON bal.batch_id = b.id
    WHERE b.product_id = v_product_id
      AND bal.location_id = v_store_id
      AND b.status = 'AVAILABLE'
      AND (b.expires_at IS NULL OR b.expires_at >= (now() AT TIME ZONE 'Asia/Jakarta')::DATE)
      AND bal.quantity > 0;

    IF v_qty01 THEN
      v_issues := v_issues || jsonb_build_array(jsonb_build_object(
        'code', 'QTY01',
        'message', 'Kuantitas dasar melebihi tiga angka desimal.'
      ));
    ELSE
      -- Urutan harga PRD §7.1: CUSTOMER > WHOLESALE (bila diminta) > NORMAL.
      v_unit_price := NULL;
      IF p_customer_id IS NOT NULL THEN
        SELECT price INTO v_unit_price FROM public.customer_price_rules
        WHERE customer_id = p_customer_id AND product_id = v_product_id
          AND unit_id = v_unit_id AND is_active;
        IF FOUND THEN
          v_price_source := 'CUSTOMER';
        END IF;
      END IF;

      IF v_price_source IS NULL AND v_use_wholesale THEN
        SELECT price INTO v_unit_price FROM public.product_prices
        WHERE product_id = v_product_id AND unit_id = v_unit_id
          AND price_type = 'WHOLESALE' AND is_active
          AND min_quantity <= v_qty
        ORDER BY min_quantity DESC
        LIMIT 1;
        IF FOUND THEN
          v_price_source := 'WHOLESALE';
        ELSE
          v_unit_price := NULL;
          v_issues := v_issues || jsonb_build_array(jsonb_build_object(
            'code', 'PRC02',
            'message', 'Syarat kuantitas grosir belum terpenuhi.'
          ));
        END IF;
      END IF;

      IF v_price_source IS NULL THEN
        SELECT price INTO v_unit_price FROM public.product_prices
        WHERE product_id = v_product_id AND unit_id = v_unit_id
          AND price_type = 'NORMAL' AND is_active;
        IF FOUND THEN
          v_price_source := 'NORMAL';
        ELSE
          v_unit_price := NULL;
          v_issues := v_issues || jsonb_build_array(jsonb_build_object(
            'code', 'PRC01',
            'message', 'Harga jual belum diatur untuk satuan ini.'
          ));
        END IF;
      END IF;

      IF v_unit_price IS NOT NULL THEN
        IF v_qty * v_unit_price > 9223372036854775807 THEN
          RETURN public.fn_foundation_result_deny(
            'MD02', 'Nilai baris melebihi batas BIGINT.',
            jsonb_build_object('product_id', v_product_id)
          );
        END IF;
        v_line_subtotal := round(v_qty * v_unit_price)::BIGINT;

        IF v_discount_input > 0 AND v_price_source <> 'NORMAL' THEN
          v_issues := v_issues || jsonb_build_array(jsonb_build_object(
            'code', 'PRC03',
            'message', 'Diskon hanya untuk harga normal.'
          ));
          v_applied_discount := 0;
        ELSIF v_discount_input > v_line_subtotal THEN
          v_issues := v_issues || jsonb_build_array(jsonb_build_object(
            'code', 'PRC04',
            'message', 'Diskon melebihi subtotal baris.'
          ));
          v_applied_discount := 0;
        ELSE
          v_applied_discount := v_discount_input;
        END IF;
        v_line_net := v_line_subtotal - v_applied_discount;

        -- Di bawah HPP: FIFO peek bila stok cukup, selain itu reference_cost.
        v_peek := public.fn_sale_fifo_peek(v_product_id, v_store_id, v_base_qty::NUMERIC(18,3));
        IF (v_peek #>> '{data,sufficient}') = 'true' THEN
          v_compare_cost := (v_peek #>> '{data,fifo_cost}')::BIGINT;
          v_compare_source := 'FIFO';
        ELSE
          SELECT reference_cost INTO v_ref_cost FROM public.product_costs
          WHERE product_id = v_product_id;
          IF FOUND THEN
            v_compare_cost := round(v_ref_cost * v_base_qty)::BIGINT;
            v_compare_source := 'REFERENCE';
          END IF;
        END IF;
        IF v_compare_cost IS NOT NULL THEN
          v_below_cost := v_line_net < v_compare_cost;
        END IF;

        v_calc_count := v_calc_count + 1;
        v_subtotal := v_subtotal + v_line_subtotal;
        v_discount_total := v_discount_total + v_applied_discount;
        v_total_exact := v_total_exact + v_line_net;
        IF v_subtotal > 9223372036854775807 OR v_total_exact > 9223372036854775807 THEN
          RETURN public.fn_foundation_result_deny(
            'MD02', 'Total melebihi batas BIGINT.', jsonb_build_object()
          );
        END IF;
      END IF;

      IF v_base_qty > v_store_available THEN
        v_issues := v_issues || jsonb_build_array(jsonb_build_object(
          'code', 'STK02',
          'message', 'Stok Toko tidak mencukupi. Minta pemindahan dari Gudang.'
        ));
      END IF;
    END IF;

    IF jsonb_array_length(v_issues) > 0 THEN
      v_has_issue := true;
    END IF;

    v_qty_canonical := to_char(v_qty, 'FM999999999999999.000');
    v_public_lines := v_public_lines || jsonb_build_array(jsonb_build_object(
      'product_id', v_product_id,
      'product_name', v_product.name,
      'sku', v_product.sku,
      'unit_id', v_unit_id,
      'unit_code', v_unit.code,
      'unit_name', v_unit.name,
      'quantity', v_qty,
      'base_quantity', v_base_qty,
      'use_wholesale', v_use_wholesale,
      'price_source', v_price_source,
      'unit_price', v_unit_price,
      'line_subtotal', v_line_subtotal,
      'discount_amount', v_applied_discount,
      'line_net', v_line_net,
      'below_cost', v_below_cost,
      'store_available_base_quantity', v_store_available,
      'issues', v_issues
    ));

    v_internal_lines := v_internal_lines || jsonb_build_array(jsonb_build_object(
      'product_id', v_product_id,
      'unit_id', v_unit_id,
      'base_quantity', v_base_qty,
      'compare_total', v_compare_cost,
      'compare_source', v_compare_source,
      'fifo_items', CASE WHEN v_compare_source = 'FIFO'
        THEN (public.fn_sale_fifo_peek(v_product_id, v_store_id, v_base_qty::NUMERIC(18,3)) #> '{data,items}')
        ELSE '[]'::JSONB END
    ));

    IF v_applied_discount > 0 AND v_line_net IS NOT NULL THEN
      v_discount_lines := v_discount_lines || jsonb_build_array(jsonb_build_object(
        'product_id', v_product_id,
        'unit_id', v_unit_id,
        'quantity', v_qty_canonical,
        'discount_amount', v_applied_discount
      ));
    END IF;
    IF v_below_cost IS TRUE AND v_line_net IS NOT NULL THEN
      v_below_lines := v_below_lines || jsonb_build_array(jsonb_build_object(
        'product_id', v_product_id,
        'unit_id', v_unit_id,
        'quantity', v_qty_canonical,
        'line_net', v_line_net
      ));
      v_below_amount := v_below_amount + v_line_net;
    END IF;
  END LOOP;

  IF v_calc_count > 0 AND v_total_exact = 0 THEN
    RETURN public.fn_foundation_result_deny(
      'MD02', 'Total penjualan tidak boleh nol.',
      jsonb_build_object('total_exact', 0)
    );
  END IF;

  -- Pembulatan dan pembayaran (PRD §7.2).
  IF p_payment IS NULL THEN
    v_total_final := ((v_total_exact + 499) / 500) * 500;
    v_rounding := v_total_final - v_total_exact;
  ELSE
    v_non_cash := v_qris + v_transfer;
    IF v_cash_received = 0 AND v_non_cash = v_total_exact THEN
      v_total_final := v_total_exact;
      v_rounding := 0;
      v_cash_due := 0;
      v_change := 0;
      v_payment_valid := true;
    ELSE
      v_total_final := ((v_total_exact + 499) / 500) * 500;
      v_rounding := v_total_final - v_total_exact;
      v_cash_due := v_total_final - v_non_cash;
      v_change := v_cash_received - v_cash_due;
      IF v_non_cash > v_total_final THEN
        v_payment_valid := false;
        v_payment_issue := jsonb_build_object(
          'code', 'PAY01', 'message', 'Pembayaran tidak seimbang.'
        );
      ELSIF v_cash_received < v_cash_due THEN
        v_payment_valid := false;
        v_payment_issue := jsonb_build_object(
          'code', 'PAY02', 'message', 'Uang tunai diterima kurang.'
        );
      ELSE
        v_payment_valid := true;
      END IF;
    END IF;
  END IF;

  v_can_checkout := NOT v_has_issue AND v_line_count >= 1
    AND (p_payment IS NULL OR COALESCE(v_payment_valid, false));

  -- approvals_required: DISCOUNT lalu BELOW_COST_SALE, baris urut product_id.
  IF v_discount_total > 0 THEN
    v_approvals := v_approvals || jsonb_build_array(jsonb_build_object(
      'action', 'DISCOUNT',
      'subject', jsonb_build_object(
        'op', 'SALE_DISCOUNT',
        'customer_id', p_customer_id,
        'lines', COALESCE((
          SELECT jsonb_agg(elem ORDER BY (elem ->> 'product_id')::UUID)
          FROM jsonb_array_elements(v_discount_lines) elem
        ), '[]'::JSONB)
      ),
      'amount', v_discount_total
    ));
  END IF;
  IF jsonb_array_length(v_below_lines) > 0 THEN
    v_approvals := v_approvals || jsonb_build_array(jsonb_build_object(
      'action', 'BELOW_COST_SALE',
      'subject', jsonb_build_object(
        'op', 'SALE_BELOW_COST',
        'customer_id', p_customer_id,
        'lines', COALESCE((
          SELECT jsonb_agg(elem ORDER BY (elem ->> 'product_id')::UUID)
          FROM jsonb_array_elements(v_below_lines) elem
        ), '[]'::JSONB)
      ),
      'amount', v_below_amount
    ));
  END IF;

  v_cash_open := EXISTS (
    SELECT 1 FROM public.cash_sessions WHERE status = 'OPEN'
  );

  v_data := jsonb_build_object(
    'customer_id', p_customer_id,
    'lines', v_public_lines,
    'subtotal', v_subtotal,
    'discount_total', v_discount_total,
    'total_exact', v_total_exact,
    'total_if_cash', ((v_total_exact + 499) / 500) * 500,
    'rounding_if_cash', (((v_total_exact + 499) / 500) * 500) - v_total_exact,
    'payment', CASE WHEN p_payment IS NULL THEN NULL ELSE jsonb_build_object(
      'cash_received', v_cash_received,
      'qris', v_qris,
      'transfer', v_transfer,
      'non_cash', v_non_cash,
      'total_final', v_total_final,
      'rounding', v_rounding,
      'cash_due', v_cash_due,
      'change', v_change,
      'payment_valid', v_payment_valid,
      'payment_issue', v_payment_issue
    ) END,
    'can_checkout', v_can_checkout,
    'cash_session_open', v_cash_open,
    'needs_cash_session', NOT v_cash_open,
    'approvals_required', v_approvals,
    'internal', jsonb_build_object(
      'store_location_id', v_store_id,
      'lines', v_internal_lines
    )
  );
  -- Bila tanpa pembayaran, total_final/rounding mengikuti versi tunai di atas.
  IF p_payment IS NULL THEN
    v_data := v_data || jsonb_build_object(
      'total_final', v_total_final,
      'rounding', v_rounding
    );
  END IF;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 3. RPC publik sale_preview: hanya membungkus fn_sale_calculate dan
--    MEMBUANG kunci `internal` (semua informasi biaya/batch/HPP). Tidak
--    mengunci, tidak menulis, tidak mengonsumsi approval, tidak menulis audit.
--    Kasir wajib sesi kasir aktif (pola 7b); OWNER/ADMIN tidak wajib.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sale_preview(
  p_lines JSONB DEFAULT NULL,
  p_customer_id UUID DEFAULT NULL,
  p_payment JSONB DEFAULT NULL,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_preview';
  v_denial JSONB;
  v_calc JSONB;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'products', NULL, 'CASHIER',
    jsonb_build_object(
      'line_count', CASE WHEN jsonb_typeof(p_lines) = 'array'
        THEN jsonb_array_length(p_lines) ELSE NULL END,
      'customer_id', p_customer_id,
      'has_payment', p_payment IS NOT NULL
    )
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_calc := public.fn_sale_calculate(p_lines, p_customer_id, p_payment);
  IF v_calc->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_calc;
  END IF;

  v_data := v_calc -> 'data';
  v_data := v_data - 'internal';

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 4. ACL: fungsi internal tanpa GRANT klien; hanya sale_preview publik.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_sale_fifo_peek(UUID, UUID, NUMERIC)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_sale_calculate(JSONB, UUID, JSONB)
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.sale_preview(JSONB, UUID, JSONB, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_preview(JSONB, UUID, JSONB, UUID, BIGINT) TO authenticated;
