-- ============================================================================
-- supabase/migrations/20261227100000_sale_list_return_status.sql
-- Tahap 8c-1: tambah return_status (+returned_total_amount opsional) pada
-- sale_list, tanpa mengubah migration lama.
--
-- CREATE OR REPLACE FUNCTION public.sale_list(DATE, DATE, UUID, UUID,
--   INTEGER, INTEGER) RETURNS JSONB
-- Tanda tangan sama persis dengan versi 20261225100000_sale_voids.sql.
-- Setiap item daftar tambah kolom:
--   - return_status: 'NONE' | 'PARTIAL' | 'FULL' (logika sama persis
--     sale_get di migration void).
--   - returned_total_amount: total nominal diretur (opsional, NULL bila NONE).
-- Agregat ditulis sekali per halaman lewat CTE (tanpa N+1 per baris).
-- Kasir tetap hanya lihat miliknya dan tanpa kunci biaya (cogs/gross_profit).
-- ACL, filter, urutan, limit, offset, dan semua kunci lama dipertahankan.
-- SECURITY DEFINER, search_path = public, pg_temp.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. sale_list (CREATE OR REPLACE, tanda tangan sama): tambah return_status
--    dan returned_total_amount per item.
-- ---------------------------------------------------------------------------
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
    WHERE CASE WHEN v_is_manager THEN
      (p_from IS NULL OR (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE >= p_from)
      AND (p_to IS NULL OR (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE <= p_to)
      AND (p_customer_id IS NULL OR s.customer_id = p_customer_id)
      AND (p_cashier_user_id IS NULL OR s.cashier_user_id = p_cashier_user_id)
    ELSE
      s.cashier_user_id = v_actor
      AND (s.sold_at AT TIME ZONE 'Asia/Jakarta')::DATE
          >= (now() AT TIME ZONE 'Asia/Jakarta')::DATE - 6
    END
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
-- 2. ACL: fungsi publik ke authenticated (tidak mengubah kunci lama lain).
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.sale_list(DATE, DATE, UUID, UUID, INTEGER, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sale_list(DATE, DATE, UUID, UUID, INTEGER, INTEGER)
  TO authenticated;
