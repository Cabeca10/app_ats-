-- ============================================================================
-- Migration: Security Hardening Phase 4 (DB-01 & DB-04 Hygiene)
-- Date: 2026-12-03
-- Description:
--   1. Revoke unnecessary EXECUTE privileges from PUBLIC/anon/authenticated on
--      internal trigger functions in schema private.
--   2. Revoke TRUNCATE on all public tables from PUBLIC, anon, and authenticated.
-- ============================================================================

REVOKE ALL ON FUNCTION private.enforce_chamados_write_guard() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.enforce_linked_chamado_not_closed() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.log_critical_audit() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.prevent_audit_log_mutation() FROM PUBLIC, anon, authenticated;

-- Keep anon EXECUTE on can_anon_upload_orcamento_asset (required by storage.objects INSERT policy)
REVOKE EXECUTE ON FUNCTION private.can_anon_upload_orcamento_asset(text) FROM PUBLIC;

-- Remove TRUNCATE privilege from application roles on all public tables
REVOKE TRUNCATE ON ALL TABLES IN SCHEMA public FROM PUBLIC, anon, authenticated;

NOTIFY pgrst, 'reload schema';
