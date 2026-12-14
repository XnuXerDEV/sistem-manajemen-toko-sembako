-- ============================================================================
-- 20261215100000_stock_transfers.sql
-- Tahap 5b: pemindahan stok Gudang ↔ Toko (database + RPC, tanpa UI).
-- Migration ini mengasumsikan migration 5a sudah diterapkan (tabel stock_locations,
-- inventory_batches, stock_movements, dll. sudah ada). Barisan awal: tabel, trigger,
-- dan RLS. RPC functions akan ditambahkan dalam file terpisah jika perlu.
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
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()),

  CONSTRAINT chk_request_status_consistency
    CHECK (
      (status = 'PENDING'    AND decided_by IS NULL AND decided_at IS NULL AND decision_reason IS NULL AND transfer_id IS NULL)
      OR (status = 'APPROVED' AND decided_by IS NOT NULL AND transfer_id IS NOT NULL)
      OR (status = 'REJECTED' AND decision_reason IS NOT NULL AND transfer_id IS NULL)
    );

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
  created_by UUID NOT NULL REFERENCES public.profiles(user_id)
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
-- 7. Trigger append-only: UPDATE/DELETE DITOLAK pada tabel pemindahan dan alokasi.
--    Hanya stock_transfer_requests boleh berubah (PENDING→APPROVED/REJECTED)
--    sekali saja lewat RPC; status final tidak bisa diubah lagi.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_stock_transfers_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'stock_transfers bersifat append-only: UPDATE tidak diizinkan'
    USING ERRCODE = '42501';
END;
CREATE TRIGGER trg_stock_transfers_append_only
  BEFORE UPDATE ON public.stock_transfers
  FOR EACH ROW EXECUTE FUNCTION public.fn_stock_transfers_append_only();

CREATE OR REPLACE FUNCTION public.fn_stock_transfer_items_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'stock_transfer_items bersifat append-only: UPDATE tidak diizinkan'
    USING ERRCODE = '42501';
END;
CREATE TRIGGER trg_stock_transfer_items_append_only
  BEFORE UPDATE ON public.stock_transfer_items
  FOR EACH ROW EXECUTE FUNCTION public.fn_stock_transfer_items_append_only();

CREATE OR REPLACE FUNCTION public.fn_stock_transfer_allocations_append_only()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'stock_transfer_allocations bersifat append-only: UPDATE tidak diizinkan'
    USING ERRCODE = '42501';
END;
CREATE TRIGGER trg_stock_transfer_allocations_append_only
  BEFORE UPDATE ON public.stock_transfer_allocations
  FOR EACH ROW EXECUTE FUNCTION public.fn_stock_transfer_allocations_append_only();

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

CREATE POLICY stock_document_counters_select_owner_admin ON public.stock_document_counters
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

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
  public.stock_document_counters, public.stock_transfers,
  public.stock_transfer_items, public.stock_transfer_allocations,
  public.stock_transfer_requests, public.stock_transfer_request_items
TO authenticated;