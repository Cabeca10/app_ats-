-- ==============================================================================
-- Migration: Corrige criar_chamado_em_local (usa public.usuarios e gera numero_ats)
-- ==============================================================================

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
  v_hoje date := (timezone('America/Sao_Paulo', now()))::date;
  v_prefixo text;
  v_max_existente int := 0;
  v_seq int;
  v_numero_ats text;
  v_chamado public.chamados%ROWTYPE;
BEGIN
  IF v_uid IS NULL OR NOT (SELECT private.is_active_staff()) THEN
    RAISE EXCEPTION 'Acesso negado: apenas equipe tecnica ativa pode abrir chamado em local.' USING ERRCODE = '42501';
  END IF;

  IF NULLIF(trim(COALESCE(p_razao_social, '')), '') IS NULL THEN
    RAISE EXCEPTION 'Informe a Razao Social / Cliente para abrir o chamado.' USING ERRCODE = '22023';
  END IF;

  SELECT u.nome
    INTO v_tecnico_nome
    FROM public.usuarios u
   WHERE u.id = v_uid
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

  v_prefixo := 'ATS-' || to_char(v_hoje, 'YYYYMMDD') || '-';

  SELECT COALESCE(MAX((substring(c.numero_ats FROM '^ATS-[0-9]{8}-([0-9]+)$'))::int), 0)
    INTO v_max_existente
    FROM public.chamados c
   WHERE c.numero_ats LIKE v_prefixo || '%';

  INSERT INTO public.ats_daily_sequences (dia, ultimo_sequencial, updated_at)
  VALUES (v_hoje, v_max_existente + 1, timezone('utc'::text, now()))
  ON CONFLICT (dia) DO UPDATE
  SET ultimo_sequencial = GREATEST(public.ats_daily_sequences.ultimo_sequencial, v_max_existente) + 1,
      updated_at = timezone('utc'::text, now())
  RETURNING ultimo_sequencial INTO v_seq;

  v_numero_ats := v_prefixo || lpad(v_seq::text, 3, '0');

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
    v_numero_ats,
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
