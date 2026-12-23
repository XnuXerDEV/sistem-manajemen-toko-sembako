-- ============================================================================
-- 20261229100000_purchase_return_read_manager.sql
-- Tahap 8c-2 tahap 3: baca retur supplier untuk OWNER dan ADMIN.
--
-- Masalah: `purchase_return_get` dan `purchase_return_list` memakai peran
-- minimum 'ADMIN' di `fn_stock_authorize`, sehingga OWNER ditolak AUTH2 saat
-- membuka daftar/detail retur. Pembuatan retur (`purchase_return_preview`,
-- `purchase_return_create`) tetap ADMIN saja.
--
-- Perubahan: `CREATE OR REPLACE` dengan tanda tangan SAMA untuk
-- `purchase_return_get(UUID)` dan `purchase_return_list(UUID, DATE, DATE,
-- INTEGER, INTEGER)`, isi disalin persis dari
-- `20261226100000_supplier_returns.sql`, HANYA peran minimum pada
-- `fn_stock_authorize` yang berubah 'ADMIN' -> 'MANAGER' (OWNER atau ADMIN).
--
-- ACL tetap: REVOKE ALL dari PUBLIC/anon/authenticated/service_role lalu
-- GRANT EXECUTE kepada authenticated. `SECURITY DEFINER`,
-- `SET search_path = public, pg_temp`. Tidak mengubah data atau fungsi lain.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. RPC purchase_return_get (OWNER/ADMIN).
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
    v_action, 'purchase_returns', p_return_id::TEXT, 'MANAGER',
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
-- 2. RPC purchase_return_list (OWNER/ADMIN).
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
    v_action, 'purchase_returns', NULL, 'MANAGER',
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
-- 3. ACL: tanda tangan sama seperti migration 20261226100000; hanya
--    authenticated yang boleh memanggil RPC (peran ditegakkan di dalam).
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.purchase_return_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.purchase_return_get(UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.purchase_return_list(UUID, DATE, DATE, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.purchase_return_list(UUID, DATE, DATE, INTEGER, INTEGER) TO authenticated;
