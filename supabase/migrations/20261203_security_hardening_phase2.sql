-- ============================================================================
-- Migration: Security Hardening Phase 2
-- Date: 2026-12-03
-- Description:
--   1. Restrict public listing (SELECT) on bucket 'orcamentos' to active staff.
--   2. Enforce file size limit (10 MB) and MIME allowlist on bucket 'orcamentos'.
--   3. Prevent anonymous PDF overwrites by requiring token_url in pdf path and
--      removing anonymous UPDATE policy on storage.objects.
--   4. Restrict public.obter_orcamento_por_token to an explicit field allowlist.
--   5. Validate Supabase Storage origin + token_url in aprovar_orcamento_por_token.
-- ============================================================================

-- 1. Bucket 'orcamentos': file size limit (10 MB) & MIME allowlist
UPDATE storage.buckets
SET
  file_size_limit = 10485760,
  allowed_mime_types = ARRAY[
    'image/png',
    'image/jpeg',
    'image/webp',
    'application/pdf'
  ]::text[]
WHERE id = 'orcamentos';

-- 2. Close public SELECT listing on 'orcamentos' and remove anon UPDATE
DROP POLICY IF EXISTS "Orcamentos: Leitura publica de assets" ON storage.objects;
DROP POLICY IF EXISTS "Leitura orcamentos seguro" ON storage.objects;
CREATE POLICY "Leitura orcamentos seguro"
  ON storage.objects
  FOR SELECT
  TO authenticated
  USING (
    bucket_id = 'orcamentos'::text
    AND (SELECT private.is_active_staff())
  );

DROP POLICY IF EXISTS "Orcamentos: Atualizacao anonima validada" ON storage.objects;

-- 3. Restrict anonymous uploads to assinaturas/assinatura_<token>.png and pdfs/proposta_<token>.pdf
CREATE OR REPLACE FUNCTION private.can_anon_upload_orcamento_asset(p_object_name text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT
    CASE
      WHEN p_object_name ~ '^assinaturas/assinatura_[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\.png$' THEN
        EXISTS (
          SELECT 1
          FROM public.chamados c
          WHERE c.token_url = substring(p_object_name FROM '^assinaturas/assinatura_([0-9a-fA-F-]{36})\.png$')::uuid
            AND c.status IN ('orcamento_pendente_envio', 'orcamento_enviado')
            AND COALESCE(c.termos_aceitos, false) = false
        )
      WHEN p_object_name ~ '^pdfs/proposta_[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\.pdf$' THEN
        EXISTS (
          SELECT 1
          FROM public.chamados c
          WHERE c.token_url = substring(p_object_name FROM '^pdfs/proposta_([0-9a-fA-F-]{36})\.pdf$')::uuid
            AND c.status IN ('orcamento_pendente_envio', 'orcamento_enviado')
            AND COALESCE(c.termos_aceitos, false) = false
        )
      ELSE false
    END;
$function$;

-- 4. Explicit allowlist in public.obter_orcamento_por_token
CREATE OR REPLACE FUNCTION public.obter_orcamento_por_token(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_token text := trim(COALESCE(p_token, ''));
  v_chamado jsonb;
BEGIN
  IF v_token !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    RETURN NULL;
  END IF;

  SELECT jsonb_build_object(
    'id', c.id,
    'numero_ats', c.numero_ats,
    'razao_social', COALESCE(NULLIF(trim(c.razao_social), ''), c.cliente_razao_social),
    'contato', c.contato,
    'cnpj', COALESCE(NULLIF(trim(c.cnpj), ''), c.cliente_cnpj),
    'inscricao_estadual', COALESCE(NULLIF(trim(c.inscricao_estadual), ''), c.cliente_ie),
    'telefone', COALESCE(NULLIF(trim(c.telefone), ''), c.fone),
    'email_cliente', COALESCE(NULLIF(trim(c.email_cliente), ''), c.cliente_email),
    'cliente_email', COALESCE(NULLIF(trim(c.cliente_email), ''), c.email_cliente),
    'endereco', COALESCE(NULLIF(trim(c.endereco), ''), c.cliente_endereco),
    'cidade', c.cidade,
    'tipo_atendimento', c.tipo_atendimento,
    'fabricante', c.fabricante,
    'modelo_maquina', COALESCE(NULLIF(trim(c.modelo_maquina), ''), c.equipamento_modelo),
    'numero_serie', c.numero_serie,
    'defeito_relatado', c.defeito_relatado,
    'token_url', c.token_url,
    'status', c.status,
    'taxa_horaria_comercial', c.taxa_horaria_comercial,
    'taxa_horaria_extra', c.taxa_horaria_extra,
    'taxa_horaria_especial', c.taxa_horaria_especial,
    'taxa_km', c.taxa_km,
    'km_estimado', c.km_estimado,
    'hora_viagem_estimada', c.hora_viagem_estimada,
    'valor_estimado_total', c.valor_estimado_total,
    'termos_aceitos', COALESCE(c.termos_aceitos, false),
    'aceite_data', c.aceite_data,
    'responsavel_aceite_nome', c.responsavel_aceite_nome,
    'responsavel_aceite_cargo', c.responsavel_aceite_cargo,
    'assinatura_url', c.assinatura_url,
    'orcamento_pdf_url', COALESCE(NULLIF(trim(c.orcamento_pdf_url), ''), c.pdf_url),
    'created_at', COALESCE(c.created_at, c.criado_em)
  )
  INTO v_chamado
  FROM public.chamados c
  WHERE c.token_url = v_token::uuid
  LIMIT 1;

  RETURN v_chamado;
END;
$function$;

-- 5. Strict Storage URL + token validation in public.aprovar_orcamento_por_token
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

NOTIFY pgrst, 'reload schema';
