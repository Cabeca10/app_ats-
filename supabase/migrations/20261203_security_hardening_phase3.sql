-- ============================================================================
-- Migration: Security Hardening Phase 3
-- Date: 2026-12-03
-- Description:
--   1. Fix ATS-01: Remove app_metadata shortcut in private.is_active_staff() and
--      private.is_gerente(), enforcing ativo = true on public.usuarios.
--   2. Fix ATS-02 / ATS-07 / BCK-11: Enforce state & column write guard triggers
--      on chamados and linked tables, plus append-only public.audit_logs.
--   3. Create private bucket 'relatorios-privados' (10 MB, strict MIME types,
--      authenticated active staff policies only).
--   4. Add comprovante_enviado_em (atomic email lock) and token_expira_em
--      (30-day expiration) to public.chamados, enforced in public RPCs.
-- ============================================================================

-- 1. ATS-01: Strict active-user check in private.is_active_staff() & private.is_gerente()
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
        AND COALESCE(u.ativo, true) = true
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
        AND COALESCE(u.ativo, true) = true
        AND lower(COALESCE(NULLIF(u.role, ''), NULLIF(u.perfil, ''), '')) IN ('gerente', 'gerente_tecnico')
    );
$function$;

-- 2. Columns for atomic email idempotency & 30-day token expiration
ALTER TABLE public.chamados
  ADD COLUMN IF NOT EXISTS comprovante_enviado_em timestamp with time zone;

ALTER TABLE public.chamados
  ADD COLUMN IF NOT EXISTS token_expira_em timestamp with time zone
  DEFAULT (timezone('utc'::text, now()) + interval '30 days');

UPDATE public.chamados
SET token_expira_em = COALESCE(data_envio_link, created_at, criado_em, timezone('utc'::text, now())) + interval '30 days'
WHERE token_expira_em IS NULL;

-- 3. Update public.obter_orcamento_por_token with expiration check
CREATE OR REPLACE FUNCTION public.obter_orcamento_por_token(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_token text := trim(COALESCE(p_token, ''));
  v_row public.chamados%ROWTYPE;
  v_expira_em timestamptz;
  v_expirado boolean := false;
BEGIN
  IF v_token !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    RETURN NULL;
  END IF;

  SELECT *
  INTO v_row
  FROM public.chamados c
  WHERE c.token_url = v_token::uuid
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  v_expira_em := COALESCE(
    v_row.token_expira_em,
    COALESCE(v_row.data_envio_link, v_row.created_at, v_row.criado_em, timezone('utc'::text, now())) + interval '30 days'
  );

  IF COALESCE(v_row.termos_aceitos, false) = false
     AND v_row.status IN ('orcamento_pendente_envio', 'orcamento_enviado')
     AND v_expira_em < timezone('utc'::text, now()) THEN
    v_expirado := true;
    RETURN jsonb_build_object(
      'id', v_row.id,
      'numero_ats', v_row.numero_ats,
      'token_url', v_row.token_url,
      'status', v_row.status,
      'termos_aceitos', false,
      'token_expira_em', v_expira_em,
      'token_expirado', true
    );
  END IF;

  RETURN jsonb_build_object(
    'id', v_row.id,
    'numero_ats', v_row.numero_ats,
    'razao_social', COALESCE(NULLIF(trim(v_row.razao_social), ''), v_row.cliente_razao_social),
    'contato', v_row.contato,
    'cnpj', COALESCE(NULLIF(trim(v_row.cnpj), ''), v_row.cliente_cnpj),
    'inscricao_estadual', COALESCE(NULLIF(trim(v_row.inscricao_estadual), ''), v_row.cliente_ie),
    'telefone', COALESCE(NULLIF(trim(v_row.telefone), ''), v_row.fone),
    'email_cliente', COALESCE(NULLIF(trim(v_row.email_cliente), ''), v_row.cliente_email),
    'cliente_email', COALESCE(NULLIF(trim(v_row.cliente_email), ''), v_row.email_cliente),
    'endereco', COALESCE(NULLIF(trim(v_row.endereco), ''), v_row.cliente_endereco),
    'cidade', v_row.cidade,
    'tipo_atendimento', v_row.tipo_atendimento,
    'fabricante', v_row.fabricante,
    'modelo_maquina', COALESCE(NULLIF(trim(v_row.modelo_maquina), ''), v_row.equipamento_modelo),
    'numero_serie', v_row.numero_serie,
    'defeito_relatado', v_row.defeito_relatado,
    'token_url', v_row.token_url,
    'status', v_row.status,
    'taxa_horaria_comercial', v_row.taxa_horaria_comercial,
    'taxa_horaria_extra', v_row.taxa_horaria_extra,
    'taxa_horaria_especial', v_row.taxa_horaria_especial,
    'taxa_km', v_row.taxa_km,
    'km_estimado', v_row.km_estimado,
    'hora_viagem_estimada', v_row.hora_viagem_estimada,
    'valor_estimado_total', v_row.valor_estimado_total,
    'termos_aceitos', COALESCE(v_row.termos_aceitos, false),
    'aceite_data', v_row.aceite_data,
    'responsavel_aceite_nome', v_row.responsavel_aceite_nome,
    'responsavel_aceite_cargo', v_row.responsavel_aceite_cargo,
    'assinatura_url', v_row.assinatura_url,
    'orcamento_pdf_url', COALESCE(NULLIF(trim(v_row.orcamento_pdf_url), ''), v_row.pdf_url),
    'created_at', COALESCE(v_row.created_at, v_row.criado_em),
    'token_expira_em', v_expira_em,
    'token_expirado', v_expirado
  );
END;
$function$;

-- 4. Update public.aprovar_orcamento_por_token with expiration + guard bypass flag
CREATE OR REPLACE FUNCTION public.aprovar_orcamento_por_token(
  p_token text,
  p_razao_social text DEFAULT NULL::text,
  p_cnpj text DEFAULT NULL::text,
  p_inscricao_estadual text DEFAULT NULL::text,
  p_endereco text DEFAULT NULL::text,
  p_telefone text DEFAULT NULL::text,
  p_cidade text DEFAULT NULL::text,
  p_fabricante text DEFAULT NULL::text,
  p_modelo_maquina text DEFAULT NULL::text,
  p_numero_serie text DEFAULT NULL::text,
  p_defeito_relatado text DEFAULT NULL::text,
  p_responsavel_nome text DEFAULT NULL::text,
  p_responsavel_cargo text DEFAULT NULL::text,
  p_assinatura_url text DEFAULT NULL::text,
  p_orcamento_pdf_url text DEFAULT NULL::text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_token text := lower(trim(COALESCE(p_token, '')));
  v_sig_url text := NULLIF(trim(COALESCE(p_assinatura_url, '')), '');
  v_pdf_url text := NULLIF(trim(COALESCE(p_orcamento_pdf_url, '')), '');
  v_expected_sig_prefix constant text := 'https://wdjoemplqzryixixosvh.supabase.co/storage/v1/object/public/orcamentos/assinaturas/assinatura_';
  v_expected_pdf_prefix constant text := 'https://wdjoemplqzryixixosvh.supabase.co/storage/v1/object/public/orcamentos/pdfs/proposta_';
  v_expira_em timestamptz;
  v_updated integer;
BEGIN
  IF v_token !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    RETURN FALSE;
  END IF;

  IF v_sig_url IS NULL OR lower(split_part(v_sig_url, '?', 1)) <> (v_expected_sig_prefix || v_token || '.png') THEN
    RAISE EXCEPTION 'URL de assinatura invalida para este orcamento.' USING ERRCODE = '22023';
  END IF;

  IF v_pdf_url IS NULL OR lower(split_part(v_pdf_url, '?', 1)) <> (v_expected_pdf_prefix || v_token || '.pdf') THEN
    RAISE EXCEPTION 'URL do PDF da proposta invalida para este orcamento.' USING ERRCODE = '22023';
  END IF;

  SELECT COALESCE(
    token_expira_em,
    COALESCE(data_envio_link, created_at, criado_em, timezone('utc'::text, now())) + interval '30 days'
  )
  INTO v_expira_em
  FROM public.chamados
  WHERE token_url = v_token::uuid
  LIMIT 1;

  IF v_expira_em IS NOT NULL AND v_expira_em < timezone('utc'::text, now()) THEN
    RAISE EXCEPTION 'O link deste orcamento expirou. Solicite um novo envio.' USING ERRCODE = '22023';
  END IF;

  PERFORM set_config('app.bypass_chamados_guard', 'on', true);

  UPDATE public.chamados
  SET
    status = 'aprovado_pendente',
    termos_aceitos = true,
    aceite_data = timezone('utc'::text, now()),
    razao_social = COALESCE(NULLIF(trim(p_razao_social), ''), razao_social),
    cliente_razao_social = COALESCE(NULLIF(trim(p_razao_social), ''), cliente_razao_social),
    cnpj = COALESCE(NULLIF(trim(p_cnpj), ''), cnpj),
    cliente_cnpj = COALESCE(NULLIF(trim(p_cnpj), ''), cliente_cnpj),
    inscricao_estadual = COALESCE(NULLIF(trim(p_inscricao_estadual), ''), inscricao_estadual),
    cliente_ie = COALESCE(NULLIF(trim(p_inscricao_estadual), ''), cliente_ie),
    endereco = COALESCE(NULLIF(trim(p_endereco), ''), endereco),
    cliente_endereco = COALESCE(NULLIF(trim(p_endereco), ''), cliente_endereco),
    telefone = COALESCE(NULLIF(trim(p_telefone), ''), telefone),
    fone = COALESCE(NULLIF(trim(p_telefone), ''), fone),
    cidade = COALESCE(NULLIF(trim(p_cidade), ''), cidade),
    fabricante = COALESCE(NULLIF(trim(p_fabricante), ''), fabricante),
    modelo_maquina = COALESCE(NULLIF(trim(p_modelo_maquina), ''), modelo_maquina),
    equipamento_modelo = COALESCE(NULLIF(trim(p_modelo_maquina), ''), equipamento_modelo),
    numero_serie = COALESCE(NULLIF(trim(p_numero_serie), ''), numero_serie),
    defeito_relatado = COALESCE(NULLIF(trim(p_defeito_relatado), ''), defeito_relatado),
    responsavel_aceite_nome = COALESCE(NULLIF(trim(p_responsavel_nome), ''), responsavel_aceite_nome),
    responsavel_aceite_cargo = COALESCE(NULLIF(trim(p_responsavel_cargo), ''), responsavel_aceite_cargo),
    assinatura_url = v_sig_url,
    orcamento_pdf_url = v_pdf_url,
    pdf_url = v_pdf_url,
    updated_at = timezone('utc'::text, now()),
    atualizado_em = timezone('utc'::text, now())
  WHERE token_url = v_token::uuid
    AND status IN ('orcamento_pendente_envio', 'orcamento_enviado')
    AND COALESCE(termos_aceitos, false) = false;

  GET DIAGNOSTICS v_updated = ROW_COUNT;
  RETURN v_updated > 0;
END;
$function$;

-- 5. ATS-02 / ATS-07: State & column write guard triggers
CREATE OR REPLACE FUNCTION private.enforce_chamados_write_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  -- Bypass controlado exclusivamente por RPCs SECURITY DEFINER internas ou administrador do banco
  IF COALESCE(current_setting('app.bypass_chamados_guard', true), '') = 'on'
     OR (SELECT auth.uid()) IS NULL AND current_user IN ('postgres', 'supabase_admin') THEN
    RETURN NEW;
  END IF;

  IF (SELECT private.is_gerente()) THEN
    RETURN NEW;
  END IF;

  -- Impede tecnico de alterar chamado ja finalizado/faturado/concluido/cancelado
  IF lower(COALESCE(OLD.status, '')) IN ('finalizado', 'faturado', 'concluido', 'cancelado') THEN
    RAISE EXCEPTION 'Chamado encerrado nao pode ser alterado por tecnico.' USING ERRCODE = '42501';
  END IF;

  -- Impede tecnico de alterar colunas gerenciais/restritas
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

  -- Impede tecnico de definir status exclusivos do gerente
  IF NEW.status IS DISTINCT FROM OLD.status
     AND lower(COALESCE(NEW.status, '')) NOT IN ('atribuido', 'em_atendimento', 'finalizado') THEN
    RAISE EXCEPTION 'Transicao de status permitida apenas para gerente.' USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_chamados_write_guard ON public.chamados;
CREATE TRIGGER trg_chamados_write_guard
  BEFORE UPDATE ON public.chamados
  FOR EACH ROW
  EXECUTE FUNCTION private.enforce_chamados_write_guard();

CREATE OR REPLACE FUNCTION private.enforce_linked_chamado_not_closed()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_chamado_id uuid;
  v_status text;
BEGIN
  IF (SELECT private.is_gerente()) THEN
    IF TG_OP = 'DELETE' THEN
      RETURN OLD;
    END IF;
    RETURN NEW;
  END IF;

  IF TG_TABLE_NAME = 'log_horas_custos' THEN
    v_chamado_id := COALESCE(
      CASE WHEN TG_OP = 'DELETE' THEN OLD.id_chamado ELSE NEW.id_chamado END,
      OLD.id_chamado
    );
  ELSE
    v_chamado_id := COALESCE(
      CASE WHEN TG_OP = 'DELETE' THEN OLD.chamado_id ELSE NEW.chamado_id END,
      OLD.chamado_id
    );
  END IF;

  IF v_chamado_id IS NOT NULL THEN
    SELECT c.status INTO v_status
    FROM public.chamados c
    WHERE c.id = v_chamado_id;

    IF lower(COALESCE(v_status, '')) IN ('finalizado', 'faturado', 'concluido', 'cancelado') THEN
      RAISE EXCEPTION 'Registros vinculados a chamado encerrado nao podem ser alterados ou excluidos por tecnico.' USING ERRCODE = '42501';
    END IF;
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_ats_dias_trabalho_closed_guard ON public.ats_dias_trabalho;
CREATE TRIGGER trg_ats_dias_trabalho_closed_guard
  BEFORE UPDATE OR DELETE ON public.ats_dias_trabalho
  FOR EACH ROW
  EXECUTE FUNCTION private.enforce_linked_chamado_not_closed();

DROP TRIGGER IF EXISTS trg_ats_documentacoes_closed_guard ON public.ats_documentacoes;
CREATE TRIGGER trg_ats_documentacoes_closed_guard
  BEFORE UPDATE OR DELETE ON public.ats_documentacoes
  FOR EACH ROW
  EXECUTE FUNCTION private.enforce_linked_chamado_not_closed();

DROP TRIGGER IF EXISTS trg_log_horas_custos_closed_guard ON public.log_horas_custos;
CREATE TRIGGER trg_log_horas_custos_closed_guard
  BEFORE UPDATE OR DELETE ON public.log_horas_custos
  FOR EACH ROW
  EXECUTE FUNCTION private.enforce_linked_chamado_not_closed();

DROP TRIGGER IF EXISTS trg_planilhas_reembolso_itens_closed_guard ON public.planilhas_reembolso_itens;
CREATE TRIGGER trg_planilhas_reembolso_itens_closed_guard
  BEFORE UPDATE OR DELETE ON public.planilhas_reembolso_itens
  FOR EACH ROW
  EXECUTE FUNCTION private.enforce_linked_chamado_not_closed();

-- 6. BCK-11: Immutable append-only audit_logs table + triggers
CREATE TABLE IF NOT EXISTS public.audit_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at timestamp with time zone NOT NULL DEFAULT timezone('utc'::text, now()),
  actor_id uuid,
  action text NOT NULL,
  table_name text NOT NULL,
  record_id text,
  old_data jsonb,
  new_data jsonb
);

ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.audit_logs FROM PUBLIC, anon;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON TABLE public.audit_logs FROM authenticated;
GRANT SELECT ON TABLE public.audit_logs TO authenticated;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'audit_logs' AND policyname = 'AuditLogs: Leitura exclusiva gerente'
  ) THEN
    CREATE POLICY "AuditLogs: Leitura exclusiva gerente"
      ON public.audit_logs
      FOR SELECT
      TO authenticated
      USING ((SELECT private.is_gerente()));
  END IF;
END $$;

CREATE OR REPLACE FUNCTION private.prevent_audit_log_mutation()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
BEGIN
  RAISE EXCEPTION 'audit_logs e uma tabela append-only imutavel.' USING ERRCODE = '42501';
END;
$function$;

DROP TRIGGER IF EXISTS trg_audit_logs_immutable ON public.audit_logs;
CREATE TRIGGER trg_audit_logs_immutable
  BEFORE UPDATE OR DELETE ON public.audit_logs
  FOR EACH ROW
  EXECUTE FUNCTION private.prevent_audit_log_mutation();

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
BEGIN
  IF TG_TABLE_NAME = 'chamados' THEN
    v_record_id := COALESCE(
      CASE WHEN TG_OP = 'DELETE' THEN OLD.id::text ELSE NEW.id::text END,
      ''
    );
    IF TG_OP = 'DELETE' THEN
      v_should_log := true;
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
      END IF;
    END IF;
  ELSE
    v_record_id := COALESCE(
      CASE WHEN TG_OP = 'DELETE' THEN OLD.id::text ELSE NEW.id::text END,
      ''
    );
    v_should_log := true;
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
      CASE WHEN TG_OP IN ('UPDATE', 'DELETE') THEN to_jsonb(OLD) ELSE NULL END,
      CASE WHEN TG_OP IN ('INSERT', 'UPDATE') THEN to_jsonb(NEW) ELSE NULL END
    );
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_audit_chamados ON public.chamados;
CREATE TRIGGER trg_audit_chamados
  AFTER UPDATE OR DELETE ON public.chamados
  FOR EACH ROW
  EXECUTE FUNCTION private.log_critical_audit();

DROP TRIGGER IF EXISTS trg_audit_planilhas_reembolso ON public.planilhas_reembolso;
CREATE TRIGGER trg_audit_planilhas_reembolso
  AFTER INSERT OR UPDATE OR DELETE ON public.planilhas_reembolso
  FOR EACH ROW
  EXECUTE FUNCTION private.log_critical_audit();

DROP TRIGGER IF EXISTS trg_audit_planilhas_reembolso_itens ON public.planilhas_reembolso_itens;
CREATE TRIGGER trg_audit_planilhas_reembolso_itens
  AFTER INSERT OR UPDATE OR DELETE ON public.planilhas_reembolso_itens
  FOR EACH ROW
  EXECUTE FUNCTION private.log_critical_audit();

-- 7. Private bucket 'relatorios-privados' for sensitive internal PDFs & field photos
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'relatorios-privados',
  'relatorios-privados',
  false,
  10485760,
  ARRAY[
    'application/pdf',
    'image/png',
    'image/jpeg',
    'image/webp'
  ]::text[]
)
ON CONFLICT (id) DO UPDATE
SET
  public = false,
  file_size_limit = 10485760,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'storage' AND tablename = 'objects' AND policyname = 'RelatoriosPrivados: Leitura equipe ativa'
  ) THEN
    CREATE POLICY "RelatoriosPrivados: Leitura equipe ativa"
      ON storage.objects
      FOR SELECT
      TO authenticated
      USING (
        bucket_id = 'relatorios-privados'::text
        AND (SELECT private.is_active_staff())
      );
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'storage' AND tablename = 'objects' AND policyname = 'RelatoriosPrivados: Upload equipe ativa'
  ) THEN
    CREATE POLICY "RelatoriosPrivados: Upload equipe ativa"
      ON storage.objects
      FOR INSERT
      TO authenticated
      WITH CHECK (
        bucket_id = 'relatorios-privados'::text
        AND (SELECT private.is_active_staff())
      );
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'storage' AND tablename = 'objects' AND policyname = 'RelatoriosPrivados: Atualizacao equipe ativa'
  ) THEN
    CREATE POLICY "RelatoriosPrivados: Atualizacao equipe ativa"
      ON storage.objects
      FOR UPDATE
      TO authenticated
      USING (
        bucket_id = 'relatorios-privados'::text
        AND (SELECT private.is_active_staff())
      )
      WITH CHECK (
        bucket_id = 'relatorios-privados'::text
        AND (SELECT private.is_active_staff())
      );
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'storage' AND tablename = 'objects' AND policyname = 'RelatoriosPrivados: Exclusao equipe ativa'
  ) THEN
    CREATE POLICY "RelatoriosPrivados: Exclusao equipe ativa"
      ON storage.objects
      FOR DELETE
      TO authenticated
      USING (
        bucket_id = 'relatorios-privados'::text
        AND (SELECT private.is_active_staff())
      );
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';
