-- ============================================================================
-- 20261214100000_stock_foundation.sql
-- Tahap 5a: fondasi persediaan (database + RPC, tanpa UI).
--
-- Isi:
--   1. stock_locations (seed WAREHOUSE/Gudang dan STORE/Toko).
--   2. inventory_batches + nomor batch B-xxxx minimal empat digit.
--   3. inventory_batch_balances (saldo per batch per lokasi, tidak negatif).
--   4. stock_movements (append-only, delta tidak nol, balance_after).
--   5. Fungsi internal FIFO dan satu-satunya jalur perubahan saldo.
--   6. RPC stok awal, status batch, ringkasan, daftar batch, dan kartu stok.
--
-- Kode hasil domain:
--   STK02 : saldo batch tidak mencukupi (data error memuat jumlah tersedia)
--   MD02  : argumen/keadaan data tidak valid
--   MD03  : produk/batch/lokasi tidak ditemukan
--   AUTH1 : tidak terautentikasi atau profil tidak aktif
--   AUTH2 : role tidak diizinkan
--   IDE01 : idempotency key dipakai dengan payload berbeda
--
-- Uang dalam Rupiah BIGINT. Kuantitas NUMERIC(18,3). Semua perubahan saldo
-- wajib melalui fn_stock_apply_movement dan selalu menulis stock_movements
-- pada transaksi yang sama. Tidak ada perubahan tabel/RLS master data.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Lokasi stok
-- ---------------------------------------------------------------------------
CREATE TABLE public.stock_locations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  code TEXT NOT NULL UNIQUE CHECK (length(btrim(code)) > 0),
  name TEXT NOT NULL CHECK (length(btrim(name)) > 0),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

INSERT INTO public.stock_locations (code, name, is_active)
VALUES
  ('WAREHOUSE', 'Gudang', true),
  ('STORE', 'Toko', true)
ON CONFLICT (code) DO UPDATE
  SET name = EXCLUDED.name,
      is_active = EXCLUDED.is_active,
      updated_at = now();

-- ---------------------------------------------------------------------------
-- 2. Batch inventori
-- ---------------------------------------------------------------------------
CREATE SEQUENCE public.inventory_batch_code_seq AS BIGINT START WITH 1 INCREMENT BY 1 NO CYCLE;
REVOKE ALL ON SEQUENCE public.inventory_batch_code_seq
  FROM PUBLIC, anon, authenticated, service_role;

CREATE TABLE public.inventory_batches (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  batch_code TEXT NOT NULL UNIQUE CHECK (batch_code ~ '^B-[0-9]{4,}$'),
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  source TEXT NOT NULL CHECK (source IN ('OPENING', 'PURCHASE', 'RETURN', 'TRANSFER', 'ADJUSTMENT')),
  source_ref TEXT,
  unit_cost BIGINT NOT NULL CHECK (unit_cost >= 0),
  quantity_received NUMERIC(18,3) NOT NULL CHECK (quantity_received > 0),
  received_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at DATE,
  status TEXT NOT NULL DEFAULT 'AVAILABLE'
    CHECK (status IN ('AVAILABLE', 'QUARANTINE', 'DAMAGED', 'EXPIRED')),
  notes TEXT CHECK (notes IS NULL OR length(notes) <= 500),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  updated_by UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT
);

CREATE INDEX idx_inventory_batches_product_fifo
  ON public.inventory_batches (product_id, received_at, id);
CREATE INDEX idx_inventory_batches_status_expiry
  ON public.inventory_batches (status, expires_at);

-- ---------------------------------------------------------------------------
-- 3. Saldo batch per lokasi
-- ---------------------------------------------------------------------------
CREATE TABLE public.inventory_batch_balances (
  batch_id UUID NOT NULL REFERENCES public.inventory_batches(id) ON DELETE RESTRICT,
  location_id UUID NOT NULL REFERENCES public.stock_locations(id) ON DELETE RESTRICT,
  quantity NUMERIC(18,3) NOT NULL DEFAULT 0 CHECK (quantity >= 0),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (batch_id, location_id)
);

CREATE INDEX idx_inventory_batch_balances_location
  ON public.inventory_batch_balances (location_id);

-- ---------------------------------------------------------------------------
-- 4. Pergerakan stok (append-only)
-- ---------------------------------------------------------------------------
CREATE TABLE public.stock_movements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  movement_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  batch_id UUID NOT NULL REFERENCES public.inventory_batches(id) ON DELETE RESTRICT,
  location_id UUID NOT NULL REFERENCES public.stock_locations(id) ON DELETE RESTRICT,
  movement_type TEXT NOT NULL CHECK (movement_type IN (
    'OPENING', 'PURCHASE', 'SALE', 'RETURN_IN', 'RETURN_OUT',
    'TRANSFER_IN', 'TRANSFER_OUT', 'ADJUSTMENT_IN', 'ADJUSTMENT_OUT', 'DAMAGE'
  )),
  quantity_delta NUMERIC(18,3) NOT NULL CHECK (quantity_delta <> 0),
  balance_after NUMERIC(18,3) NOT NULL CHECK (balance_after >= 0),
  reference_type TEXT,
  reference_id TEXT,
  reason TEXT CHECK (reason IS NULL OR length(reason) <= 500),
  actor_user_id UUID NOT NULL REFERENCES public.profiles(user_id) ON DELETE RESTRICT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_stock_movements_product_time
  ON public.stock_movements (product_id, movement_at DESC, id DESC);
CREATE INDEX idx_stock_movements_batch_time
  ON public.stock_movements (batch_id, movement_at DESC, id DESC);
CREATE INDEX idx_stock_movements_location_time
  ON public.stock_movements (location_id, movement_at DESC, id DESC);
CREATE INDEX idx_stock_movements_reference
  ON public.stock_movements (reference_type, reference_id)
  WHERE reference_type IS NOT NULL;

-- ---------------------------------------------------------------------------
-- 5. Trigger penjaga
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_stock_batch_code_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    NEW.batch_code := 'B-' || lpad(nextval('public.inventory_batch_code_seq'::regclass)::TEXT, 4, '0');
    RETURN NEW;
  END IF;

  IF NEW.batch_code IS DISTINCT FROM OLD.batch_code THEN
    RAISE EXCEPTION 'Kode batch tidak dapat diubah' USING ERRCODE = '23514';
  END IF;
  IF NEW.product_id IS DISTINCT FROM OLD.product_id
     OR NEW.quantity_received IS DISTINCT FROM OLD.quantity_received
     OR NEW.unit_cost IS DISTINCT FROM OLD.unit_cost
     OR NEW.received_at IS DISTINCT FROM OLD.received_at THEN
    RAISE EXCEPTION 'Produk, jumlah diterima, HPP, dan tanggal diterima batch tidak dapat diubah'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_inventory_batches_guard
  BEFORE INSERT OR UPDATE ON public.inventory_batches
  FOR EACH ROW EXECUTE FUNCTION public.fn_stock_batch_code_guard();

CREATE OR REPLACE FUNCTION public.fn_stock_balance_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Saldo batch tidak boleh dihapus' USING ERRCODE = '42501';
  END IF;

  IF current_setting('app.stock_apply', true) IS DISTINCT FROM 'on' THEN
    RAISE EXCEPTION 'Saldo batch hanya boleh diubah lewat fn_stock_apply_movement'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.quantity IS NULL OR NEW.quantity < 0 THEN
    RAISE EXCEPTION 'Saldo batch tidak boleh negatif' USING ERRCODE = '23514';
  END IF;

  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_inventory_batch_balances_guard
  BEFORE INSERT OR UPDATE OR DELETE ON public.inventory_batch_balances
  FOR EACH ROW EXECUTE FUNCTION public.fn_stock_balance_guard();

CREATE OR REPLACE FUNCTION public.fn_stock_movements_immutable()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'stock_movements bersifat append-only: % tidak diizinkan', TG_OP
    USING ERRCODE = '42501';
END;
$$;

CREATE TRIGGER trg_stock_movements_append_only
  BEFORE UPDATE OR DELETE ON public.stock_movements
  FOR EACH ROW EXECUTE FUNCTION public.fn_stock_movements_immutable();
CREATE TRIGGER trg_stock_movements_no_truncate
  BEFORE TRUNCATE ON public.stock_movements
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_stock_movements_immutable();

-- ---------------------------------------------------------------------------
-- 6. Helper otorisasi, audit, dan parsing
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_stock_audit_write(
  p_action TEXT,
  p_entity_type TEXT,
  p_entity_id TEXT,
  p_outcome TEXT,
  p_old_values JSONB DEFAULT NULL,
  p_new_values JSONB DEFAULT NULL,
  p_reason TEXT DEFAULT NULL,
  p_metadata JSONB DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  PERFORM public.fn_master_data_audit_write(
    p_action, p_entity_type, p_entity_id, p_outcome,
    p_old_values, p_new_values, p_reason, p_metadata
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_stock_deny(
  p_action TEXT,
  p_entity_type TEXT,
  p_entity_id TEXT,
  p_code TEXT,
  p_message TEXT,
  p_old_values JSONB DEFAULT NULL,
  p_attempt JSONB DEFAULT NULL,
  p_reason TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  PERFORM public.fn_stock_audit_write(
    p_action, p_entity_type, p_entity_id, 'DENIED',
    p_old_values, COALESCE(p_attempt, '{}'::JSONB),
    COALESCE(p_reason, p_message),
    jsonb_build_object('error_code', p_code)
  );
  RETURN public.fn_foundation_result_deny(
    p_code, p_message, COALESCE(p_attempt, '{}'::JSONB)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_stock_authorize(
  p_action TEXT,
  p_entity_type TEXT,
  p_entity_id TEXT,
  p_required_role TEXT,
  p_attempt JSONB DEFAULT NULL,
  p_reason TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID := auth.uid();
  v_role TEXT;
BEGIN
  IF v_actor IS NULL THEN
    RETURN public.fn_stock_deny(
      p_action, p_entity_type, p_entity_id, 'AUTH1',
      'Membutuhkan pengguna terautentikasi.',
      NULL, p_attempt, p_reason
    );
  END IF;

  SELECT role_code INTO v_role
  FROM public.profiles
  WHERE user_id = v_actor AND is_active = true;

  IF v_role IS NULL THEN
    RETURN public.fn_stock_deny(
      p_action, p_entity_type, p_entity_id, 'AUTH1',
      'Profil tidak aktif atau tidak ditemukan.',
      NULL, p_attempt, p_reason
    );
  END IF;

  IF (p_required_role = 'ADMIN' AND v_role <> 'ADMIN')
     OR (p_required_role = 'MANAGER' AND v_role NOT IN ('OWNER', 'ADMIN')) THEN
    RETURN public.fn_stock_deny(
      p_action, p_entity_type, p_entity_id, 'AUTH2',
      CASE p_required_role
        WHEN 'ADMIN' THEN 'Hanya ADMIN yang boleh mengubah persediaan.'
        ELSE 'Hanya OWNER atau ADMIN yang boleh membaca data persediaan ini.'
      END,
      NULL,
      COALESCE(p_attempt, '{}'::JSONB) || jsonb_build_object('attempted_role', v_role),
      p_reason
    );
  END IF;

  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_stock_parse_uuid(p_text TEXT)
RETURNS UUID
LANGUAGE plpgsql
IMMUTABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF p_text IS NULL OR length(btrim(p_text)) = 0 THEN
    RETURN NULL;
  END IF;
  RETURN btrim(p_text)::UUID;
EXCEPTION
  WHEN others THEN
    RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_stock_parse_numeric(p_text TEXT)
RETURNS NUMERIC
LANGUAGE plpgsql
IMMUTABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF p_text IS NULL OR length(btrim(p_text)) = 0 THEN
    RETURN NULL;
  END IF;
  RETURN btrim(p_text)::NUMERIC;
EXCEPTION
  WHEN others THEN
    RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_stock_parse_date(p_text TEXT)
RETURNS DATE
LANGUAGE plpgsql
IMMUTABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF p_text IS NULL OR length(btrim(p_text)) = 0 THEN
    RETURN NULL;
  END IF;
  RETURN btrim(p_text)::DATE;
EXCEPTION
  WHEN others THEN
    RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_stock_parse_timestamptz(p_text TEXT)
RETURNS TIMESTAMPTZ
LANGUAGE plpgsql
IMMUTABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF p_text IS NULL OR length(btrim(p_text)) = 0 THEN
    RETURN NULL;
  END IF;
  RETURN btrim(p_text)::TIMESTAMPTZ;
EXCEPTION
  WHEN others THEN
    RETURN NULL;
END;
$$;

-- ---------------------------------------------------------------------------
-- 7. Jalur tunggal perubahan saldo
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_stock_apply_movement(
  p_batch_id UUID,
  p_location_id UUID,
  p_movement_type TEXT,
  p_quantity_delta NUMERIC,
  p_reference_type TEXT DEFAULT NULL,
  p_reference_id TEXT DEFAULT NULL,
  p_reason TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch public.inventory_batches%ROWTYPE;
  v_type TEXT := upper(btrim(COALESCE(p_movement_type, '')));
  v_balance NUMERIC(18,3);
  v_new_balance NUMERIC(18,3);
  v_actor UUID;
  v_movement public.stock_movements%ROWTYPE;
BEGIN
  IF p_batch_id IS NULL OR p_location_id IS NULL
     OR p_quantity_delta IS NULL OR p_quantity_delta = 0 THEN
    RETURN public.fn_foundation_result_deny(
      'MD02', 'Batch, lokasi, dan delta bukan nol wajib valid.',
      jsonb_build_object('batch_id', p_batch_id, 'location_id', p_location_id, 'delta', p_quantity_delta)
    );
  END IF;

  IF p_quantity_delta <> round(p_quantity_delta, 3) THEN
    RETURN public.fn_foundation_result_deny(
      'MD02', 'Delta kuantitas maksimal tiga angka desimal.',
      jsonb_build_object('delta', p_quantity_delta)
    );
  END IF;

  IF v_type NOT IN (
    'OPENING', 'PURCHASE', 'SALE', 'RETURN_IN', 'RETURN_OUT',
    'TRANSFER_IN', 'TRANSFER_OUT', 'ADJUSTMENT_IN', 'ADJUSTMENT_OUT', 'DAMAGE'
  ) THEN
    RETURN public.fn_foundation_result_deny(
      'MD02', 'Jenis pergerakan stok tidak valid.',
      jsonb_build_object('movement_type', p_movement_type)
    );
  END IF;

  SELECT * INTO v_batch FROM public.inventory_batches WHERE id = p_batch_id;
  IF NOT FOUND THEN
    RETURN public.fn_foundation_result_deny(
      'MD03', 'Batch tidak ditemukan.', jsonb_build_object('batch_id', p_batch_id)
    );
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.stock_locations WHERE id = p_location_id) THEN
    RETURN public.fn_foundation_result_deny(
      'MD03', 'Lokasi tidak ditemukan.', jsonb_build_object('location_id', p_location_id)
    );
  END IF;

  SELECT quantity INTO v_balance
  FROM public.inventory_batch_balances
  WHERE batch_id = p_batch_id AND location_id = p_location_id
  FOR UPDATE;
  IF NOT FOUND THEN
    v_balance := 0;
  END IF;

  v_new_balance := v_balance + p_quantity_delta;

  IF v_new_balance < 0 THEN
    RETURN public.fn_foundation_result_deny(
      'STK02', 'Saldo batch tidak mencukupi.',
      jsonb_build_object(
        'batch_id', p_batch_id,
        'location_id', p_location_id,
        'available', v_balance,
        'requested', abs(p_quantity_delta)
      )
    );
  END IF;

  v_actor := COALESCE(auth.uid(), v_batch.created_by);

  PERFORM set_config('app.stock_apply', 'on', true);

  IF v_balance = 0 AND NOT EXISTS (
    SELECT 1 FROM public.inventory_batch_balances
    WHERE batch_id = p_batch_id AND location_id = p_location_id
  ) THEN
    INSERT INTO public.inventory_batch_balances (batch_id, location_id, quantity)
    VALUES (p_batch_id, p_location_id, v_new_balance);
  ELSE
    UPDATE public.inventory_batch_balances
    SET quantity = v_new_balance
    WHERE batch_id = p_batch_id AND location_id = p_location_id;
  END IF;

  PERFORM set_config('app.stock_apply', 'off', true);

  INSERT INTO public.stock_movements (
    product_id, batch_id, location_id, movement_type, quantity_delta,
    balance_after, reference_type, reference_id, reason, actor_user_id
  ) VALUES (
    v_batch.product_id, p_batch_id, p_location_id, v_type, p_quantity_delta,
    v_new_balance, p_reference_type, p_reference_id, p_reason, v_actor
  ) RETURNING * INTO v_movement;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'movement_id', v_movement.id,
    'batch_id', p_batch_id,
    'location_id', p_location_id,
    'movement_type', v_type,
    'quantity_delta', p_quantity_delta,
    'balance_after', v_new_balance
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 8. Rencana FIFO internal
--    Urutan: received_at ASC lalu id. Tanggal kedaluwarsa tidak mengubah
--    urutan; batch kedaluwarsa/karantina/rusak tidak layak jual.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_stock_fifo_plan(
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
    FOR UPDATE OF b, bal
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
-- 9. RPC stok awal
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_opening_record(
  p_items JSONB,
  p_idempotency_key UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_opening_record';
  v_scope CONSTANT TEXT := 'stock_opening_record';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID;
  v_count INTEGER;
  v_item JSONB;
  v_normalized JSONB := '[]'::JSONB;
  v_product_id UUID;
  v_product public.products%ROWTYPE;
  v_unit public.units%ROWTYPE;
  v_location public.stock_locations%ROWTYPE;
  v_quantity_text TEXT;
  v_quantity NUMERIC(18,3);
  v_cost_text TEXT;
  v_cost BIGINT;
  v_received_at TIMESTAMPTZ;
  v_expires_at DATE;
  v_notes TEXT;
  v_batch public.inventory_batches%ROWTYPE;
  v_movement JSONB;
  v_results JSONB := '[]'::JSONB;
  v_total_value NUMERIC := 0;
  v_total_check NUMERIC := 0;
  v_line_value NUMERIC;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_movements', NULL, 'ADMIN',
    jsonb_build_object('idempotency_key', p_idempotency_key)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_movements', NULL, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
      'p_items harus berupa array.',
      NULL, jsonb_build_object('items_type', jsonb_typeof(p_items))
    );
  END IF;

  v_count := jsonb_array_length(p_items);
  IF v_count < 1 OR v_count > 100 THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
      'Jumlah baris stok awal harus 1-100.',
      NULL, jsonb_build_object('count', v_count)
    );
  END IF;

  v_request_hash := md5(p_items::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  v_actor := auth.uid();

  -- Fase validasi: seluruh baris divalidasi sebelum satu baris pun ditulis.
  FOR v_item IN SELECT value FROM jsonb_array_elements(p_items)
  LOOP
    IF jsonb_typeof(v_item) <> 'object' THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
        'Setiap baris stok awal harus berupa objek.',
        NULL, jsonb_build_object('item', v_item)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    v_product_id := public.fn_stock_parse_uuid(v_item->>'product_id');
    IF v_product_id IS NULL THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
        'product_id wajib berupa UUID valid.',
        NULL, jsonb_build_object('item', v_item)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    SELECT * INTO v_product FROM public.products WHERE id = v_product_id;
    IF NOT FOUND THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD03',
        'Produk tidak ditemukan.', NULL, jsonb_build_object('product_id', v_product_id)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
    IF NOT v_product.is_active THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
        'Produk tidak aktif.', NULL, jsonb_build_object('product_id', v_product_id)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    SELECT * INTO v_unit FROM public.units WHERE id = v_product.base_unit_id;
    IF NOT FOUND THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD03',
        'Satuan dasar produk tidak ditemukan.', NULL, jsonb_build_object('product_id', v_product_id)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    IF v_item ? 'location_id' THEN
      SELECT * INTO v_location FROM public.stock_locations
      WHERE id = public.fn_stock_parse_uuid(v_item->>'location_id');
    ELSE
      SELECT * INTO v_location FROM public.stock_locations
      WHERE code = upper(btrim(COALESCE(v_item->>'location_code', '')));
    END IF;

    IF NOT FOUND THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD03',
        'Lokasi tidak ditemukan.', NULL, jsonb_build_object('item', v_item)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
    IF NOT v_location.is_active THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
        'Lokasi tidak aktif.', NULL, jsonb_build_object('location_code', v_location.code)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    v_quantity_text := btrim(COALESCE(v_item->>'quantity', ''));
    IF v_quantity_text !~ '^[0-9]{1,15}(\.[0-9]{1,3})?$' THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
        'Kuantitas harus lebih dari 0 dan maksimal tiga angka desimal.',
        NULL, jsonb_build_object('quantity', v_item->>'quantity')
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
    v_quantity := public.fn_stock_parse_numeric(v_quantity_text);
    IF v_quantity IS NULL OR v_quantity <= 0 OR v_quantity <> round(v_quantity, 3) THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
        'Kuantitas harus lebih dari 0 dan maksimal tiga angka desimal.',
        NULL, jsonb_build_object('quantity', v_item->>'quantity')
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
    IF NOT v_unit.allow_fraction AND v_quantity <> trunc(v_quantity) THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
        'Kuantitas pecahan tidak diizinkan untuk satuan dasar ini.',
        NULL, jsonb_build_object('quantity', v_quantity, 'unit_code', v_unit.code)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
    IF v_quantity > 999999999999999.999 THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
        'Kuantitas melebihi batas NUMERIC(18,3).',
        NULL, jsonb_build_object('quantity', v_quantity)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    v_cost_text := btrim(COALESCE(v_item->>'unit_cost', ''));
    IF v_cost_text !~ '^[0-9]{1,18}$' THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
        'unit_cost wajib berupa bilangan bulat Rupiah >= 0.',
        NULL, jsonb_build_object('unit_cost', v_item->>'unit_cost')
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
    v_cost := v_cost_text::BIGINT;

    IF NULLIF(btrim(COALESCE(v_item->>'received_at', '')), '') IS NULL THEN
      v_received_at := now();
    ELSE
      v_received_at := public.fn_stock_parse_timestamptz(v_item->>'received_at');
      IF v_received_at IS NULL THEN
        v_denial := public.fn_stock_deny(
          v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
          'received_at tidak valid.',
          NULL, jsonb_build_object('received_at', v_item->>'received_at')
        );
        PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
        RETURN v_denial;
      END IF;
    END IF;

    IF NULLIF(btrim(COALESCE(v_item->>'expires_at', '')), '') IS NULL THEN
      v_expires_at := NULL;
    ELSE
      v_expires_at := public.fn_stock_parse_date(v_item->>'expires_at');
      IF v_expires_at IS NULL THEN
        v_denial := public.fn_stock_deny(
          v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
          'expires_at tidak valid.',
          NULL, jsonb_build_object('expires_at', v_item->>'expires_at')
        );
        PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
        RETURN v_denial;
      END IF;
      IF v_expires_at < (v_received_at AT TIME ZONE 'Asia/Jakarta')::DATE THEN
        v_denial := public.fn_stock_deny(
          v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
          'Tanggal kedaluwarsa tidak boleh sebelum tanggal diterima.',
          NULL, jsonb_build_object('received_at', v_received_at, 'expires_at', v_expires_at)
        );
        PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
        RETURN v_denial;
      END IF;
    END IF;

    v_notes := NULLIF(btrim(COALESCE(v_item->>'notes', '')), '');
    IF v_notes IS NOT NULL AND length(v_notes) > 500 THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
        'Catatan maksimal 500 karakter.',
        NULL, jsonb_build_object('notes_length', length(v_notes))
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    IF v_quantity * v_cost > 9223372036854775807 THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
        'Nilai batch melebihi batas BIGINT.',
        NULL, jsonb_build_object('quantity', v_quantity, 'unit_cost', v_cost)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    v_total_check := v_total_check + round(v_quantity * v_cost);
    IF v_total_check > 9223372036854775807 THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
        'Total nilai stok awal melebihi batas BIGINT.',
        NULL, jsonb_build_object('total_value', v_total_check)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    IF EXISTS (
      SELECT 1
      FROM jsonb_array_elements(v_normalized) existing
      WHERE existing->>'product_id' = v_product_id::TEXT
        AND existing->>'location_id' = v_location.id::TEXT
        AND (existing->>'received_at')::TIMESTAMPTZ = v_received_at
        AND COALESCE(existing->>'expires_at', '') = COALESCE(v_expires_at::TEXT, '')
    ) THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_movements', p_idempotency_key::TEXT, 'MD02',
        'Baris duplikat untuk produk, lokasi, tanggal diterima, dan kedaluwarsa yang sama.',
        NULL, jsonb_build_object('product_id', v_product_id, 'location_code', v_location.code)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    v_normalized := v_normalized || jsonb_build_array(jsonb_build_object(
      'product_id', v_product_id,
      'location_id', v_location.id,
      'location_code', v_location.code,
      'quantity', v_quantity,
      'unit_cost', v_cost,
      'received_at', v_received_at,
      'expires_at', v_expires_at,
      'notes', v_notes
    ));
  END LOOP;

  -- Fase tulis: atomik dalam satu transaksi.
  FOR v_item IN SELECT value FROM jsonb_array_elements(v_normalized)
  LOOP
    INSERT INTO public.inventory_batches (
      batch_code, product_id, source, source_ref, unit_cost, quantity_received,
      received_at, expires_at, status, notes, created_by, updated_by
    ) VALUES (
      '', (v_item->>'product_id')::UUID, 'OPENING', 'STOK-AWAL',
      (v_item->>'unit_cost')::BIGINT, (v_item->>'quantity')::NUMERIC,
      (v_item->>'received_at')::TIMESTAMPTZ, (v_item->>'expires_at')::DATE,
      'AVAILABLE', v_item->>'notes', v_actor, v_actor
    ) RETURNING * INTO v_batch;

    v_movement := public.fn_stock_apply_movement(
      v_batch.id,
      (v_item->>'location_id')::UUID,
      'OPENING',
      (v_item->>'quantity')::NUMERIC,
      'stock_opening_record',
      p_idempotency_key::TEXT,
      'Stok awal'
    );
    IF v_movement->>'ok' IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'Gagal mencatat pergerakan stok awal: %', v_movement::TEXT
        USING ERRCODE = 'STK02';
    END IF;

    v_line_value := round((v_item->>'quantity')::NUMERIC * (v_item->>'unit_cost')::BIGINT);
    v_total_value := v_total_value + v_line_value;

    v_results := v_results || jsonb_build_array(jsonb_build_object(
      'batch_id', v_batch.id,
      'batch_code', v_batch.batch_code,
      'product_id', v_batch.product_id,
      'location_id', (v_item->>'location_id')::UUID,
      'location_code', v_item->>'location_code',
      'quantity', (v_item->>'quantity')::NUMERIC,
      'unit_cost', v_batch.unit_cost,
      'value', v_line_value::BIGINT,
      'received_at', v_batch.received_at,
      'expires_at', v_batch.expires_at
    ));
  END LOOP;

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'batch_count', v_count,
    'total_value', v_total_value::BIGINT,
    'items', v_results,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.fn_stock_audit_write(
    v_action, 'inventory_batches', p_idempotency_key::TEXT, 'SUCCESS',
    NULL,
    jsonb_build_object(
      'idempotency_key', p_idempotency_key,
      'batch_count', v_count,
      'total_value', v_total_value::BIGINT,
      'items', v_results
    ),
    'Stok awal'
  );

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 10. RPC status batch
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_batch_set_status(
  p_batch_id UUID,
  p_status TEXT,
  p_reason TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_batch_set_status';
  v_denial JSONB;
  v_status TEXT := upper(btrim(COALESCE(p_status, '')));
  v_reason TEXT := NULLIF(btrim(COALESCE(p_reason, '')), '');
  v_batch public.inventory_batches%ROWTYPE;
  v_new public.inventory_batches%ROWTYPE;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'inventory_batches', p_batch_id::TEXT, 'ADMIN',
    jsonb_build_object('batch_id', p_batch_id, 'status', p_status),
    v_reason
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_batch_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'inventory_batches', NULL, 'MD02',
      'batch_id wajib diisi.', NULL, jsonb_build_object('batch_id', p_batch_id), v_reason
    );
  END IF;

  IF v_status NOT IN ('AVAILABLE', 'QUARANTINE', 'DAMAGED', 'EXPIRED') THEN
    RETURN public.fn_stock_deny(
      v_action, 'inventory_batches', p_batch_id::TEXT, 'MD02',
      'Status harus AVAILABLE, QUARANTINE, DAMAGED, atau EXPIRED.',
      NULL, jsonb_build_object('status', p_status), v_reason
    );
  END IF;

  IF v_reason IS NULL OR length(v_reason) < 3 THEN
    RETURN public.fn_stock_deny(
      v_action, 'inventory_batches', p_batch_id::TEXT, 'MD02',
      'Alasan wajib diisi minimal 3 karakter.',
      NULL, jsonb_build_object('reason', p_reason), p_reason
    );
  END IF;

  SELECT * INTO v_batch FROM public.inventory_batches WHERE id = p_batch_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'inventory_batches', p_batch_id::TEXT, 'MD03',
      'Batch tidak ditemukan.', NULL, jsonb_build_object('batch_id', p_batch_id), v_reason
    );
  END IF;

  IF v_batch.status = v_status THEN
    RETURN public.fn_stock_deny(
      v_action, 'inventory_batches', p_batch_id::TEXT, 'MD02',
      'Status batch sudah sama.', to_jsonb(v_batch),
      jsonb_build_object('status', v_status), v_reason
    );
  END IF;

  UPDATE public.inventory_batches
  SET status = v_status,
      updated_at = now(),
      updated_by = auth.uid()
  WHERE id = p_batch_id
  RETURNING * INTO v_new;

  PERFORM public.fn_stock_audit_write(
    v_action, 'inventory_batches', p_batch_id::TEXT, 'SUCCESS',
    to_jsonb(v_batch), to_jsonb(v_new), v_reason
  );

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'batch_id', v_new.id,
    'batch_code', v_new.batch_code,
    'status', v_new.status,
    'updated_at', v_new.updated_at
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 11. RPC ringkasan persediaan (semua peran; nilai/HPP hanya OWNER/ADMIN)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_summary_list(
  p_search TEXT DEFAULT NULL,
  p_filter TEXT DEFAULT 'ALL',
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_summary_list';
  v_denial JSONB;
  v_role TEXT := public.current_user_role();
  v_filter TEXT := upper(btrim(COALESCE(p_filter, '')));
  v_search TEXT := NULLIF(btrim(p_search), '');
  v_alias_search TEXT;
  v_today DATE := (now() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_expiry_limit DATE;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_movements', NULL, 'STAFF',
    jsonb_build_object('search', p_search, 'filter', p_filter, 'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF v_filter NOT IN ('ALL', 'LOW', 'EXPIRING', 'OUT') THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_movements', NULL, 'MD02',
      'Filter harus ALL, LOW, EXPIRING, atau OUT.',
      NULL, jsonb_build_object('filter', p_filter)
    );
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_movements', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  v_expiry_limit := v_today + 14;

  IF v_search IS NOT NULL THEN
    v_alias_search := regexp_replace(lower(v_search), '[[:space:]]+', ' ', 'g');
    v_alias_search := replace(replace(replace(v_alias_search, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_');
    v_search := replace(replace(replace(v_search, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_');
  END IF;

  WITH filtered AS (
    SELECT
      p.id AS product_id,
      p.sku,
      p.name,
      p.base_unit_id,
      u.code AS base_unit_code,
      u.name AS base_unit_name,
      p.min_stock,
      COALESCE(SUM(bal.quantity) FILTER (WHERE loc.code = 'WAREHOUSE'), 0) AS warehouse_qty,
      COALESCE(SUM(bal.quantity) FILTER (WHERE loc.code = 'STORE'), 0) AS store_qty,
      COALESCE(SUM(bal.quantity), 0) AS total_qty,
      COALESCE(SUM(bal.quantity * b.unit_cost), 0) AS inventory_value_num,
      MIN(b.expires_at) FILTER (
        WHERE b.status = 'AVAILABLE' AND bal.quantity > 0 AND b.expires_at >= v_today
      ) AS nearest_expiry,
      COALESCE(BOOL_OR(
        b.status = 'AVAILABLE' AND bal.quantity > 0
        AND b.expires_at BETWEEN v_today AND v_expiry_limit
      ), false) AS is_expiring
    FROM public.products p
    JOIN public.units u ON u.id = p.base_unit_id
    LEFT JOIN public.inventory_batches b ON b.product_id = p.id
    LEFT JOIN public.inventory_batch_balances bal ON bal.batch_id = b.id
    LEFT JOIN public.stock_locations loc ON loc.id = bal.location_id
    WHERE p.is_active
      AND (
        v_search IS NULL
        OR p.name ILIKE '%' || v_search || '%' ESCAPE E'\\'
        OR p.sku ILIKE '%' || v_search || '%' ESCAPE E'\\'
        OR EXISTS (
          SELECT 1 FROM public.product_aliases pa
          WHERE pa.product_id = p.id
            AND pa.is_active
            AND pa.alias_normalized LIKE '%' || v_alias_search || '%' ESCAPE E'\\'
        )
      )
    GROUP BY p.id, p.sku, p.name, p.base_unit_id, u.code, u.name, p.min_stock
  ),
  statused AS (
    SELECT f.*,
      (f.total_qty = 0) AS is_out,
      (f.total_qty > 0 AND f.total_qty <= f.min_stock) AS is_low
    FROM filtered f
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'product_id', s.product_id,
        'sku', s.sku,
        'name', s.name,
        'base_unit_id', s.base_unit_id,
        'base_unit_code', s.base_unit_code,
        'base_unit_name', s.base_unit_name,
        'min_stock', s.min_stock,
        'warehouse_qty', s.warehouse_qty,
        'store_qty', s.store_qty,
        'total_qty', s.total_qty,
        'inventory_value', CASE
          WHEN v_role IN ('OWNER', 'ADMIN') THEN round(s.inventory_value_num)::BIGINT
          ELSE NULL
        END,
        'is_low', s.is_low,
        'is_out', s.is_out,
        'has_expiring', s.is_expiring,
        'nearest_expiry', s.nearest_expiry,
        'status', CASE
          WHEN s.is_out THEN 'OUT'
          WHEN s.is_low THEN 'LOW'
          WHEN s.is_expiring THEN 'EXPIRING'
          ELSE 'OK'
        END
      ) ORDER BY s.sku, s.product_id)
      FROM (
        SELECT * FROM statused st
        WHERE v_filter = 'ALL'
           OR (v_filter = 'LOW' AND st.is_low)
           OR (v_filter = 'OUT' AND st.is_out)
           OR (v_filter = 'EXPIRING' AND st.is_expiring)
        ORDER BY st.sku, st.product_id
        LIMIT p_limit OFFSET p_offset
      ) s
    ), '[]'::JSONB),
    'total', (
      SELECT count(*) FROM statused st
      WHERE v_filter = 'ALL'
         OR (v_filter = 'LOW' AND st.is_low)
         OR (v_filter = 'OUT' AND st.is_out)
         OR (v_filter = 'EXPIRING' AND st.is_expiring)
    ),
    'counts', (
      SELECT jsonb_build_object(
        'all', count(*),
        'low', count(*) FILTER (WHERE st.is_low),
        'expiring', count(*) FILTER (WHERE st.is_expiring),
        'out', count(*) FILTER (WHERE st.is_out)
      )
      FROM statused st
    ),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 12. RPC daftar batch (OWNER/ADMIN)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_batch_list(
  p_product_id UUID,
  p_location TEXT DEFAULT 'ALL',
  p_status TEXT DEFAULT 'ALL',
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_batch_list';
  v_denial JSONB;
  v_location TEXT := upper(btrim(COALESCE(p_location, '')));
  v_status TEXT := upper(btrim(COALESCE(p_status, '')));
  v_today DATE := (now() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'inventory_batches', p_product_id::TEXT, 'MANAGER',
    jsonb_build_object('product_id', p_product_id, 'location', p_location,
      'status', p_status, 'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_product_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'inventory_batches', NULL, 'MD02',
      'product_id wajib diisi.', NULL, jsonb_build_object('product_id', p_product_id)
    );
  END IF;

  IF v_location NOT IN ('ALL', 'WAREHOUSE', 'STORE') THEN
    RETURN public.fn_stock_deny(
      v_action, 'inventory_batches', p_product_id::TEXT, 'MD02',
      'Lokasi harus ALL, WAREHOUSE, atau STORE.',
      NULL, jsonb_build_object('location', p_location)
    );
  END IF;

  IF v_status NOT IN ('ALL', 'AVAILABLE', 'QUARANTINE', 'DAMAGED', 'EXPIRED') THEN
    RETURN public.fn_stock_deny(
      v_action, 'inventory_batches', p_product_id::TEXT, 'MD02',
      'Status harus ALL, AVAILABLE, QUARANTINE, DAMAGED, atau EXPIRED.',
      NULL, jsonb_build_object('status', p_status)
    );
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'inventory_batches', p_product_id::TEXT, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.products WHERE id = p_product_id) THEN
    RETURN public.fn_stock_deny(
      v_action, 'inventory_batches', p_product_id::TEXT, 'MD03',
      'Produk tidak ditemukan.', NULL, jsonb_build_object('product_id', p_product_id)
    );
  END IF;

  WITH totals AS (
    SELECT
      b.id,
      b.batch_code,
      b.product_id,
      b.source,
      b.source_ref,
      b.unit_cost,
      b.quantity_received,
      b.received_at,
      b.expires_at,
      b.status,
      b.notes,
      b.created_at,
      COALESCE(SUM(bal.quantity) FILTER (WHERE loc.code = 'WAREHOUSE'), 0) AS warehouse_qty,
      COALESCE(SUM(bal.quantity) FILTER (WHERE loc.code = 'STORE'), 0) AS store_qty,
      COALESCE(SUM(bal.quantity), 0) AS total_qty
    FROM public.inventory_batches b
    LEFT JOIN public.inventory_batch_balances bal ON bal.batch_id = b.id
    LEFT JOIN public.stock_locations loc ON loc.id = bal.location_id
    WHERE b.product_id = p_product_id
    GROUP BY b.id
  ),
  sellable_rank AS (
    SELECT
      t.id,
      row_number() OVER (ORDER BY t.received_at, t.id) AS fifo_rank
    FROM totals t
    WHERE t.status = 'AVAILABLE'
      AND (t.expires_at IS NULL OR t.expires_at >= v_today)
      AND t.total_qty > 0
  ),
  filtered AS (
    SELECT t.*, sr.fifo_rank, (sr.fifo_rank IS NOT NULL) AS sellable
    FROM totals t
    LEFT JOIN sellable_rank sr ON sr.id = t.id
    WHERE (v_status = 'ALL' OR t.status = v_status)
      AND (
        v_location = 'ALL'
        OR (v_location = 'WAREHOUSE' AND t.warehouse_qty > 0)
        OR (v_location = 'STORE' AND t.store_qty > 0)
      )
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'batch_id', f.id,
        'batch_code', f.batch_code,
        'product_id', f.product_id,
        'source', f.source,
        'source_ref', f.source_ref,
        'unit_cost', f.unit_cost,
        'quantity_received', f.quantity_received,
        'received_at', f.received_at,
        'expires_at', f.expires_at,
        'status', f.status,
        'notes', f.notes,
        'warehouse_qty', f.warehouse_qty,
        'store_qty', f.store_qty,
        'total_qty', f.total_qty,
        'fifo_rank', f.fifo_rank,
        'sellable', f.sellable,
        'balances', jsonb_build_array(
          jsonb_build_object('location_code', 'WAREHOUSE', 'quantity', f.warehouse_qty),
          jsonb_build_object('location_code', 'STORE', 'quantity', f.store_qty)
        )
      ) ORDER BY f.received_at, f.id)
      FROM (
        SELECT * FROM filtered
        ORDER BY received_at, id
        LIMIT p_limit OFFSET p_offset
      ) f
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 13. RPC kartu stok (OWNER/ADMIN, waktu Asia/Jakarta)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_card_list(
  p_product_id UUID,
  p_batch_id UUID DEFAULT NULL,
  p_location TEXT DEFAULT 'ALL',
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_card_list';
  v_denial JSONB;
  v_location TEXT := upper(btrim(COALESCE(p_location, '')));
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_movements', p_product_id::TEXT, 'MANAGER',
    jsonb_build_object('product_id', p_product_id, 'batch_id', p_batch_id,
      'location', p_location, 'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_product_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_movements', NULL, 'MD02',
      'product_id wajib diisi.', NULL, jsonb_build_object('product_id', p_product_id)
    );
  END IF;

  IF v_location NOT IN ('ALL', 'WAREHOUSE', 'STORE') THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_movements', p_product_id::TEXT, 'MD02',
      'Lokasi harus ALL, WAREHOUSE, atau STORE.',
      NULL, jsonb_build_object('location', p_location)
    );
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_movements', p_product_id::TEXT, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.products WHERE id = p_product_id) THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_movements', p_product_id::TEXT, 'MD03',
      'Produk tidak ditemukan.', NULL, jsonb_build_object('product_id', p_product_id)
    );
  END IF;

  IF p_batch_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.inventory_batches
    WHERE id = p_batch_id AND product_id = p_product_id
  ) THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_movements', p_product_id::TEXT, 'MD03',
      'Batch tidak ditemukan untuk produk ini.',
      NULL, jsonb_build_object('batch_id', p_batch_id)
    );
  END IF;

  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'movement_id', m.id,
        'movement_at', m.movement_at,
        'movement_at_wib', to_char(m.movement_at AT TIME ZONE 'Asia/Jakarta', 'DD-MM-YYYY HH24:MI'),
        'movement_date_wib', to_char(m.movement_at AT TIME ZONE 'Asia/Jakarta', 'DD-MM-YYYY'),
        'movement_type', m.movement_type,
        'location_code', l.code,
        'location_name', l.name,
        'batch_id', m.batch_id,
        'batch_code', b.batch_code,
        'quantity_delta', m.quantity_delta,
        'balance_after', m.balance_after,
        'reference_type', m.reference_type,
        'reference_id', m.reference_id,
        'reason', m.reason,
        'actor_user_id', m.actor_user_id,
        'actor_name', pr.full_name
      ) ORDER BY m.movement_at DESC, m.id DESC)
      FROM (
        SELECT * FROM public.stock_movements
        WHERE product_id = p_product_id
          AND (p_batch_id IS NULL OR batch_id = p_batch_id)
          AND (
            v_location = 'ALL'
            OR location_id = (SELECT id FROM public.stock_locations WHERE code = v_location)
          )
        ORDER BY movement_at DESC, id DESC
        LIMIT p_limit OFFSET p_offset
      ) m
      JOIN public.inventory_batches b ON b.id = m.batch_id
      JOIN public.stock_locations l ON l.id = m.location_id
      LEFT JOIN public.profiles pr ON pr.user_id = m.actor_user_id
    ), '[]'::JSONB),
    'total', (
      SELECT count(*) FROM public.stock_movements
      WHERE product_id = p_product_id
        AND (p_batch_id IS NULL OR batch_id = p_batch_id)
        AND (
          v_location = 'ALL'
          OR location_id = (SELECT id FROM public.stock_locations WHERE code = v_location)
        )
    ),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 14. RLS dan hak akses
-- ---------------------------------------------------------------------------
ALTER TABLE public.stock_locations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_locations FORCE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_batches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_batches FORCE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_batch_balances ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_batch_balances FORCE ROW LEVEL SECURITY;
ALTER TABLE public.stock_movements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_movements FORCE ROW LEVEL SECURITY;

CREATE POLICY stock_locations_select_manager ON public.stock_locations
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

CREATE POLICY inventory_batches_select_manager ON public.inventory_batches
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

CREATE POLICY inventory_batch_balances_select_manager ON public.inventory_batch_balances
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

CREATE POLICY stock_movements_select_manager ON public.stock_movements
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

REVOKE ALL ON TABLE
  public.stock_locations, public.inventory_batches,
  public.inventory_batch_balances, public.stock_movements
FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE
  public.stock_locations, public.inventory_batches,
  public.inventory_batch_balances, public.stock_movements
TO authenticated;

REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON TABLE
  public.stock_locations, public.inventory_batches,
  public.inventory_batch_balances, public.stock_movements
FROM authenticated;

REVOKE ALL ON FUNCTION public.fn_stock_batch_code_guard()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_balance_guard()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_movements_immutable()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_audit_write(TEXT, TEXT, TEXT, TEXT, JSONB, JSONB, TEXT, JSONB)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_deny(TEXT, TEXT, TEXT, TEXT, TEXT, JSONB, JSONB, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_authorize(TEXT, TEXT, TEXT, TEXT, JSONB, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_parse_uuid(TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_parse_numeric(TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_parse_date(TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_parse_timestamptz(TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_apply_movement(UUID, UUID, TEXT, NUMERIC, TEXT, TEXT, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_fifo_plan(UUID, UUID, NUMERIC)
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.stock_opening_record(JSONB, UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_opening_record(JSONB, UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.stock_batch_set_status(UUID, TEXT, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_batch_set_status(UUID, TEXT, TEXT) TO authenticated;

REVOKE ALL ON FUNCTION public.stock_summary_list(TEXT, TEXT, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_summary_list(TEXT, TEXT, INTEGER, INTEGER) TO authenticated;

REVOKE ALL ON FUNCTION public.stock_batch_list(UUID, TEXT, TEXT, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_batch_list(UUID, TEXT, TEXT, INTEGER, INTEGER) TO authenticated;

REVOKE ALL ON FUNCTION public.stock_card_list(UUID, UUID, TEXT, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_card_list(UUID, UUID, TEXT, INTEGER, INTEGER) TO authenticated;
