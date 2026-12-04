-- ============================================================================
-- Migration: Security Hardening Phase 5 (Isolation & PII Minimization)
-- Date: 2026-12-03
-- Description:
--   1. Require u.ativo IS TRUE explicitly in is_active_staff() & is_gerente().
--   2. Isolate 'relatorios-privados' by chamado_id for technicians via
--      private.can_access_relatorio_privado(object_name, op), preserving
--      read compatibility for legacy un-scoped files.
--   3. Minimize PII stored in public.audit_logs by logging only critical
--      status/financial/assignment fields instead of full row JSON.
-- ============================================================================

-- 1. Require ativo IS TRUE explicitly (reject NULL)
CREATE OR REPLACE FUNCTION private.is_active_staff()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT
    (SELECT auth.uid()) IS NOT NULL
    AND EXISTS (
      SELECT 1
      FROM public.usuarios u
      WHERE u.id = (SELECT auth.uid())
        AND u.ativo IS TRUE
        AND lower(COALESCE(NULLIF(u.role, ''), NULLIF(u.perfil, ''), '')) IN ('gerente', 'gerente_tecnico', 'tecnico')
    );
$function$;

CREATE OR REPLACE FUNCTION private.is_gerente()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT
    (SELECT auth.uid()) IS NOT NULL
    AND EXISTS (
      SELECT 1
      FROM public.usuarios u
      WHERE u.id = (SELECT auth.uid())
        AND u.ativo IS TRUE
        AND lower(COALESCE(NULLIF(u.role, ''), NULLIF(u.perfil, ''), '')) IN ('gerente', 'gerente_tecnico')
    );
$function$;

-- 2. Technician-to-chamado assignment check & Storage access helper
CREATE OR REPLACE FUNCTION private.is_tecnico_assigned_to_chamado(p_chamado_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT
    p_chamado_id IS NOT NULL
    AND (SELECT auth.uid()) IS NOT NULL
    AND (
      EXISTS (
        SELECT 1
        FROM public.chamados c
        WHERE c.id = p_chamado_id
          AND (
            c.tecnico_id = (SELECT auth.uid())
            OR c.id_tecnico = (SELECT auth.uid())
            OR c.tecnico2_id = (SELECT auth.uid())
          )
      )
      OR EXISTS (
        SELECT 1
        FROM public.ats_dias_trabalho d
        WHERE d.chamado_id = p_chamado_id
          AND d.tecnicos_ids @> ARRAY[(SELECT auth.uid())]
      )
    );
$function$;

CREATE OR REPLACE FUNCTION private.can_access_relatorio_privado(p_object_name text, p_operation text)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_chamado_id_text text;
  v_chamado_id uuid;
BEGIN
  IF NOT (SELECT private.is_active_staff()) THEN
    RETURN false;
  END IF;

  IF (SELECT private.is_gerente()) THEN
    RETURN true;
  END IF;

  -- Novos arquivos scoped por chamado_id: relatorios_ats/<uuid>/... ou documentacoes/<uuid>/...
  v_chamado_id_text := substring(
    COALESCE(p_object_name, '')
    FROM '^(?:relatorios_ats|documentacoes)/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/'
  );

  IF v_chamado_id_text IS NOT NULL THEN
    v_chamado_id := v_chamado_id_text::uuid;
    RETURN (SELECT private.is_tecnico_assigned_to_chamado(v_chamado_id));
  END IF;

  -- Compatibilidade retroativa somente leitura para arquivos historicos sem pasta <chamado_id>/
  IF upper(COALESCE(p_operation, '')) = 'SELECT'
     AND p_object_name ~ '^(relatorios_ats|documentacoes)/[^/]+$' THEN
    RETURN true;
  END IF;

  RETURN false;
END;
$function$;

REVOKE ALL ON FUNCTION private.is_tecnico_assigned_to_chamado(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.can_access_relatorio_privado(text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.can_access_relatorio_privado(text, text) TO authenticated;

DROP POLICY IF EXISTS "RelatoriosPrivados: Leitura equipe ativa" ON storage.objects;
CREATE POLICY "RelatoriosPrivados: Leitura equipe ativa"
  ON storage.objects
  FOR SELECT
  TO authenticated
  USING (
    bucket_id = 'relatorios-privados'::text
    AND (SELECT private.can_access_relatorio_privado(name, 'SELECT'))
  );

DROP POLICY IF EXISTS "RelatoriosPrivados: Upload equipe ativa" ON storage.objects;
CREATE POLICY "RelatoriosPrivados: Upload equipe ativa"
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'relatorios-privados'::text
    AND (SELECT private.can_access_relatorio_privado(name, 'INSERT'))
  );

DROP POLICY IF EXISTS "RelatoriosPrivados: Atualizacao equipe ativa" ON storage.objects;
CREATE POLICY "RelatoriosPrivados: Atualizacao equipe ativa"
  ON storage.objects
  FOR UPDATE
  TO authenticated
  USING (
    bucket_id = 'relatorios-privados'::text
    AND (SELECT private.can_access_relatorio_privado(name, 'UPDATE'))
  )
  WITH CHECK (
    bucket_id = 'relatorios-privados'::text
    AND (SELECT private.can_access_relatorio_privado(name, 'UPDATE'))
  );

DROP POLICY IF EXISTS "RelatoriosPrivados: Exclusao equipe ativa" ON storage.objects;
CREATE POLICY "RelatoriosPrivados: Exclusao equipe ativa"
  ON storage.objects
  FOR DELETE
  TO authenticated
  USING (
    bucket_id = 'relatorios-privados'::text
    AND (SELECT private.can_access_relatorio_privado(name, 'DELETE'))
  );

-- 3. Minimize PII in public.audit_logs
CREATE OR REPLACE FUNCTION private.log_critical_audit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := (SELECT auth.uid());
  v_action text := TG_OP;
  v_record_id text;
  v_should_log boolean := false;
  v_old_json jsonb := NULL;
  v_new_json jsonb := NULL;
BEGIN
  IF TG_TABLE_NAME = 'chamados' THEN
    v_record_id := COALESCE(
      CASE WHEN TG_OP = 'DELETE' THEN OLD.id::text ELSE NEW.id::text END,
      ''
    );
    IF TG_OP = 'DELETE' THEN
      v_should_log := true;
      v_old_json := jsonb_build_object(
        'numero_ats', OLD.numero_ats,
        'status', OLD.status,
        'custo_total_gerado', OLD.custo_total_gerado,
        'valor_estimado_total', OLD.valor_estimado_total,
        'tecnico_id', OLD.tecnico_id,
        'tecnico2_id', OLD.tecnico2_id
      );
    ELSIF TG_OP = 'UPDATE' THEN
      IF NEW.status IS DISTINCT FROM OLD.status
         OR NEW.custo_total_gerado IS DISTINCT FROM OLD.custo_total_gerado
         OR NEW.relatorio_custos_json IS DISTINCT FROM OLD.relatorio_custos_json
         OR NEW.valor_estimado_total IS DISTINCT FROM OLD.valor_estimado_total
         OR NEW.taxa_horaria_comercial IS DISTINCT FROM OLD.taxa_horaria_comercial
         OR NEW.taxa_horaria_extra IS DISTINCT FROM OLD.taxa_horaria_extra
         OR NEW.taxa_horaria_especial IS DISTINCT FROM OLD.taxa_horaria_especial
         OR NEW.taxa_km IS DISTINCT FROM OLD.taxa_km THEN
        v_should_log := true;
        IF OLD.status = 'finalizado' AND NEW.status IS DISTINCT FROM OLD.status THEN
          v_action := 'REOPEN_CHAMADO';
        END IF;
        v_old_json := jsonb_build_object(
          'numero_ats', OLD.numero_ats,
          'status', OLD.status,
          'custo_total_gerado', OLD.custo_total_gerado,
          'relatorio_custos_json', OLD.relatorio_custos_json,
          'valor_estimado_total', OLD.valor_estimado_total,
          'taxa_horaria_comercial', OLD.taxa_horaria_comercial,
          'taxa_horaria_extra', OLD.taxa_horaria_extra,
          'taxa_horaria_especial', OLD.taxa_horaria_especial,
          'taxa_km', OLD.taxa_km
        );
        v_new_json := jsonb_build_object(
          'numero_ats', NEW.numero_ats,
          'status', NEW.status,
          'custo_total_gerado', NEW.custo_total_gerado,
          'relatorio_custos_json', NEW.relatorio_custos_json,
          'valor_estimado_total', NEW.valor_estimado_total,
          'taxa_horaria_comercial', NEW.taxa_horaria_comercial,
          'taxa_horaria_extra', NEW.taxa_horaria_extra,
          'taxa_horaria_especial', NEW.taxa_horaria_especial,
          'taxa_km', NEW.taxa_km
        );
      END IF;
    END IF;
  ELSE
    v_record_id := COALESCE(
      CASE WHEN TG_OP = 'DELETE' THEN OLD.id::text ELSE NEW.id::text END,
      ''
    );
    v_should_log := true;
    v_old_json := CASE WHEN TG_OP IN ('UPDATE', 'DELETE') THEN to_jsonb(OLD) ELSE NULL END;
    v_new_json := CASE WHEN TG_OP IN ('INSERT', 'UPDATE') THEN to_jsonb(NEW) ELSE NULL END;
  END IF;

  IF v_should_log THEN
    INSERT INTO public.audit_logs (
      actor_id,
      action,
      table_name,
      record_id,
      old_data,
      new_data
    ) VALUES (
      v_actor,
      v_action,
      TG_TABLE_NAME,
      v_record_id,
      v_old_json,
      v_new_json
    );
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.log_critical_audit() FROM PUBLIC, anon, authenticated;

NOTIFY pgrst, 'reload schema';
