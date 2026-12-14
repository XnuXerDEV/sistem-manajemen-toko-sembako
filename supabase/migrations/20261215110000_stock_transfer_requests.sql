-- ============================================================================
-- 20261215110000_stock_transfer_requests.sql
-- Tahap 5b LANGKAH B: RPC permintaan pemindahan dari kasir (database saja).
--
-- Migration ini TIDAK mengubah migration LANGKAH A
-- (20261215100000_stock_transfers.sql). Tabel stock_transfer_requests dan
-- stock_transfer_request_items sudah dibuat di sana; file ini hanya menambah
-- tiga RPC:
--   1. stock_transfer_request_create  (khusus CASHIER)
--   2. stock_transfer_request_list    (OWNER/ADMIN semua; CASHIER miliknya)
--   3. stock_transfer_request_reject  (khusus ADMIN)
-- Persetujuan tetap lewat stock_transfer_create(p_request_id) pada migration
-- LANGKAH A. Mengikuti gaya 5a persis: helper fn_stock_authorize/fn_stock_deny/
-- fn_stock_audit_write, parser fn_stock_parse_*, penomoran
-- fn_stock_next_doc_number('REQ'), idempotensi api_idempotency_reserve/complete,
-- SECURITY DEFINER dengan SET search_path = public, pg_temp, REVOKE/GRANT.
--
-- Kode hasil domain: AUTH1, AUTH2, MD02, MD03, IDE01 (seperti 5a).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. RPC stock_transfer_request_create (hanya CASHIER).
--    OWNER/ADMIN ditolak AUTH2. Produk harus aktif. Tidak mengubah stok.
--    Idempotensi scope 'stock_transfer_request_create': replay mengembalikan
--    hasil lama; key sama dengan payload berbeda -> IDE01.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_transfer_request_create(
  p_items JSONB,
  p_note TEXT DEFAULT NULL,
  p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_transfer_request_create';
  v_scope CONSTANT TEXT := 'stock_transfer_request_create';
  v_denial JSONB;
  v_reservation JSONB;
  v_request_hash TEXT;
  v_actor UUID;
  v_role TEXT;
  v_note TEXT := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_count INTEGER;
  v_item JSONB;
  v_normalized JSONB := '[]'::JSONB;
  v_product_id UUID;
  v_product public.products%ROWTYPE;
  v_unit public.units%ROWTYPE;
  v_quantity_text TEXT;
  v_quantity NUMERIC(18,3);
  v_request_number TEXT;
  v_request_id UUID;
  v_result JSONB;
BEGIN
  -- AUTH1 bila belum login/profil tidak aktif (required 'CASHIER' di helper
  -- hanya menolak bila bukan role aktif; pemeriksaan khusus perannya di bawah).
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_transfer_requests', NULL, 'CASHIER',
    jsonb_build_object('note', p_note)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_role := public.current_user_role();
  IF v_role IS DISTINCT FROM 'CASHIER' THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfer_requests', NULL, 'AUTH2',
      'Hanya CASHIER yang boleh membuat permintaan pemindahan.',
      NULL, jsonb_build_object('attempted_role', v_role)
    );
  END IF;

  IF v_note IS NOT NULL AND length(v_note) > 500 THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfer_requests', NULL, 'MD02',
      'Catatan maksimal 500 karakter.',
      NULL, jsonb_build_object('note_length', length(v_note))
    );
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfer_requests', NULL, 'MD02',
      'p_items harus berupa array.',
      NULL, jsonb_build_object('items_type', jsonb_typeof(p_items))
    );
  END IF;

  v_count := jsonb_array_length(p_items);
  IF v_count < 1 OR v_count > 50 THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfer_requests', NULL, 'MD02',
      'Jumlah item harus 1-50.',
      NULL, jsonb_build_object('count', v_count)
    );
  END IF;

  IF p_idempotency_key IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfer_requests', NULL, 'MD02',
      'idempotency_key wajib diisi.',
      NULL, jsonb_build_object('idempotency_key', p_idempotency_key)
    );
  END IF;

  v_request_hash := md5(jsonb_build_object(
    'items', p_items, 'note', v_note
  )::TEXT);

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
        v_action, 'stock_transfer_requests', NULL, 'MD02',
        'Setiap item harus berupa objek.',
        NULL, jsonb_build_object('item', v_item)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    v_product_id := public.fn_stock_parse_uuid(v_item->>'product_id');
    IF v_product_id IS NULL THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfer_requests', NULL, 'MD02',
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
        v_action, 'stock_transfer_requests', NULL, 'MD02',
        'Produk yang sama tidak boleh muncul lebih dari satu kali.',
        NULL, jsonb_build_object('product_id', v_product_id)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    SELECT * INTO v_product FROM public.products WHERE id = v_product_id;
    IF NOT FOUND THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfer_requests', NULL, 'MD03',
        'Produk tidak ditemukan.', NULL, jsonb_build_object('product_id', v_product_id)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    IF NOT v_product.is_active THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfer_requests', NULL, 'MD02',
        'Produk tidak aktif.', NULL, jsonb_build_object('product_id', v_product_id)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    SELECT * INTO v_unit FROM public.units WHERE id = v_product.base_unit_id;
    IF NOT FOUND THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfer_requests', NULL, 'MD03',
        'Satuan dasar produk tidak ditemukan.',
        NULL, jsonb_build_object('product_id', v_product_id)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    v_quantity_text := btrim(COALESCE(v_item->>'quantity', ''));
    IF v_quantity_text !~ '^[0-9]{1,15}(\.[0-9]{1,3})?$' THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfer_requests', NULL, 'MD02',
        'Kuantitas harus lebih dari 0 dan maksimal tiga angka desimal.',
        NULL, jsonb_build_object('product_id', v_product_id, 'quantity', v_item->>'quantity')
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
    v_quantity := public.fn_stock_parse_numeric(v_quantity_text);
    IF v_quantity IS NULL OR v_quantity <= 0 OR v_quantity <> round(v_quantity, 3) THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfer_requests', NULL, 'MD02',
        'Kuantitas harus lebih dari 0 dan maksimal tiga angka desimal.',
        NULL, jsonb_build_object('product_id', v_product_id, 'quantity', v_item->>'quantity')
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;
    IF NOT v_unit.allow_fraction AND v_quantity <> trunc(v_quantity) THEN
      v_denial := public.fn_stock_deny(
        v_action, 'stock_transfer_requests', NULL, 'MD02',
        'Kuantitas pecahan tidak diizinkan untuk satuan dasar ini.',
        NULL, jsonb_build_object('product_id', v_product_id, 'quantity', v_quantity, 'unit_code', v_unit.code)
      );
      PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 400, v_denial);
      RETURN v_denial;
    END IF;

    v_normalized := v_normalized || jsonb_build_array(jsonb_build_object(
      'product_id', v_product_id,
      'quantity', v_quantity
    ));
  END LOOP;

  -- Fase tulis: header permintaan dan baris-barisnya (stok tidak diubah).
  v_request_number := public.fn_stock_next_doc_number('REQ');

  INSERT INTO public.stock_transfer_requests (
    request_number, requested_by, note, status
  ) VALUES (
    v_request_number, v_actor, v_note, 'PENDING'
  ) RETURNING id INTO v_request_id;

  FOR v_item IN SELECT value FROM jsonb_array_elements(v_normalized)
  LOOP
    INSERT INTO public.stock_transfer_request_items (request_id, product_id, quantity)
    VALUES (
      v_request_id,
      (v_item->>'product_id')::UUID,
      (v_item->>'quantity')::NUMERIC
    );
  END LOOP;

  v_result := public.fn_foundation_result_ok(jsonb_build_object(
    'request_id', v_request_id,
    'request_number', v_request_number,
    'status', 'PENDING',
    'note', v_note,
    'items', v_normalized,
    'item_count', v_count,
    'idempotency_key', p_idempotency_key
  ));

  PERFORM public.fn_stock_audit_write(
    v_action, 'stock_transfer_requests', v_request_id::TEXT, 'SUCCESS',
    NULL,
    jsonb_build_object(
      'request_number', v_request_number,
      'status', 'PENDING',
      'item_count', v_count,
      'items', v_normalized
    ),
    v_note
  );

  PERFORM public.api_idempotency_complete(v_scope, p_idempotency_key, 200, v_result);
  RETURN v_result;
END;
$$;

-- ---------------------------------------------------------------------------
-- 2. RPC stock_transfer_request_list.
--    OWNER/ADMIN melihat semua permintaan; CASHIER hanya miliknya sendiri.
--    `counts` dihitung atas himpunan yang boleh dilihat peran pemanggil
--    (tanpa filter p_status) untuk lencana status pada UI.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_transfer_request_list(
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
  v_action CONSTANT TEXT := 'stock_transfer_request_list';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT;
  v_status TEXT := upper(btrim(COALESCE(p_status, '')));
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_transfer_requests', NULL, 'CASHIER',
    jsonb_build_object('status', p_status, 'limit', p_limit, 'offset', p_offset)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_role := public.current_user_role();
  IF v_role NOT IN ('OWNER', 'ADMIN', 'CASHIER') THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfer_requests', NULL, 'AUTH2',
      'Peran tidak diizinkan membaca permintaan pemindahan.',
      NULL, jsonb_build_object('attempted_role', v_role)
    );
  END IF;

  IF v_status NOT IN ('ALL', 'PENDING', 'APPROVED', 'REJECTED') THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfer_requests', NULL, 'MD02',
      'Status harus ALL, PENDING, APPROVED, atau REJECTED.',
      NULL, jsonb_build_object('status', p_status)
    );
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfer_requests', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.',
      NULL, jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  WITH visible AS (
    SELECT r.*
    FROM public.stock_transfer_requests r
    WHERE v_role IN ('OWNER', 'ADMIN') OR r.requested_by = v_actor
  ),
  filtered AS (
    SELECT * FROM visible
    WHERE v_status = 'ALL' OR status = v_status
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY created_at DESC, id DESC
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'request_id', p.id,
        'request_number', p.request_number,
        'requested_by', p.requested_by,
        'requested_by_name', req.full_name,
        'note', p.note,
        'status', p.status,
        'decision_reason', p.decision_reason,
        'decided_by', p.decided_by,
        'decided_by_name', dec.full_name,
        'decided_at', p.decided_at,
        'transfer_id', p.transfer_id,
        'transfer_doc_number', tr.doc_number,
        'created_at', p.created_at,
        'item_count', (SELECT count(*) FROM public.stock_transfer_request_items ri WHERE ri.request_id = p.id),
        'items', COALESCE((
          SELECT jsonb_agg(jsonb_build_object(
            'product_id', ri.product_id,
            'product_name', prod.name,
            'sku', prod.sku,
            'quantity', ri.quantity,
            'unit_code', u.code,
            'unit_name', u.name
          ) ORDER BY prod.sku, prod.id)
          FROM public.stock_transfer_request_items ri
          JOIN public.products prod ON prod.id = ri.product_id
          JOIN public.units u ON u.id = prod.base_unit_id
          WHERE ri.request_id = p.id
        ), '[]'::JSONB)
      ) ORDER BY p.created_at DESC, p.id DESC)
      FROM page p
      LEFT JOIN public.profiles req ON req.user_id = p.requested_by
      LEFT JOIN public.profiles dec ON dec.user_id = p.decided_by
      LEFT JOIN public.stock_transfers tr ON tr.id = p.transfer_id
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'counts', (
      SELECT jsonb_build_object(
        'all', count(*),
        'pending', count(*) FILTER (WHERE status = 'PENDING'),
        'approved', count(*) FILTER (WHERE status = 'APPROVED'),
        'rejected', count(*) FILTER (WHERE status = 'REJECTED')
      )
      FROM visible
    ),
    'limit', p_limit,
    'offset', p_offset,
    'status', v_status
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- 3. RPC stock_transfer_request_reject (hanya ADMIN).
--    Alasan wajib minimal 3 karakter. Permintaan harus PENDING; menjadi
--    REJECTED dengan decided_by/decided_at/decision_reason. Stok tidak berubah.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_transfer_request_reject(
  p_request_id UUID,
  p_reason TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'stock_transfer_request_reject';
  v_denial JSONB;
  v_reason TEXT := NULLIF(btrim(COALESCE(p_reason, '')), '');
  v_req public.stock_transfer_requests%ROWTYPE;
  v_new public.stock_transfer_requests%ROWTYPE;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'stock_transfer_requests', p_request_id::TEXT, 'ADMIN',
    jsonb_build_object('request_id', p_request_id, 'reason', p_reason)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_request_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfer_requests', NULL, 'MD02',
      'request_id wajib diisi.', NULL, jsonb_build_object('request_id', p_request_id)
    );
  END IF;

  IF v_reason IS NULL OR length(v_reason) < 3 THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfer_requests', p_request_id::TEXT, 'MD02',
      'Alasan penolakan wajib diisi minimal 3 karakter.',
      NULL, jsonb_build_object('request_id', p_request_id, 'reason', p_reason), p_reason
    );
  END IF;

  SELECT * INTO v_req FROM public.stock_transfer_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfer_requests', p_request_id::TEXT, 'MD03',
      'Permintaan tidak ditemukan.',
      NULL, jsonb_build_object('request_id', p_request_id), v_reason
    );
  END IF;

  IF v_req.status <> 'PENDING' THEN
    RETURN public.fn_stock_deny(
      v_action, 'stock_transfer_requests', p_request_id::TEXT, 'MD02',
      'Permintaan sudah diproses.',
      to_jsonb(v_req),
      jsonb_build_object('request_id', p_request_id, 'status', v_req.status),
      v_reason
    );
  END IF;

  UPDATE public.stock_transfer_requests
  SET status = 'REJECTED', decided_by = auth.uid(), decided_at = now(), decision_reason = v_reason
  WHERE id = p_request_id AND status = 'PENDING'
  RETURNING * INTO v_new;

  PERFORM public.fn_stock_audit_write(
    v_action, 'stock_transfer_requests', p_request_id::TEXT, 'SUCCESS',
    to_jsonb(v_req),
    to_jsonb(v_new),
    v_reason
  );

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'request_id', v_new.id,
    'request_number', v_new.request_number,
    'status', v_new.status,
    'decision_reason', v_new.decision_reason,
    'decided_by', v_new.decided_by,
    'decided_at', v_new.decided_at
  ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 4. ACL ketiga RPC: REVOKE ALL lalu GRANT EXECUTE kepada authenticated.
--    Otorisasi per peran ditegakkan di dalam RPC lewat fn_stock_authorize.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.stock_transfer_request_create(JSONB, TEXT, UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_transfer_request_create(JSONB, TEXT, UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.stock_transfer_request_list(TEXT, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_transfer_request_list(TEXT, INTEGER, INTEGER) TO authenticated;

REVOKE ALL ON FUNCTION public.stock_transfer_request_reject(UUID, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.stock_transfer_request_reject(UUID, TEXT) TO authenticated;
