-- ============================================================================
-- 20261215100000_stock_transfers.sql
-- Tahap 5b: pemindahan stok Gudang ↔ Toko (database + RPC, tanpa UI).
-- Migration ini mengasumsikan migration 5a sudah diterapkan (tabel stock_locations,
-- inventory_batches, stock_movements, dll. sudah ada). LANGKAH A: tabel, trigger,
-- RLS, penomoran dokumen, dan RPC stock_transfer_preview/create/list/get.
-- RPC permintaan kasir (request_create/list/reject) adalah LANGKAH B, belum di sini.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Tabel pengecek nomor dokumen (internal, tanpa akses authenticated).
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.stock_document_counters (
  prefix TEXT NOT NULL,
  period TEXT NOT NULL,
  last_value INT NOT NULL DEFAULT 0,
  PRIMARY KEY (prefix, period)
);

-- ---------------------------------------------------------------------------
-- 2. Tabel permintaan pemindahan (harus DIBUAT SEBELUMNYA sebelum stock_transfers
--     karena FK pada stock_transfers.request_id). Urutan ini penting untuk migrasi
--     yang bisa dijalankan berurutan.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.stock_transfer_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  request_number TEXT NOT NULL UNIQUE,
  requested_by UUID NOT NULL REFERENCES public.profiles(user_id),
  note TEXT CHECK (length(note) <= 500),
  status TEXT NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING','APPROVED','REJECTED')),
  decided_by UUID REFERENCES public.profiles(user_id),
  decided_at TIMESTAMPTZ,
  decision_reason TEXT,
  transfer_id UUID UNIQUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  CONSTRAINT chk_request_status_consistency
    CHECK (
      (status = 'PENDING'    AND decided_by IS NULL AND decided_at IS NULL AND decision_reason IS NULL AND transfer_id IS NULL)
      OR (status = 'APPROVED' AND decided_by IS NOT NULL AND transfer_id IS NOT NULL)
      OR (status = 'REJECTED' AND decision_reason IS NOT NULL AND transfer_id IS NULL)
    ));

CREATE INDEX idx_stock_transfer_requests_status ON public.stock_transfer_requests (status);
CREATE INDEX idx_stock_transfer_requests_created ON public.stock_transfer_requests (created_at DESC);

-- ---------------------------------------------------------------------------
-- 3. stock_transfers: header pemindahan (dibuat setelah stock_transfer_requests).
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.stock_transfers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  doc_number TEXT NOT NULL UNIQUE,
  direction TEXT NOT NULL CHECK (direction IN ('WAREHOUSE_TO_STORE','STORE_TO_WAREHOUSE')),
  from_location_id UUID NOT NULL REFERENCES public.stock_locations(id),
  to_location_id  UUID NOT NULL REFERENCES public.stock_locations(id),
  request_id UUID REFERENCES public.stock_transfer_requests(id) UNIQUE,
  note TEXT CHECK (length(note) <= 500),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id),
  CONSTRAINT chk_stock_transfers_locations_diff
    CHECK (from_location_id <> to_location_id)
);

CREATE INDEX idx_stock_transfers_direction ON public.stock_transfers (direction);
CREATE INDEX idx_stock_transfers_created_at ON public.stock_transfers (created_at DESC);

-- ---------------------------------------------------------------------------
-- 4. stock_transfer_items: baris per produk di pemindahan.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.stock_transfer_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transfer_id UUID NOT NULL REFERENCES public.stock_transfers(id) ON DELETE CASCADE,
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  quantity NUMERIC(18,3) NOT NULL CHECK (quantity > 0),
  UNIQUE (transfer_id, product_id)
);

-- ---------------------------------------------------------------------------
-- 5. stock_transfer_allocations: per batch di pemindahan, append-only.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.stock_transfer_allocations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transfer_item_id UUID NOT NULL REFERENCES public.stock_transfer_items(id) ON DELETE CASCADE,
  batch_id UUID NOT NULL REFERENCES public.inventory_batches(id) ON DELETE RESTRICT,
  quantity NUMERIC(18,3) NOT NULL CHECK (quantity > 0),
  unit_cost BIGINT NOT NULL CHECK (unit_cost >= 0),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_stock_transfer_allocations_item ON public.stock_transfer_allocations (transfer_item_id);
CREATE INDEX idx_stock_transfer_allocations_batch ON public.stock_transfer_allocations (batch_id);

-- ---------------------------------------------------------------------------
-- 6. stock_transfer_request_items: baris permintaan.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.stock_transfer_request_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  request_id UUID NOT NULL REFERENCES public.stock_transfer_requests(id) ON DELETE CASCADE,
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  quantity NUMERIC(18,3) NOT NULL CHECK (quantity > 0),
  UNIQUE (request_id, product_id)
);

-- ---------------------------------------------------------------------------
-- 7. Trigger append-only: UPDATE/DELETE DITOLAK pada tabel pemindahan,
--    item pemindahan, alokasi, dan item permintaan. Hanya stock_transfer_requests
--    boleh berubah (PENDING→APPROVED/REJECTED) sekali saja lewat RPC;
--    status final tidak bisa diubah lagi.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_stock_transfers_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'stock_transfers bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;
CREATE TRIGGER trg_stock_transfers_append_only
  BEFORE UPDATE OR DELETE ON public.stock_transfers
  FOR EACH ROW EXECUTE FUNCTION public.fn_stock_transfers_append_only();

CREATE OR REPLACE FUNCTION public.fn_stock_transfer_items_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'stock_transfer_items bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;
CREATE TRIGGER trg_stock_transfer_items_append_only
  BEFORE UPDATE OR DELETE ON public.stock_transfer_items
  FOR EACH ROW EXECUTE FUNCTION public.fn_stock_transfer_items_append_only();

CREATE OR REPLACE FUNCTION public.fn_stock_transfer_allocations_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'stock_transfer_allocations bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;
CREATE TRIGGER trg_stock_transfer_allocations_append_only
  BEFORE UPDATE OR DELETE ON public.stock_transfer_allocations
  FOR EACH ROW EXECUTE FUNCTION public.fn_stock_transfer_allocations_append_only();

CREATE OR REPLACE FUNCTION public.fn_stock_transfer_request_items_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'stock_transfer_request_items bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;
CREATE TRIGGER trg_stock_transfer_request_items_append_only
  BEFORE UPDATE OR DELETE ON public.stock_transfer_request_items
  FOR EACH ROW EXECUTE FUNCTION public.fn_stock_transfer_request_items_append_only();

CREATE OR REPLACE FUNCTION public.fn_stock_transfer_requests_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'stock_transfer_requests bersifat append-only: DELETE tidak diizinkan'
      USING ERRCODE = '42501';
  END IF;

  IF OLD.status <> 'PENDING' THEN
    RAISE EXCEPTION 'Permintaan sudah diproses; status final tidak dapat diubah.'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.request_number IS DISTINCT FROM OLD.request_number
     OR NEW.requested_by IS DISTINCT FROM OLD.requested_by
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'Kolom identitas permintaan tidak dapat diubah.'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.status NOT IN ('APPROVED', 'REJECTED') THEN
    RAISE EXCEPTION 'Status permintaan hanya dapat berubah ke APPROVED atau REJECTED.'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.status = 'APPROVED' AND (NEW.transfer_id IS NULL OR NEW.decided_by IS NULL) THEN
    RAISE EXCEPTION 'Permintaan APPROVED wajib memiliki transfer_id dan decided_by.'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.status = 'REJECTED' AND (NEW.decision_reason IS NULL OR btrim(NEW.decision_reason) = ''
     OR NEW.transfer_id IS NOT NULL) THEN
    RAISE EXCEPTION 'Permintaan REJECTED wajib memiliki alasan dan tanpa transfer_id.'
      USING ERRCODE = '42501';
  END IF;

  NEW.decided_at := COALESCE(NEW.decided_at, now());
  RETURN NEW;
END;
$$;
CREATE TRIGGER trg_stock_transfer_requests_guard
  BEFORE UPDATE OR DELETE ON public.stock_transfer_requests
  FOR EACH ROW EXECUTE FUNCTION public.fn_stock_transfer_requests_guard();

-- ---------------------------------------------------------------------------
-- 8. RLS dan hak akses.
-- ---------------------------------------------------------------------------
ALTER TABLE public.stock_document_counters ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_document_counters FORCE ROW LEVEL SECURITY;

ALTER TABLE public.stock_transfers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_transfers FORCE ROW LEVEL SECURITY;
ALTER TABLE public.stock_transfer_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_transfer_items FORCE ROW LEVEL SECURITY;
ALTER TABLE public.stock_transfer_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_transfer_allocations FORCE ROW LEVEL SECURITY;
ALTER TABLE public.stock_transfer_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_transfer_requests FORCE ROW LEVEL SECURITY;
ALTER TABLE public.stock_transfer_request_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_transfer_request_items FORCE ROW LEVEL SECURITY;

-- stock_document_counters: internal — RLS aktif TANPA policy/GRANT untuk
-- authenticated sama sekali; hanya dipanggil fungsi SECURITY DEFINER.

CREATE POLICY stock_transfers_select_owner_admin ON public.stock_transfers
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

CREATE POLICY stock_transfer_items_select_owner_admin ON public.stock_transfer_items
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

CREATE POLICY stock_transfer_allocations_select_owner_admin ON public.stock_transfer_allocations
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

CREATE POLICY stock_transfer_requests_select_owner_admin ON public.stock_transfer_requests
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

CREATE POLICY stock_transfer_request_items_select_owner_admin ON public.stock_transfer_request_items
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

REVOKE ALL ON TABLE
  public.stock_document_counters, public.stock_transfers,
  public.stock_transfer_items, public.stock_transfer_allocations,
  public.stock_transfer_requests, public.stock_transfer_request_items
FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE
  public.stock_transfers,
  public.stock_transfer_items, public.stock_transfer_allocations,
  public.stock_transfer_requests, public.stock_transfer_request_items
TO authenticated;

-- ---------------------------------------------------------------------------
-- 9. Penomoran dokumen: TRF-YYYYMM-NNN dan REQ-YYYYMM-NNN (Asia/Jakarta).
--    Aman untuk dua transaksi bersamaan: satu baris counter per (prefix, period)
--    dikunci lewat INSERT ... ON CONFLICT DO UPDATE ... RETURNING.
--    Fungsi internal: tanpa GRANT ke role klien.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_stock_next_doc_number(p_prefix TEXT)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_prefix TEXT := upper(btrim(COALESCE(p_prefix, '')));
  v_period TEXT := to_char(clock_timestamp() AT TIME ZONE 'Asia/Jakarta', 'YYYYMM');
  v_value INTEGER;
BEGIN
  IF v_prefix NOT IN ('TRF', 'REQ') THEN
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
-- 10. Rencana FIFO baca-saja untuk preview (tanpa FOR UPDATE, tanpa audit).
--     Bentuk hasil sama dengan fn_stock_fifo_plan; penolakan memakai
--     fn_foundation_result_deny langsung (MD02/MD03/STK02).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_stock_fifo_plan_preview(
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
  v_items JSONB := '[]'::JSONB;
BEGIN
  IF p_product_id IS NULL OR p_location_id IS NULL
     OR p_quantity IS NULL OR p_quantity <= 0
     OR p_quantity <> round(p_quantity, 3) THEN
    RETURN public.fn_foundation_result_deny(
      'MD02', 'Produk, lokasi, dan kuantitas positif maksimal tiga desimal wajib valid.',
      jsonb_build_object('product_id', p_product_id, 'location_id', p_location_id, 'quantity', p_quantity)
    );
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.products WHERE id = p_product_id) THEN
    RETURN public.fn_foundation_result_deny(
      'MD03', 'Produk tidak ditemukan.', jsonb_build_object('product_id', p_product_id)
    );
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.stock_locations WHERE id = p_location_id) THEN
    RETURN public.fn_foundation_result_deny(
      'MD03', 'Lokasi tidak ditemukan.', jsonb_build_object('location_id', p_location_id)
    );
  END IF;

  v_remaining := p_quantity;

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
    v_available := v_available + v_row.quantity;

    IF v_remaining > 0 THEN
      v_take := LEAST(v_remaining, v_row.quantity);
      v_items := v_items || jsonb_build_array(jsonb_build_object(
        'batch_id', v_row.batch_id,
        'batch_code', v_row.batch_code,
        'quantity', v_take,
        'unit_cost', v_row.unit_cost,
        'received_at', v_row.received_at,
        'expires_at', v_row.expires_at
      ));
      v_remaining := v_remaining - v_take;
    END IF;
  END LOOP;

  IF v_available < p_quantity THEN
    RETURN public.fn_foundation_result_deny(
      'STK02', 'Stok tersedia tidak mencukupi.',
      jsonb_build_object(
        'product_id', p_product_id,
        'location_id', p_location_id,
        'requested', p_quantity,
        'available', v_available
      )
    );
  END IF;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'product_id', p_product_id,
    'location_id', p_location_id,
    'requested', p_quantity,
    'available', v_available,
    'items', v_items
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 11. Helper internal: format kuantitas untuk pesan STK02 (12.000 -> 12).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_stock_format_quantity(p_quantity NUMERIC)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_text TEXT := p_quantity::TEXT;
BEGIN
  IF position('.' IN v_text) > 0 THEN
    v_text := rtrim(v_text, '0');
    v_text := rtrim(v_text, '.');
  END IF;
  RETURN v_text;
END;
$$;

-- ---------------------------------------------------------------------------
-- 12. RPC stock_transfer_preview (ADMIN, baca-saja).
--     Galat stok per produk dikembalikan sebagai field error pada item ybs,
--     bukan penolakan seluruh panggilan; argumen tidak valid tetap MD02/MD03.
--     Produk nonaktif boleh dipratinjau (pemindahan produk nonaktif diizinkan).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_transfer_preview(
  p_direction TEXT,
  p_items JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_transfer_preview';
  v_denial JSONB;
  v_direction TEXT := upper(btrim(COALESCE(p_direction, '')));
  v_from_code TEXT;
  v_from_name TEXT;
  v_from_id UUID;
  v_item JSONB;
  v_product_id UUID;
  v_product public.products%ROWTYPE;
  v_unit public.units%ROWTYPE;
  v_quantity_text TEXT;
  v_quantity NUMERIC(18,3);
  v_plan JSONB;
  v_seen UUID[] := '{}';
  v_items JSONB := '[]'::JSONB;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_transfers', NULL, 'ADMIN',
    jsonb_build_object('direction', p_direction)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF v_direction NOT IN ('WAREHOUSE_TO_STORE', 'STORE_TO_WAREHOUSE') THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfers', NULL, 'MD02',
      'Arah harus WAREHOUSE_TO_STORE atau STORE_TO_WAREHOUSE.',
      NULL, jsonb_build_object('direction', p_direction)
    );
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfers', NULL, 'MD02',
      'p_items harus berupa array.', NULL,
      jsonb_build_object('items_type', jsonb_typeof(p_items))
    );
  END IF;

  IF jsonb_array_length(p_items) < 1 OR jsonb_array_length(p_items) > 50 THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfers', NULL, 'MD02',
      'Jumlah item harus 1-50.',
      NULL, jsonb_build_object('count', jsonb_array_length(p_items))
    );
  END IF;

  v_from_code := CASE v_direction WHEN 'WAREHOUSE_TO_STORE' THEN 'WAREHOUSE' ELSE 'STORE' END;
  v_from_name := CASE v_direction WHEN 'WAREHOUSE_TO_STORE' THEN 'Gudang' ELSE 'Toko' END;
  SELECT id INTO v_from_id FROM public.stock_locations WHERE code = v_from_code;
  IF v_from_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfers', NULL, 'MD03',
      'Lokasi asal tidak ditemukan.', NULL,
      jsonb_build_object('location_code', v_from_code)
    );
  END IF;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_items)
  LOOP
    IF jsonb_typeof(v_item) <> 'object' THEN
      RETURN public.fn_stock_deny(
        v_action, 'stock_transfers', NULL, 'MD02',
        'Setiap item harus berupa objek.',
        NULL, jsonb_build_object('item', v_item)
      );
    END IF;

    v_product_id := public.fn_stock_parse_uuid(v_item->>'product_id');
    IF v_product_id IS NULL THEN
      RETURN public.fn_stock_deny(
        v_action, 'stock_transfers', NULL, 'MD02',
        'product_id wajib berupa UUID valid.',
        NULL, jsonb_build_object('product_id', v_item->>'product_id')
      );
    END IF;

    IF v_product_id = ANY (v_seen) THEN
      RETURN public.fn_stock_deny(
        v_action, 'stock_transfers', NULL, 'MD02',
        'Produk yang sama tidak boleh muncul lebih dari satu kali.',
        NULL, jsonb_build_object('product_id', v_product_id)
      );
    END IF;
    v_seen := v_seen || v_product_id;

    SELECT * INTO v_product FROM public.products WHERE id = v_product_id;
    IF NOT FOUND THEN
      RETURN public.fn_stock_deny(
        v_action, 'stock_transfers', NULL, 'MD03',
        'Produk tidak ditemukan.', NULL, jsonb_build_object('product_id', v_product_id)
      );
    END IF;

    SELECT * INTO v_unit FROM public.units WHERE id = v_product.base_unit_id;

    v_quantity_text := btrim(COALESCE(v_item->>'quantity', ''));
    IF v_quantity_text !~ '^[0-9]{1,15}(\.[0-9]{1,3})?$' THEN
      RETURN public.fn_stock_deny(
        v_action, 'stock_transfers', NULL, 'MD02',
        'Kuantitas harus lebih dari 0 dan maksimal tiga angka desimal.',
        NULL, jsonb_build_object('product_id', v_product_id, 'quantity', v_item->>'quantity')
      );
    END IF;
    v_quantity := public.fn_stock_parse_numeric(v_quantity_text);
    IF v_quantity IS NULL OR v_quantity <= 0 OR v_quantity <> round(v_quantity, 3) THEN
      RETURN public.fn_stock_deny(
        v_action, 'stock_transfers', NULL, 'MD02',
        'Kuantitas harus lebih dari 0 dan maksimal tiga angka desimal.',
        NULL, jsonb_build_object('product_id', v_product_id, 'quantity', v_item->>'quantity')
      );
    END IF;
    IF v_unit IS NOT NULL AND NOT v_unit.allow_fraction AND v_quantity <> trunc(v_quantity) THEN
      RETURN public.fn_stock_deny(
        v_action, 'stock_transfers', NULL, 'MD02',
        'Kuantitas pecahan tidak diizinkan untuk satuan dasar ini.',
        NULL, jsonb_build_object('product_id', v_product_id, 'quantity', v_quantity, 'unit_code', v_unit.code)
      );
    END IF;

    v_plan := public.fn_stock_fifo_plan_preview(v_product_id, v_from_id, v_quantity);

    IF v_plan->>'ok' = 'true' THEN
      v_items := v_items || jsonb_build_array(jsonb_build_object(
        'product_id', v_product_id,
        'product_name', v_product.name,
        'sku', v_product.sku,
        'quantity', v_quantity,
        'available', (v_plan #>> '{data,available}')::NUMERIC,
        'unit_code', v_unit.code,
        'unit_name', v_unit.name,
        'allocations', COALESCE(v_plan #> '{data,items}', '[]'::JSONB)
      ));
    ELSE
      v_items := v_items || jsonb_build_array(jsonb_build_object(
        'product_id', v_product_id,
        'product_name', v_product.name,
        'sku', v_product.sku,
        'quantity', v_quantity,
        'available', (v_plan #>> '{error,available}')::NUMERIC,
        'unit_code', v_unit.code,
        'unit_name', v_unit.name,
        'allocations', '[]'::JSONB,
        'error', jsonb_build_object(
          'code', 'STK02',
          'message', 'Stok di ' || v_from_name || ' tidak cukup. Tersedia '
            || public.fn_stock_format_quantity(COALESCE((v_plan #>> '{error,available}')::NUMERIC, 0))
            || ' ' || COALESCE(v_unit.code, '') || '.',
          'available', (v_plan #>> '{error,available}')::NUMERIC
        )
      ));
    END IF;
  END LOOP;

  SELECT jsonb_build_object(
    'direction', v_direction,
    'from_location_code', v_from_code,
    'to_location_code', CASE v_direction WHEN 'WAREHOUSE_TO_STORE' THEN 'STORE' ELSE 'WAREHOUSE' END,
    'items', v_items
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 13. RPC stock_transfer_create (ADMIN, atomik, idempoten).
--     Urutan parameter mengikuti prompt 5b: (p_direction, p_items, p_note,
--     p_request_id DEFAULT NULL, p_idempotency_key). Semua param setelah
--     p_note diberi DEFAULT NULL agar signature PostgreSQL terpenuhi.
--     Produk nonaktif BOLEH dipindah. Bila p_request_id diisi: permintaan harus
--     ada (MD03), PENDING (selain itu MD02 "Permintaan sudah diproses."),
--     arah wajib WAREHOUSE_TO_STORE; sesudah sukses menjadi APPROVED.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_transfer_create(
  p_direction TEXT,
  p_items JSONB,
  p_note TEXT DEFAULT NULL,
  p_request_id UUID DEFAULT NULL,
  p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_transfer_create';
  v_scope CONSTANT TEXT := 'stock_transfer_create';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID;
  v_direction TEXT := upper(btrim(COALESCE(p_direction, '')));
  v_note TEXT := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_from_code TEXT;
  v_to_code TEXT;
  v_from_name TEXT;
  v_from_id UUID;
  v_to_id UUID;
  v_count INTEGER;
  v_item JSONB;
  v_normalized JSONB := '[]'::JSONB;
  v_product_id UUID;
  v_product public.products%ROWTYPE;
  v_unit public.units%ROWTYPE;
  v_quantity_text TEXT;
  v_quantity NUMERIC(18,3);
  v_plan JSONB;
  v_req_status TEXT;
  v_doc_number TEXT;
  v_transfer_id UUID;
  v_transfer_item_id UUID;
  v_alloc JSONB;
  v_move JSONB;
  v_items_out JSONB := '[]'::JSONB;
  v_allocs_out JSONB;
  v_result JSONB;
  v_updated INTEGER;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_transfers', p_request_id::TEXT, 'ADMIN',
    jsonb_build_object('direction', p_direction, 'request_id', p_request_id, 'note', p_note)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF v_direction NOT IN ('WAREHOUSE_TO_STORE', 'STORE_TO_WAREHOUSE') THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfers', p_request_id::TEXT, 'MD02',
      'Arah harus WAREHOUSE_TO_STORE atau STORE_TO_WAREHOUSE.',
      NULL, jsonb_build_object('direction', p_direction)
    );
  END IF;

  IF v_note IS NOT NULL AND length(v_note) > 500 THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfers', p_request_id::TEXT, 'MD02',
      'Catatan maksimal 500 karakter.',
      NULL, jsonb_build_object('note_length', length(v_note))
    );
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfers', p_request_id::TEXT, 'MD02',
      'p_items harus berupa array.',
      NULL, jsonb_build_object('items_type', jsonb_typeof(p_items))
    );
  END IF;

  v_count := jsonb_array_length(p_items);
  IF v_count < 1 OR v_count > 50 THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfers', p_request_id::TEXT, 'MD02',
      'Jumlah item harus 1-50.',
      NULL, jsonb_build_object('count', v_count)
    );
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfers', p_request_id::TEXT, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_request_hash := md5(jsonb_build_object(
    'direction', v_direction, 'items', p_items, 'note', v_note, 'request_id', p_request_id
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  v_actor := auth.uid();
  v_from_code := CASE v_direction WHEN 'WAREHOUSE_TO_STORE' THEN 'WAREHOUSE' ELSE 'STORE' END;
  v_to_code := CASE v_direction WHEN 'WAREHOUSE_TO_STORE' THEN 'STORE' ELSE 'WAREHOUSE' END;
  v_from_name := CASE v_direction WHEN 'WAREHOUSE_TO_STORE' THEN 'Gudang' ELSE 'Toko' END;

  SELECT id INTO v_from_id FROM public.stock_locations WHERE code = v_from_code;
  SELECT id INTO v_to_id FROM public.stock_locations WHERE code = v_to_code;
  IF v_from_id IS NULL OR v_to_id IS NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'stock_transfers', p_request_id::TEXT, 'MD03',
      'Lokasi asal atau tujuan tidak ditemukan.',
      NULL, jsonb_build_object('from_location_code', v_from_code, 'to_location_code', v_to_code)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF p_request_id IS NOT NULL THEN
    SELECT status INTO v_req_status FROM public.stock_transfer_requests WHERE id = p_request_id;
    IF NOT FOUND THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfers', p_request_id::TEXT, 'MD03',
        'Permintaan tidak ditemukan.',
        NULL, jsonb_build_object('request_id', p_request_id)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
    IF v_req_status <> 'PENDING' THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfers', p_request_id::TEXT, 'MD02',
        'Permintaan sudah diproses.',
        NULL, jsonb_build_object('request_id', p_request_id, 'status', v_req_status)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
    IF v_direction <> 'WAREHOUSE_TO_STORE' THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfers', p_request_id::TEXT, 'MD02',
        'Pemindahan terkait permintaan wajib arah WAREHOUSE_TO_STORE.',
        NULL, jsonb_build_object('request_id', p_request_id, 'direction', v_direction)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
  END IF;

  -- Fase validasi: seluruh baris divalidasi sebelum satu baris pun ditulis.
  -- Rencana FIFO (dengan kunci) diambil di sini supaya kekurangan stok
  -- terdeteksi sebelum dokumen dibuat; panggilan ulang di fase tulis
  -- memakai kunci yang sama dalam transaksi yang sama.
  FOR v_item IN SELECT value FROM jsonb_array_elements(p_items)
  LOOP
    IF jsonb_typeof(v_item) <> 'object' THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfers', p_request_id::TEXT, 'MD02',
        'Setiap item harus berupa objek.',
        NULL, jsonb_build_object('item', v_item)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    v_product_id := public.fn_stock_parse_uuid(v_item->>'product_id');
    IF v_product_id IS NULL THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfers', p_request_id::TEXT, 'MD02',
        'product_id wajib berupa UUID valid.',
        NULL, jsonb_build_object('product_id', v_item->>'product_id')
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    IF EXISTS (
      SELECT 1 FROM jsonb_array_elements(v_normalized) e
      WHERE e->>'product_id' = v_product_id::TEXT
    ) THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfers', p_request_id::TEXT, 'MD02',
        'Produk yang sama tidak boleh muncul lebih dari satu kali.',
        NULL, jsonb_build_object('product_id', v_product_id)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    SELECT * INTO v_product FROM public.products WHERE id = v_product_id;
    IF NOT FOUND THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfers', p_request_id::TEXT, 'MD03',
        'Produk tidak ditemukan.', NULL, jsonb_build_object('product_id', v_product_id)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    SELECT * INTO v_unit FROM public.units WHERE id = v_product.base_unit_id;
    IF NOT FOUND THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfers', p_request_id::TEXT, 'MD03',
        'Satuan dasar produk tidak ditemukan.',
        NULL, jsonb_build_object('product_id', v_product_id)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    v_quantity_text := btrim(COALESCE(v_item->>'quantity', ''));
    IF v_quantity_text !~ '^[0-9]{1,15}(\.[0-9]{1,3})?$' THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfers', p_request_id::TEXT, 'MD02',
        'Kuantitas harus lebih dari 0 dan maksimal tiga angka desimal.',
        NULL, jsonb_build_object('product_id', v_product_id, 'quantity', v_item->>'quantity')
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
    v_quantity := public.fn_stock_parse_numeric(v_quantity_text);
    IF v_quantity IS NULL OR v_quantity <= 0 OR v_quantity <> round(v_quantity, 3) THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfers', p_request_id::TEXT, 'MD02',
        'Kuantitas harus lebih dari 0 dan maksimal tiga angka desimal.',
        NULL, jsonb_build_object('product_id', v_product_id, 'quantity', v_item->>'quantity')
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
    IF NOT v_unit.allow_fraction AND v_quantity <> trunc(v_quantity) THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfers', p_request_id::TEXT, 'MD02',
        'Kuantitas pecahan tidak diizinkan untuk satuan dasar ini.',
        NULL, jsonb_build_object('product_id', v_product_id, 'quantity', v_quantity, 'unit_code', v_unit.code)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    v_plan := public.fn_stock_fifo_plan(v_product_id, v_from_id, v_quantity);
    IF v_plan->>'ok' IS DISTINCT FROM 'true' THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfers', p_request_id::TEXT, 'STK02',
        'Stok di ' || v_from_name || ' tidak cukup. Tersedia '
          || public.fn_stock_format_quantity(COALESCE((v_plan #>> '{error,available}')::NUMERIC, 0))
          || ' ' || COALESCE(v_unit.code, '') || '.',
        NULL,
        jsonb_build_object(
          'product_id', v_product_id,
          'requested', v_quantity,
          'available', (v_plan #>> '{error,available}')::NUMERIC,
          'location_code', v_from_code
        )
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    v_normalized := v_normalized || jsonb_build_array(jsonb_build_object(
      'product_id', v_product_id,
      'quantity', v_quantity
    ));
  END LOOP;

  -- Fase tulis: atomik dalam satu transaksi.
  v_doc_number := public.fn_stock_next_doc_number('TRF');

  INSERT INTO public.stock_transfers (
    doc_number, direction, from_location_id, to_location_id, request_id, note, created_by
  ) VALUES (
    v_doc_number, v_direction, v_from_id, v_to_id, p_request_id, v_note, v_actor
  ) RETURNING id INTO v_transfer_id;

  FOR v_item IN SELECT value FROM jsonb_array_elements(v_normalized)
  LOOP
    v_product_id := (v_item->>'product_id')::UUID;
    v_quantity := (v_item->>'quantity')::NUMERIC;

    INSERT INTO public.stock_transfer_items (transfer_id, product_id, quantity)
    VALUES (v_transfer_id, v_product_id, v_quantity)
    RETURNING id INTO v_transfer_item_id;

    v_plan := public.fn_stock_fifo_plan(v_product_id, v_from_id, v_quantity);
    IF v_plan->>'ok' IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'Alokasi FIFO gagal di tengah pemindahan: %', v_plan::TEXT
        USING ERRCODE = '22000';
    END IF;

    v_allocs_out := '[]'::JSONB;
    FOR v_alloc IN SELECT value FROM jsonb_array_elements(v_plan #> '{data,items}')
    LOOP
      INSERT INTO public.stock_transfer_allocations (transfer_item_id, batch_id, quantity, unit_cost)
      VALUES (
        v_transfer_item_id,
        (v_alloc->>'batch_id')::UUID,
        (v_alloc->>'quantity')::NUMERIC,
        (v_alloc->>'unit_cost')::BIGINT
      );

      v_move := public.fn_stock_apply_movement(
        (v_alloc->>'batch_id')::UUID, v_from_id, 'TRANSFER_OUT',
        -(v_alloc->>'quantity')::NUMERIC,
        'STOCK_TRANSFER', v_transfer_id::TEXT, v_note
      );
      IF v_move->>'ok' IS DISTINCT FROM 'true' THEN
        RAISE EXCEPTION 'Gagal TRANSFER_OUT: %', v_move::TEXT USING ERRCODE = '22000';
      END IF;

      v_move := public.fn_stock_apply_movement(
        (v_alloc->>'batch_id')::UUID, v_to_id, 'TRANSFER_IN',
        (v_alloc->>'quantity')::NUMERIC,
        'STOCK_TRANSFER', v_transfer_id::TEXT, v_note
      );
      IF v_move->>'ok' IS DISTINCT FROM 'true' THEN
        RAISE EXCEPTION 'Gagal TRANSFER_IN: %', v_move::TEXT USING ERRCODE = '22000';
      END IF;

      v_allocs_out := v_allocs_out || jsonb_build_array(jsonb_build_object(
        'batch_id', (v_alloc->>'batch_id')::UUID,
        'batch_code', v_alloc->>'batch_code',
        'quantity', (v_alloc->>'quantity')::NUMERIC,
        'unit_cost', (v_alloc->>'unit_cost')::BIGINT,
        'received_at', (v_alloc->>'received_at')::TIMESTAMPTZ
      ));
    END LOOP;

    v_items_out := v_items_out || jsonb_build_array(jsonb_build_object(
      'transfer_item_id', v_transfer_item_id,
      'product_id', v_product_id,
      'quantity', v_quantity,
      'allocations', v_allocs_out
    ));
  END LOOP;

  IF p_request_id IS NOT NULL THEN
    UPDATE public.stock_transfer_requests
    SET status = 'APPROVED', decided_by = v_actor, decided_at = now(), transfer_id = v_transfer_id
    WHERE id = p_request_id AND status = 'PENDING';
    GET DIAGNOSTICS v_updated = ROW_COUNT;
    IF v_updated <> 1 THEN
      RAISE EXCEPTION 'Permintaan sudah diproses saat pemindahan dibuat.'
        USING ERRCODE = '22000';
    END IF;
  END IF;

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'transfer_id', v_transfer_id,
    'doc_number', v_doc_number,
    'direction', v_direction,
    'from_location_code', v_from_code,
    'to_location_code', v_to_code,
    'request_id', p_request_id,
    'note', v_note,
    'items', v_items_out,
    'item_count', v_count,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.fn_stock_audit_write(
    v_action, 'stock_transfers', v_transfer_id::TEXT, 'SUCCESS',
    NULL,
    jsonb_build_object(
      'doc_number', v_doc_number,
      'direction', v_direction,
      'request_id', p_request_id,
      'item_count', v_count,
      'items', v_items_out
    ),
    v_note
  );

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 14. RPC stock_transfer_list (OWNER/ADMIN, terbaru dulu).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_transfer_list(
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_transfer_list';
  v_denial JSONB;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_transfers', NULL, 'MANAGER',
    jsonb_build_object('limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfers', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  WITH page AS (
    SELECT s.id, s.doc_number, s.direction, s.created_at, s.created_by, s.request_id
    FROM public.stock_transfers s
    ORDER BY s.created_at DESC, s.id DESC
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'transfer_id', p.id,
        'doc_number', p.doc_number,
        'direction', p.direction,
        'created_at', p.created_at,
        'item_count', (SELECT count(*) FROM public.stock_transfer_items ti WHERE ti.transfer_id = p.id),
        'created_by', p.created_by,
        'created_by_name', pr.full_name,
        'request_id', p.request_id,
        'request_number', rq.request_number
      ) ORDER BY p.created_at DESC, p.id DESC)
      FROM page p
      LEFT JOIN public.profiles pr ON pr.user_id = p.created_by
      LEFT JOIN public.stock_transfer_requests rq ON rq.id = p.request_id
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM public.stock_transfers),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 15. RPC stock_transfer_get (OWNER/ADMIN).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_transfer_get(
  p_transfer_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_transfer_get';
  v_denial JSONB;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_transfers', p_transfer_id::TEXT, 'MANAGER',
    jsonb_build_object('transfer_id', p_transfer_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_transfer_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfers', NULL, 'MD02',
      'transfer_id wajib diisi.', NULL, jsonb_build_object('transfer_id', p_transfer_id)
    );
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.stock_transfers WHERE id = p_transfer_id) THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfers', p_transfer_id::TEXT, 'MD03',
      'Pemindahan tidak ditemukan.', NULL, jsonb_build_object('transfer_id', p_transfer_id)
    );
  END IF;

  SELECT jsonb_build_object(
    'transfer_id', s.id,
    'doc_number', s.doc_number,
    'direction', s.direction,
    'from_location_id', s.from_location_id,
    'from_location_code', fl.code,
    'from_location_name', fl.name,
    'to_location_id', s.to_location_id,
    'to_location_code', tl.code,
    'to_location_name', tl.name,
    'request_id', s.request_id,
    'request_number', rq.request_number,
    'note', s.note,
    'created_at', s.created_at,
    'created_by', s.created_by,
    'created_by_name', pr.full_name,
    'items', COALESCE((
      SELECT jsonb_agg(item ORDER BY item->>'product_id')
      FROM (
        SELECT jsonb_build_object(
          'transfer_item_id', ti.id,
          'product_id', ti.product_id,
          'product_name', prod.name,
          'sku', prod.sku,
          'quantity', ti.quantity,
          'allocations', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
              'allocation_id', a.id,
              'batch_id', a.batch_id,
              'batch_code', b.batch_code,
              'quantity', a.quantity,
              'unit_cost', a.unit_cost,
              'received_at', b.received_at,
              'expires_at', b.expires_at
            ) ORDER BY b.received_at, b.id)
            FROM public.stock_transfer_allocations a
            JOIN public.inventory_batches b ON b.id = a.batch_id
            WHERE a.transfer_item_id = ti.id
          ), '[]'::JSONB)
        ) AS item
        FROM public.stock_transfer_items ti
        JOIN public.products prod ON prod.id = ti.product_id
        WHERE ti.transfer_id = s.id
      ) x
    ), '[]'::JSONB)
  ) INTO v_data
  FROM public.stock_transfers s
  JOIN public.stock_locations fl ON fl.id = s.from_location_id
  JOIN public.stock_locations tl ON tl.id = s.to_location_id
  LEFT JOIN public.profiles pr ON pr.user_id = s.created_by
  LEFT JOIN public.stock_transfer_requests rq ON rq.id = s.request_id
  WHERE s.id = p_transfer_id;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 16. ACL fungsi.
--     Fungsi internal TIDAK diberi GRANT ke role klien (hanya dipanggil dari
--     RPC SECURITY DEFINER). Empat RPC publik diberi GRANT EXECUTE kepada
--     authenticated; peran ditegakkan di dalam RPC lewat fn_stock_authorize.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_stock_transfers_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_transfer_items_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_transfer_allocations_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_transfer_request_items_append_only()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_transfer_requests_guard()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_next_doc_number(TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_fifo_plan_preview(UUID, UUID, NUMERIC)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_format_quantity(NUMERIC)
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.stock_transfer_preview(TEXT, JSONB)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_transfer_preview(TEXT, JSONB) TO authenticated;

REVOKE ALL ON FUNCTION public.stock_transfer_create(TEXT, JSONB, TEXT, UUID, UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_transfer_create(TEXT, JSONB, TEXT, UUID, UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.stock_transfer_list(INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_transfer_list(INTEGER, INTEGER) TO authenticated;

REVOKE ALL ON FUNCTION public.stock_transfer_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_transfer_get(UUID) TO authenticated;