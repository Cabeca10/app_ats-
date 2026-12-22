-- ==============================================================================
-- Migration: Aprovação Interna (Gerente) e Chamado em Local (Técnico)
-- Projeto: Pmach ATS Digital
-- ==============================================================================

-- 1. Novas colunas em public.chamados
ALTER TABLE public.chamados
  ADD COLUMN IF NOT EXISTS aprovacao_interna boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS aprovado_por_gerente_id uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS aprovado_por_gerente_nome text NULL,
  ADD COLUMN IF NOT EXISTS aprovado_internamente_em timestamptz NULL,
  ADD COLUMN IF NOT EXISTS origem_abertura text NOT NULL DEFAULT 'gerente';

-- 2. Atualiza private.enforce_chamados_write_guard() para proteger as novas colunas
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
     OR NEW.token_expira_em IS DISTINCT FROM OLD.token_expira_em
     OR NEW.aprovacao_interna IS DISTINCT FROM OLD.aprovacao_interna
     OR NEW.aprovado_por_gerente_id IS DISTINCT FROM OLD.aprovado_por_gerente_id
     OR NEW.aprovado_por_gerente_nome IS DISTINCT FROM OLD.aprovado_por_gerente_nome
     OR NEW.aprovado_internamente_em IS DISTINCT FROM OLD.aprovado_internamente_em
     OR NEW.origem_abertura IS DISTINCT FROM OLD.origem_abertura THEN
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

-- 3. RPC segura para Técnico abrir Chamado em Local (campo) sem chamado prévio do gerente
CREATE OR REPLACE FUNCTION public.criar_chamado_em_local(
  p_razao_social text,
  p_contato text DEFAULT NULL,
  p_telefone text DEFAULT NULL,
  p_email_cliente text DEFAULT NULL,
  p_cidade text DEFAULT NULL,
  p_endereco text DEFAULT NULL,
  p_fabricante text DEFAULT NULL,
  p_modelo_maquina text DEFAULT NULL,
  p_numero_serie text DEFAULT NULL,
  p_defeito_relatado text DEFAULT NULL,
  p_tipo_atendimento text DEFAULT 'MANUTENÇÃO'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_tecnico_nome text;
  v_email text;
  v_tipo text;
  v_chamado public.chamados%ROWTYPE;
BEGIN
  IF v_uid IS NULL OR NOT (SELECT private.is_active_staff()) THEN
    RAISE EXCEPTION 'Acesso negado: apenas equipe tecnica ativa pode abrir chamado em local.' USING ERRCODE = '42501';
  END IF;

  IF NULLIF(trim(COALESCE(p_razao_social, '')), '') IS NULL THEN
    RAISE EXCEPTION 'Informe a Razao Social / Cliente para abrir o chamado.' USING ERRCODE = '22023';
  END IF;

  SELECT t.nome
    INTO v_tecnico_nome
    FROM public.tecnicos t
   WHERE t.id = v_uid OR t.user_id = v_uid
   LIMIT 1;

  IF NULLIF(trim(COALESCE(v_tecnico_nome, '')), '') IS NULL THEN
    SELECT COALESCE(
             NULLIF(trim(u.raw_user_meta_data->>'nome'), ''),
             NULLIF(trim(u.raw_user_meta_data->>'full_name'), ''),
             split_part(COALESCE(u.email, 'Tecnico'), '@', 1)
           )
      INTO v_tecnico_nome
      FROM auth.users u
     WHERE u.id = v_uid;
  END IF;

  v_tecnico_nome := COALESCE(NULLIF(trim(v_tecnico_nome), ''), 'Técnico');
  v_email := NULLIF(trim(COALESCE(p_email_cliente, '')), '');
  v_tipo := CASE
    WHEN upper(trim(COALESCE(p_tipo_atendimento, ''))) IN ('SERV. ENG.', 'MANUTENÇÃO', 'INSTALAÇÃO', 'GARANTIA')
      THEN upper(trim(p_tipo_atendimento))
    ELSE 'MANUTENÇÃO'
  END;

  INSERT INTO public.chamados (
    id,
    numero_ats,
    razao_social,
    contato,
    telefone,
    email_cliente,
    cliente_email,
    cidade,
    endereco,
    fabricante,
    modelo_maquina,
    numero_serie,
    defeito_relatado,
    tipo_atendimento,
    token_url,
    status,
    taxa_horaria_comercial,
    taxa_horaria_extra,
    taxa_horaria_especial,
    taxa_km,
    termos_aceitos,
    aprovacao_interna,
    aprovado_internamente_em,
    origem_abertura,
    tecnico_id,
    id_tecnico,
    tecnico_nome
  ) VALUES (
    gen_random_uuid(),
    NULL,
    trim(p_razao_social),
    COALESCE(NULLIF(trim(COALESCE(p_contato, '')), ''), trim(p_razao_social)),
    NULLIF(trim(COALESCE(p_telefone, '')), ''),
    v_email,
    v_email,
    NULLIF(trim(COALESCE(p_cidade, '')), ''),
    NULLIF(trim(COALESCE(p_endereco, '')), ''),
    NULLIF(trim(COALESCE(p_fabricante, '')), ''),
    NULLIF(trim(COALESCE(p_modelo_maquina, '')), ''),
    NULLIF(trim(COALESCE(p_numero_serie, '')), ''),
    NULLIF(trim(COALESCE(p_defeito_relatado, '')), ''),
    v_tipo,
    gen_random_uuid()::text,
    'em_atendimento',
    306.00,
    459.00,
    612.00,
    3.20,
    false,
    true,
    timezone('utc'::text, now()),
    'tecnico_campo',
    v_uid,
    v_uid,
    v_tecnico_nome
  )
  RETURNING * INTO v_chamado;

  RETURN to_jsonb(v_chamado);
END;
$function$;

REVOKE ALL ON FUNCTION public.criar_chamado_em_local(
  text, text, text, text, text, text, text, text, text, text, text
) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.criar_chamado_em_local(
  text, text, text, text, text, text, text, text, text, text, text
) TO authenticated;
