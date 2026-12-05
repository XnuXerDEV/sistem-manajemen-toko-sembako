-- ============================================================================
-- 20261205110000_foundation_revoke_recover_anon.sql
-- Pencabutan Hak Akses EXECUTE cashier_session_recover dari PUBLIC & anon
-- Acuan: PRD v0.4 & TDD v1.1 (Tahap 4: Security Defense-in-Depth)
-- ============================================================================

REVOKE ALL ON FUNCTION public.cashier_session_recover(TEXT)
  FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.cashier_session_recover(TEXT)
  TO authenticated;
