-- ============================================================================
-- supabase/migrations/20261228100000_cashier_history_visibility.sql
-- Tahap 8c-1 tahap 4: KASIR melihat penjualan SEMUA penjual dalam 7 hari
-- terakhir (tanggal kalender WIB: hari ini dan 6 hari sebelumnya), tanpa data
-- biaya/HPP/laba. Hak aksi TIDAK berubah: kasir tetap hanya boleh meretur/
-- membatalkan penjualan miliknya sendiri (RPC aksi tidak disentuh).
--
-- CREATE OR REPLACE (tanda tangan & ACL sama) untuk 6 RPC baca:
--   - sale_list: non-manajer bebas penjual (tanpa filter kepemilikan),
--     p_from di-clamp ke hari ini-6, p_to di-clamp ke hari ini; filter
--     p_customer_id/p_cashier_user_id boleh dipakai; kunci lama + return_status
--     + returned_total_amount dipertahankan; tanpa cogs_amount/gross_profit.
--   - sale_get: kasir boleh detail penjualan siapa pun bila sold_at dalam 7 hari;
--     di luar batas -> AUTH2; tanpa kunci biaya.
--   - sale_return_list / sale_return_get: kasir melihat retur semua penjual bila
--     tanggal penjualan ASAL (sales.sold_at) dalam 7 hari (aturan 7 hari yang
--     sudah dipakai fungsi ini); tanpa loss_amount/alokasi/HPP.
--   - sale_void_list / sale_void_get: kasir melihat pembatalan semua penjual bila
--     tanggal penjualan ASAL (sales.sold_at) dalam 7 hari (aturan 7 hari yang
--     sudah dipakai fungsi ini); tanpa data biaya.
-- Semua fungsi tetap SECURITY DEFINER, search_path = public, pg_temp.
-- ============================================================================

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
    IF (v_sale.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE < v_today - 6 THEN
      RETURN public.fn_stock_deny(
        v_action, 'sale_returns', p_return_id::TEXT, 'AUTH2',
        'Kasir hanya boleh melihat retur penjualan dalam 7 hari terakhir.', NULL,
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
           OR (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE >= v_today - 6)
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

CREATE OR REPLACE FUNCTION public.sale_void_get(
  p_void_id UUID DEFAULT NULL,
  p_cashier_session_id UUID DEFAULT NULL,
  p_epoch BIGINT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_action CONSTANT TEXT := 'sale_void_get';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_is_manager BOOLEAN := v_role IN ('OWNER', 'ADMIN');
  v_today DATE := (clock_timestamp() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_void public.sale_voids%ROWTYPE;
  v_sale public.sales%ROWTYPE;
  v_voided_by_name TEXT;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sale_voids', p_void_id::TEXT, 'CASHIER',
    jsonb_build_object('void_id', p_void_id)
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  v_denial := public.fn_cash_cashier_assert(
    p_cashier_session_id, p_epoch, v_action, NULL
  );
  IF v_denial IS NOT NULL THEN RETURN v_denial; END IF;

  IF p_void_id IS NULL THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_voids', NULL, 'MD02',
      'void_id wajib diisi.', NULL, jsonb_build_object('void_id', p_void_id)
    );
  END IF;

  SELECT * INTO v_void FROM public.sale_voids WHERE id = p_void_id;
  IF NOT FOUND THEN
    RETURN public.fn_stock_deny(
      v_action, 'sale_voids', p_void_id::TEXT, 'MD03',
      'Pembatalan penjualan tidak ditemukan.', NULL,
      jsonb_build_object('void_id', p_void_id)
    );
  END IF;

  SELECT * INTO v_sale FROM public.sales WHERE id = v_void.sale_id;
  IF NOT v_is_manager THEN
    IF (v_sale.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE < v_today - 6 THEN
      RETURN public.fn_stock_deny(
        v_action, 'sale_voids', p_void_id::TEXT, 'AUTH2',
        'Kasir hanya boleh melihat pembatalan penjualan dalam 7 hari terakhir.',
        NULL, jsonb_build_object('void_id', p_void_id, 'role', v_role)
      );
    END IF;
  END IF;

  SELECT full_name INTO v_voided_by_name
  FROM public.profiles WHERE user_id = v_void.voided_by;

  RETURN public.fn_foundation_result_ok(jsonb_build_object(
    'void_id', v_void.id,
    'void_number', v_void.void_number,
    'sale_id', v_void.sale_id,
    'sale_number', v_sale.sale_number,
    'sold_at', v_sale.sold_at,
    'voided_at', v_void.voided_at,
    'voided_by', v_void.voided_by,
    'voided_by_name', v_voided_by_name,
    'reason', v_void.reason,
    'total_final', v_void.total_final,
    'cash_refund', v_void.cash_refund,
    'non_cash_refund', v_void.non_cash_refund,
    'non_cash_refund_qris', v_sale.qris_amount,
    'non_cash_refund_transfer', v_sale.transfer_amount,
    'credit_cancelled', v_void.credit_cancelled,
    'cash_session_id', v_void.cash_session_id,
    'has_approval', v_void.approval_id IS NOT NULL
  ));
END;
$$;

CREATE OR REPLACE FUNCTION public.sale_void_list(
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
  v_action CONSTANT TEXT := 'sale_void_list';
  v_denial JSONB;
  v_actor UUID := auth.uid();
  v_role TEXT := public.current_user_role();
  v_is_manager BOOLEAN := v_role IN ('OWNER', 'ADMIN');
  v_today DATE := (clock_timestamp() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_data JSONB;
BEGIN
  v_denial := public.fn_stock_authorize(
    v_action, 'sale_voids', NULL, 'CASHIER',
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
      v_action, 'sale_voids', NULL, 'MD02',
      'limit harus 1-200 dan offset harus >= 0.', NULL,
      jsonb_build_object('limit', p_limit, 'offset', p_offset)
    );
  END IF;

  WITH filtered AS (
    SELECT sv.*, s.sale_number, s.cashier_user_id, s.sold_at,
           pr.full_name AS voided_by_name
    FROM public.sale_voids sv
    JOIN public.sales s ON s.id = sv.sale_id
    JOIN public.profiles pr ON pr.user_id = sv.voided_by
    WHERE (p_sale_id IS NULL OR sv.sale_id = p_sale_id)
      AND (p_from IS NULL
           OR (sv.voided_at AT TIME ZONE 'Asia/Jakarta')::DATE >= p_from)
      AND (p_to IS NULL
           OR (sv.voided_at AT TIME ZONE 'Asia/Jakarta')::DATE <= p_to)
      AND (v_is_manager
           OR (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE >= v_today - 6)
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY voided_at DESC, id DESC
    LIMIT p_limit OFFSET p_offset
  )
  SELECT jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(j || jsonb_build_object(
        'non_cash_refund_qris', s.qris_amount,
        'non_cash_refund_transfer', s.transfer_amount
      ))
      FROM page pg
      JOIN public.sales s ON s.id = pg.sale_id
      CROSS JOIN LATERAL (
        SELECT jsonb_build_object(
          'void_id', pg.id,
          'void_number', pg.void_number,
          'sale_id', pg.sale_id,
          'sale_number', pg.sale_number,
          'voided_at', pg.voided_at,
          'voided_by', pg.voided_by,
          'voided_by_name', pg.voided_by_name,
          'reason', pg.reason,
          'total_final', pg.total_final,
          'cash_refund', pg.cash_refund,
          'non_cash_refund', pg.non_cash_refund,
          'credit_cancelled', pg.credit_cancelled,
          'cash_session_id', pg.cash_session_id,
          'has_approval', pg.approval_id IS NOT NULL
        ) AS j
      ) x
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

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
    IF (v_sale.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE
          < (now() AT TIME ZONE 'Asia/Jakarta')::DATE - 6 THEN
      RETURN public.fn_stock_deny(
        v_action, 'sales', p_sale_id::TEXT, 'AUTH2',
        'Kasir hanya boleh melihat penjualan dalam 7 hari terakhir.',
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
    'void_number', sv.void_number,
    'voided_at', sv.voided_at,
    'void_reason', sv.reason,
    'voided_by', sv.voided_by,
    'voided_by_name', vp.full_name,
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
  LEFT JOIN public.sale_voids sv ON sv.sale_id = s.id
  LEFT JOIN public.profiles vp ON vp.user_id = sv.voided_by
  WHERE s.id = p_sale_id;

  IF NOT v_is_manager THEN
    v_data := v_data - 'gross_profit';
  END IF;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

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
  v_today DATE := (clock_timestamp() AT TIME ZONE 'Asia/Jakarta')::DATE;
  v_from DATE;
  v_to DATE;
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

  IF v_is_manager THEN
    v_from := p_from;
    v_to := p_to;
  ELSE
    v_from := GREATEST(COALESCE(p_from, v_today - 6), v_today - 6);
    v_to := LEAST(COALESCE(p_to, v_today), v_today);
  END IF;

  -- return_total per sale_item: jumlah qty retur kumulatif per baris.
  -- Ditulis sekali per halaman (join pada page yang sudah dibatasi limit),
  -- tidak per baris dalam jsonb_agg (hindari N+1).
  WITH filtered AS (
    SELECT s.*,
           sv.id AS void_id,
           sv.void_number,
           sv.voided_at,
           sv.reason AS void_reason,
           sv.voided_by,
           vp.full_name AS voided_by_name
    FROM public.sales s
    LEFT JOIN public.sale_voids sv ON sv.sale_id = s.id
    LEFT JOIN public.profiles vp ON vp.user_id = sv.voided_by
    WHERE (v_from IS NULL OR (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE >= v_from)
      AND (v_to IS NULL OR (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE <= v_to)
      AND (p_customer_id IS NULL OR s.customer_id = p_customer_id)
      AND (p_cashier_user_id IS NULL OR s.cashier_user_id = p_cashier_user_id)
  ),
  page AS (
    SELECT * FROM filtered
    ORDER BY sold_at DESC, id DESC
    LIMIT p_limit OFFSET p_offset
  ),
  item_returns AS (
    SELECT si.id AS sale_item_id,
           COALESCE(SUM(sri.quantity), 0)::NUMERIC AS returned_qty
    FROM public.sale_items si
    JOIN page p ON p.id = si.sale_id
    LEFT JOIN public.sale_return_items sri ON sri.sale_item_id = si.id
    GROUP BY si.id
  ),
  sale_return_totals AS (
    SELECT s.id AS sale_id,
           CASE WHEN COUNT(sr.id) = 0 THEN NULL
                ELSE COALESCE(SUM(sr.refund_total), 0)::BIGINT END AS returned_total_amount,
           CASE
             WHEN NOT EXISTS (
               SELECT 1 FROM public.sale_returns sr2 WHERE sr2.sale_id = s.id
             ) THEN 'NONE'
             WHEN NOT EXISTS (
               SELECT 1 FROM public.sale_items si2
               WHERE si2.sale_id = s.id
                 AND si2.quantity > COALESCE((
                   SELECT SUM(sri2.quantity) FROM public.sale_return_items sri2
                   WHERE sri2.sale_item_id = si2.id
                 ), 0)
             ) THEN 'FULL'
             ELSE 'PARTIAL'
           END AS return_status
    FROM public.sales s
    JOIN page p ON p.id = s.id
    LEFT JOIN public.sale_returns sr ON sr.sale_id = s.id
    GROUP BY s.id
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
          'void_number', pg.void_number,
          'voided_at', pg.voided_at,
          'void_reason', pg.void_reason,
          'voided_by', pg.voided_by,
          'voided_by_name', pg.voided_by_name,
          'receivable_remaining', (
            SELECT r.original_amount - r.paid_total - r.returned_total
            FROM public.receivables r WHERE r.sale_id = pg.id
          ),
          'return_status', rt.return_status,
          'returned_total_amount', rt.returned_total_amount,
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
      LEFT JOIN sale_return_totals rt ON rt.sale_id = pg.id
    ), '[]'::JSONB),
    'total', (SELECT count(*) FROM filtered),
    'limit', p_limit,
    'offset', p_offset
  ) INTO v_data;

  RETURN public.fn_foundation_result_ok(v_data);
END;
$$;

-- ---------------------------------------------------------------------------
-- ACL: tidak berubah, hanya authenticated yang boleh memanggil RPC baca.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.sale_return_get(UUID, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_return_get(UUID, UUID, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_return_list(
  UUID, DATE, DATE, INTEGER, INTEGER, UUID, BIGINT
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_return_list(
  UUID, DATE, DATE, INTEGER, INTEGER, UUID, BIGINT
) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_void_get(UUID, UUID, BIGINT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_void_get(UUID, UUID, BIGINT) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_void_list(
  UUID, DATE, DATE, INTEGER, INTEGER, UUID, BIGINT
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_void_list(
  UUID, DATE, DATE, INTEGER, INTEGER, UUID, BIGINT
) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_get(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_get(UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.sale_list(DATE, DATE, UUID, UUID, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_list(DATE, DATE, UUID, UUID, INTEGER, INTEGER)
  TO authenticated;
