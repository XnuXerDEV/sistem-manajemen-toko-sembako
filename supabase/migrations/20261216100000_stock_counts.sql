-- ============================================================================
-- 20261216100000_stock_counts.sql
-- Tahap 5c: stok opname per lokasi per batch (database + RPC, tanpa UI).
--
-- Migration ini TIDAK mengubah migration 5a/5b. Isi:
--   1. stock_counts (header opname) + stock_count_items (snapshot per batch).
--   2. Satu opname IN_PROGRESS per lokasi (unique partial index).
--   3. Trigger: header hanya IN_PROGRESS -> APPROVED/CANCELLED satu kali;
--      item hanya dapat dibuat/ubah saat induk IN_PROGRESS; setelah final
--      semua tabel opname beku (UPDATE/DELETE ditolak).
--   4. Penomoran OPN-YYYYMM-NNN lewat fungsi internal baru
--      fn_stock_next_opn_number() dengan pola counter yang sama seperti
--      fn_stock_next_doc_number (prefix TRF/REQ di fungsi lama tidak diubah).
--   5. RLS ENABLE+FORCE: SELECT langsung hanya OWNER/ADMIN; tanpa GRANT tulis.
--   6. Enam RPC: stock_count_start/save/approve/cancel/list/get.
--
-- Selisih dihitung terhadap snapshot system_qty saat opname dimulai dan
-- diterapkan sebagai DELTA ke saldo saat disetujui (bukan menimpa saldo),
-- lewat fn_stock_apply_movement (ADJUSTMENT_OUT/ADJUSTMENT_IN,
-- reference_type='STOCK_COUNT'). fn_stock_apply_movement pada 5a tidak
-- memeriksa status batch, sehingga batch QUARANTINE/DAMAGED/EXPIRED ikut
-- dapat disesuaikan; HPP batch tidak pernah diubah oleh jalur ini.
-- Jurnal akuntansi penyesuaian BUKAN bagian tugas ini (Tahap 9).
-- Menemukan barang fisik tanpa batch tetap di luar cakupan (utang teknis).
--
-- Kode hasil domain: AUTH1, AUTH2, MD02, MD03, STK02, IDE01 (seperti 5a/5b).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. stock_counts: header opname.
-- ---------------------------------------------------------------------------
CREATE TABLE public.stock_counts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  doc_number TEXT NOT NULL UNIQUE
    CHECK (doc_number ~ '^OPN-[0-9]{6}-[0-9]{3,}$'),
  location_id UUID NOT NULL REFERENCES public.stock_locations(id),
  status TEXT NOT NULL DEFAULT 'IN_PROGRESS'
    CHECK (status IN ('IN_PROGRESS', 'APPROVED', 'CANCELLED')),
  note TEXT CHECK (length(note) <= 500),
  started_by UUID NOT NULL REFERENCES public.profiles(user_id),
  started_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  decided_by UUID REFERENCES public.profiles(user_id),
  decided_at TIMESTAMPTZ,
  cancel_reason TEXT CHECK (cancel_reason IS NULL OR length(cancel_reason) <= 500),

  CONSTRAINT chk_stock_counts_status_consistency
    CHECK (
      (status = 'IN_PROGRESS' AND decided_by IS NULL AND decided_at IS NULL AND cancel_reason IS NULL)
      OR (status = 'APPROVED' AND decided_by IS NOT NULL AND decided_at IS NOT NULL AND cancel_reason IS NULL)
      OR (status = 'CANCELLED' AND decided_by IS NOT NULL AND decided_at IS NOT NULL
          AND cancel_reason IS NOT NULL AND length(btrim(cancel_reason)) >= 3)
    )
);

-- Hanya satu opname IN_PROGRESS per lokasi.
CREATE UNIQUE INDEX ux_stock_counts_one_in_progress_per_location
  ON public.stock_counts (location_id)
  WHERE status = 'IN_PROGRESS';
CREATE INDEX idx_stock_counts_location_status
  ON public.stock_counts (location_id, status);
CREATE INDEX idx_stock_counts_status_started
  ON public.stock_counts (status, started_at DESC);

-- ---------------------------------------------------------------------------
-- 2. stock_count_items: snapshot dan hasil hitung per batch.
-- ---------------------------------------------------------------------------
CREATE TABLE public.stock_count_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  count_id UUID NOT NULL REFERENCES public.stock_counts(id) ON DELETE CASCADE,
  batch_id UUID NOT NULL REFERENCES public.inventory_batches(id) ON DELETE RESTRICT,
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  system_qty NUMERIC(18,3) NOT NULL CHECK (system_qty >= 0),
  physical_qty NUMERIC(18,3) CHECK (physical_qty IS NULL OR physical_qty >= 0),
  reason TEXT CHECK (reason IS NULL OR length(reason) <= 500),
  UNIQUE (count_id, batch_id)
);

CREATE INDEX idx_stock_count_items_count ON public.stock_count_items (count_id);
CREATE INDEX idx_stock_count_items_batch ON public.stock_count_items (batch_id);

-- ---------------------------------------------------------------------------
-- 3. Trigger: status berubah satu kali; item hanya saat induk IN_PROGRESS;
--    setelah APPROVED/CANCELLED semua tabel opname beku.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_stock_counts_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'stock_counts bersifat append-only: DELETE tidak diizinkan'
      USING ERRCODE = '42501';
  END IF;

  IF OLD.status <> 'IN_PROGRESS' THEN
    RAISE EXCEPTION 'Opname sudah selesai (status %); data tidak dapat diubah.', OLD.status
      USING ERRCODE = '42501';
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.doc_number IS DISTINCT FROM OLD.doc_number
     OR NEW.location_id IS DISTINCT FROM OLD.location_id
     OR NEW.started_by IS DISTINCT FROM OLD.started_by
     OR NEW.started_at IS DISTINCT FROM OLD.started_at THEN
    RAISE EXCEPTION 'Kolom identitas opname tidak dapat diubah.'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.status = 'IN_PROGRESS' THEN
    IF NEW.decided_by IS NOT NULL OR NEW.decided_at IS NOT NULL OR NEW.cancel_reason IS NOT NULL THEN
      RAISE EXCEPTION 'Opname yang masih berjalan tidak boleh memiliki data keputusan.'
        USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.status NOT IN ('APPROVED', 'CANCELLED') THEN
    RAISE EXCEPTION 'Status opname hanya dapat berubah ke APPROVED atau CANCELLED.'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.decided_by IS NULL THEN
    RAISE EXCEPTION 'Opname final wajib memiliki decided_by.'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.status = 'APPROVED' AND NEW.cancel_reason IS NOT NULL THEN
    RAISE EXCEPTION 'Opname APPROVED tidak boleh memiliki cancel_reason.'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.status = 'CANCELLED'
     AND (NEW.cancel_reason IS NULL OR length(btrim(NEW.cancel_reason)) < 3) THEN
    RAISE EXCEPTION 'Opname CANCELLED wajib memiliki alasan minimal 3 karakter.'
      USING ERRCODE = '42501';
  END IF;

  NEW.decided_at := COALESCE(NEW.decided_at, clock_timestamp());
  RETURN NEW;
END;
$$;
CREATE TRIGGER trg_stock_counts_guard
  BEFORE UPDATE OR DELETE ON public.stock_counts
  FOR EACH ROW EXECUTE FUNCTION public.fn_stock_counts_guard();

CREATE OR REPLACE FUNCTION public.fn_stock_count_items_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_parent_status TEXT;
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'stock_count_items bersifat append-only: DELETE tidak diizinkan'
      USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF NEW.id IS DISTINCT FROM OLD.id
       OR NEW.count_id IS DISTINCT FROM OLD.count_id
       OR NEW.batch_id IS DISTINCT FROM OLD.batch_id
       OR NEW.product_id IS DISTINCT FROM OLD.product_id
       OR NEW.system_qty IS DISTINCT FROM OLD.system_qty THEN
      RAISE EXCEPTION 'Kolom snapshot item opname tidak dapat diubah.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  SELECT status INTO v_parent_status
  FROM public.stock_counts
  WHERE id = NEW.count_id;

  IF v_parent_status IS DISTINCT FROM 'IN_PROGRESS' THEN
    RAISE EXCEPTION 'Item opname hanya dapat dibuat/diubah saat opname IN_PROGRESS (status induk: %).',
      COALESCE(v_parent_status, 'tidak ditemukan')
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$$;
CREATE TRIGGER trg_stock_count_items_guard
  BEFORE INSERT OR UPDATE OR DELETE ON public.stock_count_items
  FOR EACH ROW EXECUTE FUNCTION public.fn_stock_count_items_guard();

-- ---------------------------------------------------------------------------
-- 4. Penomoran dokumen opname OPN-YYYYMM-NNN (Asia/Jakarta).
--    Pola counter sama dengan fn_stock_next_doc_number; fungsi lama dibatasi
--    pada prefix TRF/REQ sehingga fungsi internal baru ini dibuat di sini.
--    Aman untuk dua transaksi bersamaan lewat INSERT ... ON CONFLICT DO UPDATE.
--    Tanpa GRANT ke role klien.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_stock_next_opn_number()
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
  VALUES ('OPN', v_period, 1)
  ON CONFLICT (prefix, period)
  DO UPDATE SET last_value = public.stock_document_counters.last_value + 1
  RETURNING last_value INTO v_value;

  RETURN 'OPN-' || v_period || '-' || lpad(v_value::TEXT, 3, '0');
END;
$$;

-- ---------------------------------------------------------------------------
-- 5. RLS dan hak akses tabel: SELECT langsung hanya OWNER/ADMIN.
-- ---------------------------------------------------------------------------
ALTER TABLE public.stock_counts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_counts FORCE ROW LEVEL SECURITY;
ALTER TABLE public.stock_count_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_count_items FORCE ROW LEVEL SECURITY;

CREATE POLICY stock_counts_select_owner_admin ON public.stock_counts
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

CREATE POLICY stock_count_items_select_owner_admin ON public.stock_count_items
  FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('OWNER', 'ADMIN'));

REVOKE ALL ON TABLE public.stock_counts, public.stock_count_items
FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE public.stock_counts, public.stock_count_items
TO authenticated;

-- ---------------------------------------------------------------------------
-- 6. RPC stock_count_start (ADMIN).
--    Snapshot semua batch bersaldo > 0 di lokasi (status batch apa pun ikut
--    dihitung). Baris saldo dikunci FOR UPDATE agar snapshot konsisten.
--    Satu opname IN_PROGRESS per lokasi: yang berjalan -> MD02.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_count_start(
  p_location TEXT,
  p_note TEXT DEFAULT NULL,
  p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_count_start';
  v_scope CONSTANT TEXT := 'stock_count_start';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID;
  v_location TEXT := upper(btrim(COALESCE(p_location, '')));
  v_note TEXT := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_location_id UUID;
  v_doc_number TEXT;
  v_count_id UUID;
  v_row RECORD;
  v_snap JSONB;
  v_items JSONB := '[]'::JSONB;
  v_item_count INTEGER := 0;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_counts', NULL, 'ADMIN',
    jsonb_build_object('location', p_location, 'note', p_note)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF v_location NOT IN ('WAREHOUSE', 'STORE') THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', NULL, 'MD02',
      'Lokasi harus WAREHOUSE atau STORE.',
      NULL, jsonb_build_object('location', p_location)
    );
  END IF;

  IF v_note IS NOT NULL AND length(v_note) > 500 THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', NULL, 'MD02',
      'Catatan maksimal 500 karakter.',
      NULL, jsonb_build_object('note_length', length(v_note))
    );
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', NULL, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_request_hash := md5(jsonb_build_object(
    'location', v_location, 'note', v_note
  )::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  v_actor := auth.uid();

  -- Kunci baris lokasi untuk menserialkan pembuatan opname per lokasi.
  SELECT id INTO v_location_id FROM public.stock_locations WHERE code = v_location FOR UPDATE;
  IF v_location_id IS NULL THEN
    v_denial := public.fn_stock_deny(
      v_action, 'stock_counts', NULL, 'MD03',
      'Lokasi tidak ditemukan.', NULL, jsonb_build_object('location', p_location)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF EXISTS (SELECT 1 FROM public.stock_counts
             WHERE location_id = v_location_id AND status = 'IN_PROGRESS') THEN
    v_denial := public.fn_stock_deny(
      v_action, 'stock_counts', NULL, 'MD02',
      'Masih ada opname berjalan di lokasi ini.',
      NULL, jsonb_build_object('location', v_location)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  -- Kumpulkan snapshot dengan kunci baris saldo.
  FOR v_row IN
    SELECT b.id AS batch_id, b.batch_code, b.product_id, b.unit_cost,
           b.expires_at, b.status AS batch_status, bal.quantity AS system_qty,
           prod.name AS product_name, prod.sku,
           u.code AS unit_code, u.name AS unit_name
    FROM public.inventory_batches b
    JOIN public.inventory_batch_balances bal ON bal.batch_id = b.id
    JOIN public.products prod ON prod.id = b.product_id
    JOIN public.units u ON u.id = prod.base_unit_id
    WHERE bal.location_id = v_location_id AND bal.quantity > 0
    ORDER BY b.received_at, b.id
    FOR UPDATE OF bal
  LOOP
    v_item_count := v_item_count + 1;
    v_items := v_items || jsonb_build_array(jsonb_build_object(
      'batch_id', v_row.batch_id,
      'batch_code', v_row.batch_code,
      'product_id', v_row.product_id,
      'product_name', v_row.product_name,
      'sku', v_row.sku,
      'unit_code', v_row.unit_code,
      'unit_name', v_row.unit_name,
      'batch_status', v_row.batch_status,
      'system_qty', v_row.system_qty,
      'unit_cost', v_row.unit_cost,
      'expires_at', v_row.expires_at
    ));
  END LOOP;

  IF v_item_count = 0 THEN
    v_denial := public.fn_stock_deny(
      v_action, 'stock_counts', NULL, 'MD02',
      'Tidak ada stok untuk dihitung.',
      NULL, jsonb_build_object('location', v_location)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  v_doc_number := public.fn_stock_next_opn_number();

  INSERT INTO public.stock_counts (doc_number, location_id, status, note, started_by)
  VALUES (v_doc_number, v_location_id, 'IN_PROGRESS', v_note, v_actor)
  RETURNING id INTO v_count_id;

  v_snap := v_items;
  FOR v_row IN
    SELECT value AS elem FROM jsonb_array_elements(v_snap)
  LOOP
    INSERT INTO public.stock_count_items (count_id, batch_id, product_id, system_qty)
    VALUES (
      v_count_id,
      (v_row.elem->>'batch_id')::UUID,
      (v_row.elem->>'product_id')::UUID,
      (v_row.elem->>'system_qty')::NUMERIC
    );
  END LOOP;

  -- Hasil disusun ulang dari tabel agar memuat item_id dan bersih.
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'item_id', i.id,
    'batch_id', i.batch_id,
    'batch_code', b.batch_code,
    'product_id', i.product_id,
    'product_name', prod.name,
    'sku', prod.sku,
    'unit_code', u.code,
    'unit_name', u.name,
    'batch_status', b.status,
    'system_qty', i.system_qty,
    'physical_qty', i.physical_qty,
    'reason', i.reason,
    'unit_cost', b.unit_cost,
    'expires_at', b.expires_at
  ) ORDER BY b.received_at, b.id), '[]'::JSONB)
  INTO v_items
  FROM public.stock_count_items i
  JOIN public.inventory_batches b ON b.id = i.batch_id
  JOIN public.products prod ON prod.id = b.product_id
  JOIN public.units u ON u.id = prod.base_unit_id
  WHERE i.count_id = v_count_id;

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'count_id', v_count_id,
    'doc_number', v_doc_number,
    'location_code', v_location,
    'location_id', v_location_id,
    'status', 'IN_PROGRESS',
    'note', v_note,
    'started_by', v_actor,
    'item_count', v_item_count,
    'items', v_items,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.fn_stock_audit_write(
    v_action, 'stock_counts', v_count_id::TEXT, 'SUCCESS',
    NULL,
    jsonb_build_object(
      'doc_number', v_doc_number,
      'location_code', v_location,
      'item_count', v_item_count
    ),
    v_note
  );

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 7. RPC stock_count_save (ADMIN, tanpa idempotency key).
--    Simpan sebagian atau seluruhnya; boleh dipanggil berulang (menimpa).
--    Seluruh baris divalidasi sebelum satu pun diperbarui, lalu diaudit ringkas.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_count_save(
  p_count_id UUID,
  p_items JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_count_save';
  v_denial JSONB;
  v_count public.stock_counts%ROWTYPE;
  v_item JSONB;
  v_normalized JSONB := '[]'::JSONB;
  v_batch_id UUID;
  v_quantity_text TEXT;
  v_physical NUMERIC(18,3);
  v_reason TEXT;
  v_row RECORD;
  v_saved_row RECORD;
  v_saved JSONB := '[]'::JSONB;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_counts', p_count_id::TEXT, 'ADMIN',
    jsonb_build_object('count_id', p_count_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_count_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', NULL, 'MD02',
      'count_id wajib diisi.', NULL, jsonb_build_object('count_id', p_count_id)
    );
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
      'p_items harus berupa array.',
      NULL, jsonb_build_object('items_type', jsonb_typeof(p_items))
    );
  END IF;

  IF jsonb_array_length(p_items) < 1 OR jsonb_array_length(p_items) > 10000 THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
      'Jumlah item harus 1-10000.',
      NULL, jsonb_build_object('count', jsonb_array_length(p_items))
    );
  END IF;

  SELECT * INTO v_count FROM public.stock_counts WHERE id = p_count_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', p_count_id::TEXT, 'MD03',
      'Opname tidak ditemukan.', NULL, jsonb_build_object('count_id', p_count_id)
    );
  END IF;

  IF v_count.status <> 'IN_PROGRESS' THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
      'Opname bukan IN_PROGRESS (status sekarang: ' || v_count.status || ').',
      to_jsonb(v_count), jsonb_build_object('count_id', p_count_id, 'status', v_count.status)
    );
  END IF;

  -- Fase validasi: seluruh baris sebelum satu pun diperbarui.
  FOR v_item IN SELECT value FROM jsonb_array_elements(p_items)
  LOOP
    IF jsonb_typeof(v_item) <> 'object' THEN
      RETURN public.fn_stock_deny(
        v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
        'Setiap item harus berupa objek.',
        NULL, jsonb_build_object('item', v_item)
      );
    END IF;

    v_batch_id := public.fn_stock_parse_uuid(v_item->>'batch_id');
    IF v_batch_id IS NULL THEN
      RETURN public.fn_stock_deny(
        v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
        'batch_id wajib berupa UUID valid.',
        NULL, jsonb_build_object('batch_id', v_item->>'batch_id')
      );
    END IF;

    IF EXISTS (
      SELECT 1 FROM jsonb_array_elements(v_normalized) e
      WHERE e->>'batch_id' = v_batch_id::TEXT
    ) THEN
      RETURN public.fn_stock_deny(
        v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
        'Batch yang sama tidak boleh muncul lebih dari satu kali.',
        NULL, jsonb_build_object('batch_id', v_batch_id)
      );
    END IF;

    IF NOT EXISTS (
      SELECT 1 FROM public.stock_count_items
      WHERE count_id = p_count_id AND batch_id = v_batch_id
    ) THEN
      RETURN public.fn_stock_deny(
        v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
        'Batch bukan milik opname ini.',
        NULL, jsonb_build_object('batch_id', v_batch_id)
      );
    END IF;

    v_quantity_text := btrim(COALESCE(v_item->>'physical_qty', ''));
    IF v_quantity_text !~ '^[0-9]{1,15}(\.[0-9]{1,3})?$' THEN
      RETURN public.fn_stock_deny(
        v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
        'Kuantitas fisik harus >= 0 dan maksimal tiga angka desimal.',
        NULL, jsonb_build_object('batch_id', v_batch_id, 'physical_qty', v_item->>'physical_qty')
      );
    END IF;
    v_physical := public.fn_stock_parse_numeric(v_quantity_text);
    IF v_physical IS NULL OR v_physical < 0 OR v_physical <> round(v_physical, 3) THEN
      RETURN public.fn_stock_deny(
        v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
        'Kuantitas fisik harus >= 0 dan maksimal tiga angka desimal.',
        NULL, jsonb_build_object('batch_id', v_batch_id, 'physical_qty', v_item->>'physical_qty')
      );
    END IF;

    -- Aturan pecahan mengikuti satuan dasar produk batch.
    IF EXISTS (
      SELECT 1 FROM public.stock_count_items i
      JOIN public.products prod ON prod.id = i.product_id
      JOIN public.units u ON u.id = prod.base_unit_id
      WHERE i.count_id = p_count_id AND i.batch_id = v_batch_id
        AND NOT u.allow_fraction
        AND v_physical <> trunc(v_physical)
    ) THEN
      RETURN public.fn_stock_deny(
        v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
        'Kuantitas pecahan tidak diizinkan untuk satuan dasar batch ini.',
        NULL, jsonb_build_object('batch_id', v_batch_id, 'physical_qty', v_physical)
      );
    END IF;

    v_reason := NULLIF(btrim(COALESCE(v_item->>'reason', '')), '');
    IF v_reason IS NOT NULL AND length(v_reason) > 500 THEN
      RETURN public.fn_stock_deny(
        v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
        'Alasan baris maksimal 500 karakter.',
        NULL, jsonb_build_object('batch_id', v_batch_id, 'reason_length', length(v_reason))
      );
    END IF;

    v_normalized := v_normalized || jsonb_build_array(jsonb_build_object(
      'batch_id', v_batch_id,
      'physical_qty', v_physical,
      'reason', v_reason
    ));
  END LOOP;

  -- Fase tulis.
  FOR v_row IN SELECT value FROM jsonb_array_elements(v_normalized)
  LOOP
    UPDATE public.stock_count_items
    SET physical_qty = (v_row.value->>'physical_qty')::NUMERIC,
        reason = v_row.value->>'reason'
    WHERE count_id = p_count_id AND batch_id = (v_row.value->>'batch_id')::UUID;

    SELECT * INTO v_saved_row FROM (
      SELECT i.batch_id, i.system_qty, i.physical_qty, i.reason
      FROM public.stock_count_items i
      WHERE i.count_id = p_count_id
        AND i.batch_id = (v_row.value->>'batch_id')::UUID
    ) s;

    v_saved := v_saved || jsonb_build_array(jsonb_build_object(
      'batch_id', v_saved_row.batch_id,
      'system_qty', v_saved_row.system_qty,
      'physical_qty', v_saved_row.physical_qty,
      'difference', v_saved_row.physical_qty - v_saved_row.system_qty,
      'reason', v_saved_row.reason
    ));
  END LOOP;

  PERFORM public.fn_stock_audit_write(
    v_action, 'stock_counts', p_count_id::TEXT, 'SUCCESS',
    NULL,
    jsonb_build_object('saved_count', jsonb_array_length(v_saved)),
    NULL,
    jsonb_build_object('saved_count', jsonb_array_length(v_saved))
  );

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'count_id', p_count_id,
    'doc_number', v_count.doc_number,
    'status', v_count.status,
    'saved_count', jsonb_array_length(v_saved),
    'items', v_saved
  ));

  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 8. RPC stock_count_approve (ADMIN, idempoten, atomik).
--    Syarat: semua item sudah terisi physical_qty dan setiap selisih != 0
--    beralasan >= 3 karakter. Delta diterapkan ke saldo SAAT INI.
--    Pembulatan nilai: per baris round(selisih x unit_cost) ke Rupiah bulat
--    (setengah menjauhi nol, perilaku round NUMERIC PostgreSQL), total adalah
--    jumlah nilai baris yang sudah dibulatkan.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_count_approve(
  p_count_id UUID,
  p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_count_approve';
  v_scope CONSTANT TEXT := 'stock_count_approve';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID;
  v_count public.stock_counts%ROWTYPE;
  v_missing INTEGER;
  v_missing_reason INTEGER;
  v_row RECORD;
  v_current NUMERIC(18,3);
  v_delta NUMERIC(18,3);
  v_move_type TEXT;
  v_move JSONB;
  v_items_out JSONB := '[]'::JSONB;
  v_difference_count INTEGER := 0;
  v_total_difference_value BIGINT := 0;
  v_line_value BIGINT;
  v_new_count public.stock_counts%ROWTYPE;
  v_result JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_counts', p_count_id::TEXT, 'ADMIN',
    jsonb_build_object('count_id', p_count_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_count_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', NULL, 'MD02',
      'count_id wajib diisi.', NULL, jsonb_build_object('count_id', p_count_id)
    );
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_request_hash := md5(jsonb_build_object('count_id', p_count_id)::TEXT);

  v_reservation := public.api_idempotency_reserve(v_scope, p_idempotency_key, v_request_hash);
  IF v_reservation->>'ok' IS DISTINCT FROM 'true' THEN
    RETURN v_reservation;
  END IF;
  IF v_reservation #>> '{data,result}' = 'REPLAYED' THEN
    RETURN v_reservation #> '{data,response_body}';
  END IF;

  v_actor := auth.uid();

  SELECT * INTO v_count FROM public.stock_counts WHERE id = p_count_id FOR UPDATE;
  IF NOT FOUND THEN
    v_denial := public.fn_stock_deny(
      v_action, 'stock_counts', p_count_id::TEXT, 'MD03',
      'Opname tidak ditemukan.', NULL, jsonb_build_object('count_id', p_count_id)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  IF v_count.status <> 'IN_PROGRESS' THEN
    v_denial := public.fn_stock_deny(
      v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
      'Opname bukan IN_PROGRESS (status sekarang: ' || v_count.status || ').',
      to_jsonb(v_count), jsonb_build_object('count_id', p_count_id, 'status', v_count.status)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  SELECT count(*) INTO v_missing FROM public.stock_count_items
  WHERE count_id = p_count_id AND physical_qty IS NULL;
  IF v_missing > 0 THEN
    v_denial := public.fn_stock_deny(
      v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
      'Masih ada item yang belum dihitung.',
      NULL, jsonb_build_object('count_id', p_count_id, 'missing_count', v_missing)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  SELECT count(*) INTO v_missing_reason FROM public.stock_count_items
  WHERE count_id = p_count_id
    AND physical_qty <> system_qty
    AND (reason IS NULL OR length(btrim(reason)) < 3);
  IF v_missing_reason > 0 THEN
    v_denial := public.fn_stock_deny(
      v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
      'Selisih wajib memiliki alasan minimal 3 karakter.',
      NULL, jsonb_build_object('count_id', p_count_id, 'missing_reason_count', v_missing_reason)
    );
    PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
    RETURN v_denial;
  END IF;

  -- Pra-periksa saldo saat ini untuk semua baris berselisih (dengan kunci baris
  -- saldo) SEBELUM satu pun movement ditulis: delta membuat saldo < 0 -> STK02.
  FOR v_row IN
    SELECT i.id, i.batch_id, i.product_id, i.system_qty, i.physical_qty, i.reason,
           b.unit_cost, b.batch_code
    FROM public.stock_count_items i
    JOIN public.inventory_batches b ON b.id = i.batch_id
    WHERE i.count_id = p_count_id AND i.physical_qty <> i.system_qty
    ORDER BY b.received_at, b.id
  LOOP
    SELECT quantity INTO v_current
    FROM public.inventory_batch_balances
    WHERE batch_id = v_row.batch_id AND location_id = v_count.location_id
    FOR UPDATE;
    IF NOT FOUND THEN v_current := 0; END IF;

    v_delta := v_row.physical_qty - v_row.system_qty;
    IF v_current + v_delta < 0 THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_counts', p_count_id::TEXT, 'STK02',
        'Saldo saat ini tidak mencukupi untuk penyesuaian opname ini.',
        NULL,
        jsonb_build_object(
          'count_id', p_count_id,
          'batch_id', v_row.batch_id,
          'batch_code', v_row.batch_code,
          'product_id', v_row.product_id,
          'available', v_current,
          'difference', v_delta,
          'requested', abs(v_delta)
        )
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
  END LOOP;

  -- Terapkan delta per item lewat jalur tunggal saldo.
  FOR v_row IN
    SELECT i.id, i.batch_id, i.product_id, i.system_qty, i.physical_qty, i.reason,
           b.unit_cost, b.batch_code
    FROM public.stock_count_items i
    JOIN public.inventory_batches b ON b.id = i.batch_id
    WHERE i.count_id = p_count_id
    ORDER BY b.received_at, b.id
  LOOP
    v_delta := v_row.physical_qty - v_row.system_qty;
    v_line_value := round(v_delta * v_row.unit_cost)::BIGINT;
    v_total_difference_value := v_total_difference_value + v_line_value;

    IF v_delta = 0 THEN
      v_move_type := NULL;
    ELSE
      v_difference_count := v_difference_count + 1;
      v_move_type := CASE WHEN v_delta < 0 THEN 'ADJUSTMENT_OUT' ELSE 'ADJUSTMENT_IN' END;

      v_move := public.fn_stock_apply_movement(
        v_row.batch_id, v_count.location_id, v_move_type, v_delta,
        'STOCK_COUNT', p_count_id::TEXT, v_row.reason
      );
      IF v_move->>'ok' IS DISTINCT FROM 'true' THEN
        RAISE EXCEPTION 'Gagal menerapkan penyesuaian opname: %', v_move::TEXT
          USING ERRCODE = '22000';
      END IF;
    END IF;

    v_items_out := v_items_out || jsonb_build_array(jsonb_build_object(
      'item_id', v_row.id,
      'batch_id', v_row.batch_id,
      'batch_code', v_row.batch_code,
      'product_id', v_row.product_id,
      'system_qty', v_row.system_qty,
      'physical_qty', v_row.physical_qty,
      'difference', v_delta,
      'movement_type', v_move_type,
      'unit_cost', v_row.unit_cost,
      'value_difference', v_line_value,
      'reason', v_row.reason
    ));
  END LOOP;

  UPDATE public.stock_counts
  SET status = 'APPROVED', decided_by = v_actor, decided_at = clock_timestamp()
  WHERE id = p_count_id AND status = 'IN_PROGRESS'
  RETURNING * INTO v_new_count;

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'count_id', p_count_id,
    'doc_number', v_count.doc_number,
    'location_id', v_count.location_id,
    'status', 'APPROVED',
    'decided_by', v_new_count.decided_by,
    'decided_at', v_new_count.decided_at,
    'items', v_items_out,
    'item_count', (SELECT count(*) FROM public.stock_count_items WHERE count_id = p_count_id),
    'difference_count', v_difference_count,
    'total_difference_value', v_total_difference_value,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.fn_stock_audit_write(
    v_action, 'stock_counts', p_count_id::TEXT, 'SUCCESS',
    to_jsonb(v_count),
    to_jsonb(v_new_count),
    NULL,
    jsonb_build_object(
      'difference_count', v_difference_count,
      'total_difference_value', v_total_difference_value
    )
  );

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 9. RPC stock_count_cancel (ADMIN). Alasan >= 3; hanya IN_PROGRESS.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_count_cancel(
  p_count_id UUID,
  p_reason TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_count_cancel';
  v_denial JSONB;
  v_reason TEXT := NULLIF(btrim(COALESCE(p_reason, '')), '');
  v_count public.stock_counts%ROWTYPE;
  v_new public.stock_counts%ROWTYPE;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_counts', p_count_id::TEXT, 'ADMIN',
    jsonb_build_object('count_id', p_count_id, 'reason', p_reason)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_count_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', NULL, 'MD02',
      'count_id wajib diisi.', NULL, jsonb_build_object('count_id', p_count_id)
    );
  END IF;

  IF v_reason IS NULL OR length(v_reason) < 3 THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
      'Alasan pembatalan wajib diisi minimal 3 karakter.',
      NULL, jsonb_build_object('count_id', p_count_id, 'reason', p_reason), p_reason
    );
  END IF;

  SELECT * INTO v_count FROM public.stock_counts WHERE id = p_count_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', p_count_id::TEXT, 'MD03',
      'Opname tidak ditemukan.', NULL, jsonb_build_object('count_id', p_count_id), v_reason
    );
  END IF;

  IF v_count.status <> 'IN_PROGRESS' THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', p_count_id::TEXT, 'MD02',
      'Opname bukan IN_PROGRESS (status sekarang: ' || v_count.status || ').',
      to_jsonb(v_count), jsonb_build_object('count_id', p_count_id, 'status', v_count.status), v_reason
    );
  END IF;

  UPDATE public.stock_counts
  SET status = 'CANCELLED', decided_by = auth.uid(), decided_at = clock_timestamp(),
      cancel_reason = v_reason
  WHERE id = p_count_id AND status = 'IN_PROGRESS'
  RETURNING * INTO v_new;

  PERFORM public.fn_stock_audit_write(
    v_action, 'stock_counts', p_count_id::TEXT, 'SUCCESS',
    to_jsonb(v_count), to_jsonb(v_new), v_reason
  );

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'count_id', v_new.id,
    'doc_number', v_new.doc_number,
    'status', v_new.status,
    'cancel_reason', v_new.cancel_reason,
    'decided_by', v_new.decided_by,
    'decided_at', v_new.decided_at
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 10. RPC stock_count_list (OWNER/ADMIN).
--     `counts` dihitung atas himpunan terfilter lokasi (mengabaikan p_status)
--     untuk lencana status; `total` adalah jumlah terfilter penuh.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_count_list(
  p_location TEXT DEFAULT NULL,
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
  v_action CONSTANT TEXT := 'stock_count_list';
  v_denial JSONB;
  v_location TEXT := upper(btrim(COALESCE(p_location, '')));
  v_status TEXT := upper(btrim(COALESCE(p_status, 'ALL')));
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_counts', NULL, 'MANAGER',
    jsonb_build_object('location', p_location, 'status', p_status, 'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF v_location NOT IN ('', 'ALL', 'WAREHOUSE', 'STORE') THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', NULL, 'MD02',
      'Lokasi harus WAREHOUSE, STORE, atau kosong/ALL.',
      NULL, jsonb_build_object('location', p_location)
    );
  END IF;

  IF v_status NOT IN ('ALL', 'IN_PROGRESS', 'APPROVED', 'CANCELLED') THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', NULL, 'MD02',
      'Status harus ALL, IN_PROGRESS, APPROVED, atau CANCELLED.',
      NULL, jsonb_build_object('status', p_status)
    );
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  WITH location_filtered AS (
    SELECT c.* FROM public.stock_counts c
    WHERE v_location IN ('', 'ALL')
       OR c.location_id = (SELECT id FROM public.stock_locations WHERE code = v_location)
  ),
  filtered AS (
    SELECT * FROM location_filtered
    WHERE v_status = 'ALL' OR status = v_status
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY started_at DESC, id DESC
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'count_id', p.id,
        'doc_number', p.doc_number,
        'location_code', loc.code,
        'location_name', loc.name,
        'status', p.status,
        'started_at', p.started_at,
        'started_by', p.started_by,
        'started_by_name', pr.full_name,
        'decided_by', p.decided_by,
        'decided_at', p.decided_at,
        'cancel_reason', p.cancel_reason,
        'note', p.note,
        'item_count', (SELECT count(*) FROM public.stock_count_items i WHERE i.count_id = p.id),
        'difference_count', (
          SELECT count(*) FROM public.stock_count_items i
          WHERE i.count_id = p.id AND i.physical_qty IS NOT NULL AND i.physical_qty <> i.system_qty
        ),
        'total_difference_value', COALESCE((
          SELECT SUM(round((i.physical_qty - i.system_qty) * b.unit_cost))::BIGINT
          FROM public.stock_count_items i
          JOIN public.inventory_batches b ON b.id = i.batch_id
          WHERE i.count_id = p.id AND i.physical_qty IS NOT NULL
        ), 0)
      ) ORDER BY p.started_at DESC, p.id DESC)
      FROM page p
      JOIN public.stock_locations loc ON loc.id = p.location_id
      LEFT JOIN public.profiles pr ON pr.user_id = p.started_by
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'counts', (
      SELECT jsonb_build_object(
        'all', count(*),
        'in_progress', count(*) FILTER (WHERE status = 'IN_PROGRESS'),
        'approved', count(*) FILTER (WHERE status = 'APPROVED'),
        'cancelled', count(*) FILTER (WHERE status = 'CANCELLED')
      )
      FROM location_filtered
    ),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 11. RPC stock_count_get (OWNER/ADMIN).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_count_get(
  p_count_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_count_get';
  v_denial JSONB;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_counts', p_count_id::TEXT, 'MANAGER',
    jsonb_build_object('count_id', p_count_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_count_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', NULL, 'MD02',
      'count_id wajib diisi.', NULL, jsonb_build_object('count_id', p_count_id)
    );
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.stock_counts WHERE id = p_count_id) THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_counts', p_count_id::TEXT, 'MD03',
      'Opname tidak ditemukan.', NULL, jsonb_build_object('count_id', p_count_id)
    );
  END IF;

  SELECT jsonb_build_object(
    'count_id', c.id,
    'doc_number', c.doc_number,
    'location_id', c.location_id,
    'location_code', loc.code,
    'location_name', loc.name,
    'status', c.status,
    'note', c.note,
    'started_by', c.started_by,
    'started_by_name', pr.full_name,
    'started_at', c.started_at,
    'decided_by', c.decided_by,
    'decided_by_name', dec.full_name,
    'decided_at', c.decided_at,
    'cancel_reason', c.cancel_reason,
    'items', COALESCE((
      SELECT jsonb_agg(item ORDER BY item->>'sku', item->>'batch_code')
      FROM (
        SELECT jsonb_build_object(
          'item_id', i.id,
          'batch_id', i.batch_id,
          'batch_code', b.batch_code,
          'product_id', i.product_id,
          'product_name', prod.name,
          'sku', prod.sku,
          'unit_code', u.code,
          'unit_name', u.name,
          'expires_at', b.expires_at,
          'batch_status', b.status,
          'system_qty', i.system_qty,
          'physical_qty', i.physical_qty,
          'difference', CASE WHEN i.physical_qty IS NULL THEN NULL
                             ELSE i.physical_qty - i.system_qty END,
          'reason', i.reason,
          'unit_cost', b.unit_cost
        ) AS item
        FROM public.stock_count_items i
        JOIN public.inventory_batches b ON b.id = i.batch_id
        JOIN public.products prod ON prod.id = i.product_id
        JOIN public.units u ON u.id = prod.base_unit_id
        WHERE i.count_id = c.id
      ) x
    ), '[]'::JSONB),
    'summary', jsonb_build_object(
      'item_count', (SELECT count(*) FROM public.stock_count_items i WHERE i.count_id = c.id),
      'filled_count', (
        SELECT count(*) FROM public.stock_count_items i
        WHERE i.count_id = c.id AND i.physical_qty IS NOT NULL
      ),
      'difference_count', (
        SELECT count(*) FROM public.stock_count_items i
        WHERE i.count_id = c.id AND i.physical_qty IS NOT NULL AND i.physical_qty <> i.system_qty
      ),
      'total_difference_value', COALESCE((
        SELECT SUM(round((i.physical_qty - i.system_qty) * b.unit_cost))::BIGINT
        FROM public.stock_count_items i
        JOIN public.inventory_batches b ON b.id = i.batch_id
        WHERE i.count_id = c.id AND i.physical_qty IS NOT NULL
      ), 0)
    )
  ) INTO v_data
  FROM public.stock_counts c
  JOIN public.stock_locations loc ON loc.id = c.location_id
  LEFT JOIN public.profiles pr ON pr.user_id = c.started_by
  LEFT JOIN public.profiles dec ON dec.user_id = c.decided_by
  WHERE c.id = p_count_id;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 12. ACL: fungsi internal tanpa GRANT klien; enam RPC publik diberi
--     GRANT EXECUTE kepada authenticated (peran ditegakkan di dalam RPC).
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_stock_counts_guard()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_count_items_guard()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_stock_next_opn_number()
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.stock_count_start(TEXT, TEXT, UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_count_start(TEXT, TEXT, UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.stock_count_save(UUID, JSONB)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_count_save(UUID, JSONB) TO authenticated;

REVOKE ALL ON FUNCTION public.stock_count_approve(UUID, UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_count_approve(UUID, UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.stock_count_cancel(UUID, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_count_cancel(UUID, TEXT) TO authenticated;

REVOKE ALL ON FUNCTION public.stock_count_list(TEXT, TEXT, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_count_list(TEXT, TEXT, INTEGER, INTEGER) TO authenticated;

REVOKE ALL ON FUNCTION public.stock_count_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_count_get(UUID) TO authenticated;
