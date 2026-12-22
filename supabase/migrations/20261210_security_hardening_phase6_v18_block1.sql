-- ============================================================================
-- Migration: Security Hardening Phase 6 (Framework v18 - Bloco 1: Banco/RLS)
-- Date: 2026-12-10
-- Description:
--   1. (DB-05 / ATS-02): Cobrir INSERT, UPDATE e DELETE nos 4 triggers de
--      bloqueio de chamados encerrados em tabelas vinculadas.
--   2. (DB-05): Substituir as 6 políticas FOR ALL em public por políticas
--      explícitas separadas (SELECT, INSERT, UPDATE, DELETE).
--   3. (ATS-09 / BCK-11): Bloquear edição por não-gerentes de email_cliente /
--      cliente_email já preenchido em chamados e de taxas unitárias em
--      planilhas_reembolso.
--   4. (ATS-07): Auditar alterações de email_cliente/cliente_email com
--      mascaramento de PII e remover despejo completo to_jsonb(OLD/NEW) em
--      planilhas_reembolso e planilhas_reembolso_itens.
--   5. (STO-03): Remover fallback permissivo na raiz em
--      private.can_access_relatorio_privado() para não-gerentes.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. (DB-05 / ATS-02) Triggers de ciclo de vida cobrindo INSERT, UPDATE e DELETE
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.enforce_linked_chamado_not_closed()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_old_chamado_id uuid;
  v_new_chamado_id uuid;
  v_status text;
BEGIN
  IF (SELECT private.is_gerente()) THEN
    IF TG_OP = 'DELETE' THEN
      RETURN OLD;
    END IF;
    RETURN NEW;
  END IF;

  IF TG_TABLE_NAME = 'log_horas_custos' THEN
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
      v_old_chamado_id := OLD.id_chamado;
    END IF;
    IF TG_OP IN ('INSERT', 'UPDATE') THEN
      v_new_chamado_id := NEW.id_chamado;
    END IF;
  ELSE
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
      v_old_chamado_id := OLD.chamado_id;
    END IF;
    IF TG_OP IN ('INSERT', 'UPDATE') THEN
      v_new_chamado_id := NEW.chamado_id;
    END IF;
  END IF;

  IF v_old_chamado_id IS NOT NULL THEN
    SELECT c.status INTO v_status
    FROM public.chamados c
    WHERE c.id = v_old_chamado_id;

    IF lower(COALESCE(v_status, '')) IN ('finalizado', 'faturado', 'concluido', 'cancelado') THEN
      RAISE EXCEPTION 'Registros vinculados a chamado encerrado nao podem ser alterados ou excluidos por tecnico.' USING ERRCODE = '42501';
    END IF;
  END IF;

  IF v_new_chamado_id IS NOT NULL AND v_new_chamado_id IS DISTINCT FROM v_old_chamado_id THEN
    SELECT c.status INTO v_status
    FROM public.chamados c
    WHERE c.id = v_new_chamado_id;

    IF lower(COALESCE(v_status, '')) IN ('finalizado', 'faturado', 'concluido', 'cancelado') THEN
      RAISE EXCEPTION 'Nao e permitido inserir ou mover registros para um chamado encerrado.' USING ERRCODE = '42501';
    END IF;
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.enforce_linked_chamado_not_closed() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_ats_dias_trabalho_closed_guard ON public.ats_dias_trabalho;
CREATE TRIGGER trg_ats_dias_trabalho_closed_guard
  BEFORE INSERT OR UPDATE OR DELETE ON public.ats_dias_trabalho
  FOR EACH ROW
  EXECUTE FUNCTION private.enforce_linked_chamado_not_closed();

DROP TRIGGER IF EXISTS trg_ats_documentacoes_closed_guard ON public.ats_documentacoes;
CREATE TRIGGER trg_ats_documentacoes_closed_guard
  BEFORE INSERT OR UPDATE OR DELETE ON public.ats_documentacoes
  FOR EACH ROW
  EXECUTE FUNCTION private.enforce_linked_chamado_not_closed();

DROP TRIGGER IF EXISTS trg_log_horas_custos_closed_guard ON public.log_horas_custos;
CREATE TRIGGER trg_log_horas_custos_closed_guard
  BEFORE INSERT OR UPDATE OR DELETE ON public.log_horas_custos
  FOR EACH ROW
  EXECUTE FUNCTION private.enforce_linked_chamado_not_closed();

DROP TRIGGER IF EXISTS trg_planilhas_reembolso_itens_closed_guard ON public.planilhas_reembolso_itens;
CREATE TRIGGER trg_planilhas_reembolso_itens_closed_guard
  BEFORE INSERT OR UPDATE OR DELETE ON public.planilhas_reembolso_itens
  FOR EACH ROW
  EXECUTE FUNCTION private.enforce_linked_chamado_not_closed();

-- ----------------------------------------------------------------------------
-- 2. (DB-05) Substituição das 6 políticas FOR ALL por SELECT / INSERT / UPDATE / DELETE
-- ----------------------------------------------------------------------------

-- 2.1 public.chamados
DROP POLICY IF EXISTS "Chamados: Gestao total para Gerente" ON public.chamados;
DROP POLICY IF EXISTS "Chamados: Gerente SELECT" ON public.chamados;
DROP POLICY IF EXISTS "Chamados: Gerente INSERT" ON public.chamados;
DROP POLICY IF EXISTS "Chamados: Gerente UPDATE" ON public.chamados;
DROP POLICY IF EXISTS "Chamados: Gerente DELETE" ON public.chamados;

CREATE POLICY "Chamados: Gerente SELECT"
  ON public.chamados
  FOR SELECT
  TO authenticated
  USING ((SELECT private.is_gerente()));

CREATE POLICY "Chamados: Gerente INSERT"
  ON public.chamados
  FOR INSERT
  TO authenticated
  WITH CHECK ((SELECT private.is_gerente()));

CREATE POLICY "Chamados: Gerente UPDATE"
  ON public.chamados
  FOR UPDATE
  TO authenticated
  USING ((SELECT private.is_gerente()))
  WITH CHECK ((SELECT private.is_gerente()));

CREATE POLICY "Chamados: Gerente DELETE"
  ON public.chamados
  FOR DELETE
  TO authenticated
  USING ((SELECT private.is_gerente()));

-- 2.2 public.equipamentos
DROP POLICY IF EXISTS "Equipamentos: gestao gerentes" ON public.equipamentos;
DROP POLICY IF EXISTS "Equipamentos: Gerente INSERT" ON public.equipamentos;
DROP POLICY IF EXISTS "Equipamentos: Gerente UPDATE" ON public.equipamentos;
DROP POLICY IF EXISTS "Equipamentos: Gerente DELETE" ON public.equipamentos;

CREATE POLICY "Equipamentos: Gerente INSERT"
  ON public.equipamentos
  FOR INSERT
  TO authenticated
  WITH CHECK ((SELECT private.is_gerente()));

CREATE POLICY "Equipamentos: Gerente UPDATE"
  ON public.equipamentos
  FOR UPDATE
  TO authenticated
  USING ((SELECT private.is_gerente()))
  WITH CHECK ((SELECT private.is_gerente()));

CREATE POLICY "Equipamentos: Gerente DELETE"
  ON public.equipamentos
  FOR DELETE
  TO authenticated
  USING ((SELECT private.is_gerente()));

-- 2.3 public.ats_dias_trabalho
DROP POLICY IF EXISTS "Dias Trabalho: Acesso por chamado ou gerente" ON public.ats_dias_trabalho;
DROP POLICY IF EXISTS "Dias Trabalho: SELECT por chamado ou gerente" ON public.ats_dias_trabalho;
DROP POLICY IF EXISTS "Dias Trabalho: INSERT por chamado ou gerente" ON public.ats_dias_trabalho;
DROP POLICY IF EXISTS "Dias Trabalho: UPDATE por chamado ou gerente" ON public.ats_dias_trabalho;
DROP POLICY IF EXISTS "Dias Trabalho: DELETE por chamado ou gerente" ON public.ats_dias_trabalho;

CREATE POLICY "Dias Trabalho: SELECT por chamado ou gerente"
  ON public.ats_dias_trabalho
  FOR SELECT
  TO authenticated
  USING (
    (SELECT private.can_access_chamado(chamado_id))
    OR ((SELECT private.is_active_staff()) AND (SELECT auth.uid()) = ANY(tecnicos_ids))
  );

CREATE POLICY "Dias Trabalho: INSERT por chamado ou gerente"
  ON public.ats_dias_trabalho
  FOR INSERT
  TO authenticated
  WITH CHECK (
    (SELECT private.can_access_chamado(chamado_id))
    OR ((SELECT private.is_active_staff()) AND (SELECT auth.uid()) = ANY(tecnicos_ids))
  );

CREATE POLICY "Dias Trabalho: UPDATE por chamado ou gerente"
  ON public.ats_dias_trabalho
  FOR UPDATE
  TO authenticated
  USING (
    (SELECT private.can_access_chamado(chamado_id))
    OR ((SELECT private.is_active_staff()) AND (SELECT auth.uid()) = ANY(tecnicos_ids))
  )
  WITH CHECK (
    (SELECT private.can_access_chamado(chamado_id))
    OR ((SELECT private.is_active_staff()) AND (SELECT auth.uid()) = ANY(tecnicos_ids))
  );

CREATE POLICY "Dias Trabalho: DELETE por chamado ou gerente"
  ON public.ats_dias_trabalho
  FOR DELETE
  TO authenticated
  USING (
    (SELECT private.can_access_chamado(chamado_id))
    OR ((SELECT private.is_active_staff()) AND (SELECT auth.uid()) = ANY(tecnicos_ids))
  );

-- 2.4 public.ats_documentacoes
DROP POLICY IF EXISTS "Documentacoes: Acesso por chamado ou gerente" ON public.ats_documentacoes;
DROP POLICY IF EXISTS "Documentacoes: SELECT por chamado ou gerente" ON public.ats_documentacoes;
DROP POLICY IF EXISTS "Documentacoes: INSERT por chamado ou gerente" ON public.ats_documentacoes;
DROP POLICY IF EXISTS "Documentacoes: UPDATE por chamado ou gerente" ON public.ats_documentacoes;
DROP POLICY IF EXISTS "Documentacoes: DELETE por chamado ou gerente" ON public.ats_documentacoes;

CREATE POLICY "Documentacoes: SELECT por chamado ou gerente"
  ON public.ats_documentacoes
  FOR SELECT
  TO authenticated
  USING ((SELECT private.can_access_chamado(chamado_id)));

CREATE POLICY "Documentacoes: INSERT por chamado ou gerente"
  ON public.ats_documentacoes
  FOR INSERT
  TO authenticated
  WITH CHECK ((SELECT private.can_access_chamado(chamado_id)));

CREATE POLICY "Documentacoes: UPDATE por chamado ou gerente"
  ON public.ats_documentacoes
  FOR UPDATE
  TO authenticated
  USING ((SELECT private.can_access_chamado(chamado_id)))
  WITH CHECK ((SELECT private.can_access_chamado(chamado_id)));

CREATE POLICY "Documentacoes: DELETE por chamado ou gerente"
  ON public.ats_documentacoes
  FOR DELETE
  TO authenticated
  USING ((SELECT private.can_access_chamado(chamado_id)));

-- 2.5 public.log_horas_custos
DROP POLICY IF EXISTS "Log Custos: Acesso por chamado ou gerente" ON public.log_horas_custos;
DROP POLICY IF EXISTS "Log Custos: SELECT por chamado ou gerente" ON public.log_horas_custos;
DROP POLICY IF EXISTS "Log Custos: INSERT por chamado ou gerente" ON public.log_horas_custos;
DROP POLICY IF EXISTS "Log Custos: UPDATE por chamado ou gerente" ON public.log_horas_custos;
DROP POLICY IF EXISTS "Log Custos: DELETE por chamado ou gerente" ON public.log_horas_custos;

CREATE POLICY "Log Custos: SELECT por chamado ou gerente"
  ON public.log_horas_custos
  FOR SELECT
  TO authenticated
  USING ((SELECT private.can_access_chamado(id_chamado)));

CREATE POLICY "Log Custos: INSERT por chamado ou gerente"
  ON public.log_horas_custos
  FOR INSERT
  TO authenticated
  WITH CHECK ((SELECT private.can_access_chamado(id_chamado)));

CREATE POLICY "Log Custos: UPDATE por chamado ou gerente"
  ON public.log_horas_custos
  FOR UPDATE
  TO authenticated
  USING ((SELECT private.can_access_chamado(id_chamado)))
  WITH CHECK ((SELECT private.can_access_chamado(id_chamado)));

CREATE POLICY "Log Custos: DELETE por chamado ou gerente"
  ON public.log_horas_custos
  FOR DELETE
  TO authenticated
  USING ((SELECT private.can_access_chamado(id_chamado)));

-- 2.6 public.ats_daily_sequences
DROP POLICY IF EXISTS "Sequences: acesso restrito a gerentes" ON public.ats_daily_sequences;
DROP POLICY IF EXISTS "Sequences: Gerente SELECT" ON public.ats_daily_sequences;
DROP POLICY IF EXISTS "Sequences: Gerente INSERT" ON public.ats_daily_sequences;
DROP POLICY IF EXISTS "Sequences: Gerente UPDATE" ON public.ats_daily_sequences;
DROP POLICY IF EXISTS "Sequences: Gerente DELETE" ON public.ats_daily_sequences;

CREATE POLICY "Sequences: Gerente SELECT"
  ON public.ats_daily_sequences
  FOR SELECT
  TO authenticated
  USING ((SELECT private.is_gerente()));

CREATE POLICY "Sequences: Gerente INSERT"
  ON public.ats_daily_sequences
  FOR INSERT
  TO authenticated
  WITH CHECK ((SELECT private.is_gerente()));

CREATE POLICY "Sequences: Gerente UPDATE"
  ON public.ats_daily_sequences
  FOR UPDATE
  TO authenticated
  USING ((SELECT private.is_gerente()))
  WITH CHECK ((SELECT private.is_gerente()));

CREATE POLICY "Sequences: Gerente DELETE"
  ON public.ats_daily_sequences
  FOR DELETE
  TO authenticated
  USING ((SELECT private.is_gerente()));

-- ----------------------------------------------------------------------------
-- 3. (ATS-09 / BCK-11) Proteção de email_cliente e taxas unitárias de reembolso
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.enforce_chamados_write_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF COALESCE(current_setting('app.bypass_chamados_guard', true), '') = 'on'
     OR ((SELECT auth.uid()) IS NULL AND current_user IN ('postgres', 'supabase_admin')) THEN
    RETURN NEW;
  END IF;

  IF (SELECT private.is_gerente()) THEN
    RETURN NEW;
  END IF;

  IF lower(COALESCE(OLD.status, '')) IN ('finalizado', 'faturado', 'concluido', 'cancelado') THEN
    RAISE EXCEPTION 'Chamado encerrado nao pode ser alterado por tecnico.' USING ERRCODE = '42501';
  END IF;

  -- ATS-09: Técnico só pode preencher email_cliente/cliente_email quando estiver vazio
  IF NULLIF(trim(COALESCE(OLD.email_cliente, '')), '') IS NOT NULL
     AND NEW.email_cliente IS DISTINCT FROM OLD.email_cliente THEN
    RAISE EXCEPTION 'Apenas gerentes podem alterar o e-mail do cliente ja cadastrado.' USING ERRCODE = '42501';
  END IF;

  IF NULLIF(trim(COALESCE(OLD.cliente_email, '')), '') IS NOT NULL
     AND NEW.cliente_email IS DISTINCT FROM OLD.cliente_email THEN
    RAISE EXCEPTION 'Apenas gerentes podem alterar o e-mail do cliente ja cadastrado.' USING ERRCODE = '42501';
  END IF;

  IF NEW.tecnico_id IS DISTINCT FROM OLD.tecnico_id
     OR NEW.id_tecnico IS DISTINCT FROM OLD.id_tecnico
     OR NEW.tecnico2_id IS DISTINCT FROM OLD.tecnico2_id
     OR NEW.tecnico_nome IS DISTINCT FROM OLD.tecnico_nome
     OR NEW.tecnico2_nome IS DISTINCT FROM OLD.tecnico2_nome
     OR NEW.custo_total_gerado IS DISTINCT FROM OLD.custo_total_gerado
     OR NEW.relatorio_custos_json IS DISTINCT FROM OLD.relatorio_custos_json
     OR NEW.relatorio_gerente_enviado IS DISTINCT FROM OLD.relatorio_gerente_enviado
     OR NEW.relatorio_gerente_data IS DISTINCT FROM OLD.relatorio_gerente_data
     OR NEW.taxa_horaria_comercial IS DISTINCT FROM OLD.taxa_horaria_comercial
     OR NEW.taxa_horaria_extra IS DISTINCT FROM OLD.taxa_horaria_extra
     OR NEW.taxa_horaria_especial IS DISTINCT FROM OLD.taxa_horaria_especial
     OR NEW.taxa_km IS DISTINCT FROM OLD.taxa_km
     OR NEW.km_estimado IS DISTINCT FROM OLD.km_estimado
     OR NEW.hora_viagem_estimada IS DISTINCT FROM OLD.hora_viagem_estimada
     OR NEW.valor_estimado_total IS DISTINCT FROM OLD.valor_estimado_total
     OR NEW.aceite_data IS DISTINCT FROM OLD.aceite_data
     OR NEW.termos_aceitos IS DISTINCT FROM OLD.termos_aceitos
     OR NEW.token_url IS DISTINCT FROM OLD.token_url
     OR NEW.numero_ats IS DISTINCT FROM OLD.numero_ats
     OR NEW.comprovante_enviado_em IS DISTINCT FROM OLD.comprovante_enviado_em
     OR NEW.token_expira_em IS DISTINCT FROM OLD.token_expira_em THEN
    RAISE EXCEPTION 'Tecnico nao tem permissao para alterar colunas gerenciais ou financeiras.' USING ERRCODE = '42501';
  END IF;

  IF NEW.status IS DISTINCT FROM OLD.status
     AND lower(COALESCE(NEW.status, '')) NOT IN ('atribuido', 'em_atendimento', 'finalizado') THEN
    RAISE EXCEPTION 'Transicao de status permitida apenas para gerente.' USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.enforce_chamados_write_guard() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.enforce_planilhas_reembolso_write_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF (SELECT auth.uid()) IS NULL AND current_user IN ('postgres', 'supabase_admin') THEN
    RETURN NEW;
  END IF;

  IF (SELECT private.is_gerente()) THEN
    RETURN NEW;
  END IF;

  IF NEW.valor_km IS DISTINCT FROM OLD.valor_km
     OR NEW.valor_km_interno IS DISTINCT FROM OLD.valor_km_interno
     OR NEW.valor_hora_tecnica IS DISTINCT FROM OLD.valor_hora_tecnica
     OR NEW.valor_hora_viagem IS DISTINCT FROM OLD.valor_hora_viagem THEN
    RAISE EXCEPTION 'Apenas gerentes podem alterar taxas unitarias da planilha de reembolso.' USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.enforce_planilhas_reembolso_write_guard() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_planilhas_reembolso_write_guard ON public.planilhas_reembolso;
CREATE TRIGGER trg_planilhas_reembolso_write_guard
  BEFORE UPDATE ON public.planilhas_reembolso
  FOR EACH ROW
  EXECUTE FUNCTION private.enforce_planilhas_reembolso_write_guard();

-- ----------------------------------------------------------------------------
-- 4. (ATS-07) Auditoria imutável com email_cliente e minimização de PII
-- ----------------------------------------------------------------------------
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
  v_record_id := COALESCE(
    CASE WHEN TG_OP = 'DELETE' THEN OLD.id::text ELSE NEW.id::text END,
    ''
  );

  IF TG_TABLE_NAME = 'chamados' THEN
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
         OR NEW.taxa_km IS DISTINCT FROM OLD.taxa_km
         OR NEW.email_cliente IS DISTINCT FROM OLD.email_cliente
         OR NEW.cliente_email IS DISTINCT FROM OLD.cliente_email THEN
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
          'taxa_km', OLD.taxa_km,
          'email_cliente_masked', CASE
            WHEN NULLIF(trim(COALESCE(OLD.email_cliente, '')), '') IS NULL THEN NULL
            ELSE regexp_replace(trim(OLD.email_cliente), '(^.).*(@.*$)', '\1***\2')
          END,
          'cliente_email_masked', CASE
            WHEN NULLIF(trim(COALESCE(OLD.cliente_email, '')), '') IS NULL THEN NULL
            ELSE regexp_replace(trim(OLD.cliente_email), '(^.).*(@.*$)', '\1***\2')
          END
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
          'taxa_km', NEW.taxa_km,
          'email_cliente_masked', CASE
            WHEN NULLIF(trim(COALESCE(NEW.email_cliente, '')), '') IS NULL THEN NULL
            ELSE regexp_replace(trim(NEW.email_cliente), '(^.).*(@.*$)', '\1***\2')
          END,
          'cliente_email_masked', CASE
            WHEN NULLIF(trim(COALESCE(NEW.cliente_email, '')), '') IS NULL THEN NULL
            ELSE regexp_replace(trim(NEW.cliente_email), '(^.).*(@.*$)', '\1***\2')
          END
        );
      END IF;
    END IF;
  ELSIF TG_TABLE_NAME = 'planilhas_reembolso' THEN
    v_should_log := true;
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
      v_old_json := jsonb_build_object(
        'tecnico_id', OLD.tecnico_id,
        'ano', OLD.ano,
        'mes', OLD.mes,
        'status', OLD.status,
        'valor_km', OLD.valor_km,
        'valor_km_interno', OLD.valor_km_interno,
        'valor_hora_tecnica', OLD.valor_hora_tecnica,
        'valor_hora_viagem', OLD.valor_hora_viagem
      );
    END IF;
    IF TG_OP IN ('INSERT', 'UPDATE') THEN
      v_new_json := jsonb_build_object(
        'tecnico_id', NEW.tecnico_id,
        'ano', NEW.ano,
        'mes', NEW.mes,
        'status', NEW.status,
        'valor_km', NEW.valor_km,
        'valor_km_interno', NEW.valor_km_interno,
        'valor_hora_tecnica', NEW.valor_hora_tecnica,
        'valor_hora_viagem', NEW.valor_hora_viagem
      );
    END IF;
  ELSIF TG_TABLE_NAME = 'planilhas_reembolso_itens' THEN
    v_should_log := true;
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
      v_old_json := jsonb_build_object(
        'planilha_id', OLD.planilha_id,
        'tecnico_id', OLD.tecnico_id,
        'chamado_id', OLD.chamado_id,
        'dia', OLD.dia,
        'tipo_atendimento', OLD.tipo_atendimento,
        'total_horas_trabalhadas_min', OLD.total_horas_trabalhadas_min,
        'hora_viagem_min', OLD.hora_viagem_min,
        'km', OLD.km,
        'pedagio', OLD.pedagio,
        'refeicao', OLD.refeicao,
        'pecas', OLD.pecas,
        'outros', OLD.outros
      );
    END IF;
    IF TG_OP IN ('INSERT', 'UPDATE') THEN
      v_new_json := jsonb_build_object(
        'planilha_id', NEW.planilha_id,
        'tecnico_id', NEW.tecnico_id,
        'chamado_id', NEW.chamado_id,
        'dia', NEW.dia,
        'tipo_atendimento', NEW.tipo_atendimento,
        'total_horas_trabalhadas_min', NEW.total_horas_trabalhadas_min,
        'hora_viagem_min', NEW.hora_viagem_min,
        'km', NEW.km,
        'pedagio', NEW.pedagio,
        'refeicao', NEW.refeicao,
        'pecas', NEW.pecas,
        'outros', NEW.outros
      );
    END IF;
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

-- ----------------------------------------------------------------------------
-- 5. (STO-03) Remoção do fallback permissivo na raiz para não-gerentes
-- ----------------------------------------------------------------------------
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

  -- Exige caminho estritamente escopado por chamado_id para perfis não-gerenciais
  v_chamado_id_text := substring(
    COALESCE(p_object_name, '')
    FROM '^(?:relatorios_ats|documentacoes)/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/'
  );

  IF v_chamado_id_text IS NOT NULL THEN
    v_chamado_id := v_chamado_id_text::uuid;
    RETURN (SELECT private.is_tecnico_assigned_to_chamado(v_chamado_id));
  END IF;

  RETURN false;
END;
$function$;

REVOKE ALL ON FUNCTION private.can_access_relatorio_privado(text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.can_access_relatorio_privado(text, text) TO authenticated;

NOTIFY pgrst, 'reload schema';
