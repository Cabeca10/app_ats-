-- ==============================================================================
-- Migration: Security Hardening (RLS, Private Schema Helpers, RPCs & Storage)
-- Projeto: Pmach ATS Serviços
-- ==============================================================================

-- 1. Schema privado não exposto pelo PostgREST Data API para helpers RLS
CREATE SCHEMA IF NOT EXISTS private;

REVOKE ALL ON SCHEMA private FROM PUBLIC;
GRANT USAGE ON SCHEMA private TO anon, authenticated;

-- 2. Índices de performance para predicados RLS
CREATE INDEX IF NOT EXISTS idx_chamados_id_tecnico
  ON public.chamados (id_tecnico)
  WHERE id_tecnico IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_chamados_tecnico2_id
  ON public.chamados (tecnico2_id)
  WHERE tecnico2_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_ats_dias_trabalho_chamado_id
  ON public.ats_dias_trabalho (chamado_id);

CREATE INDEX IF NOT EXISTS idx_ats_dias_trabalho_tecnicos_ids
  ON public.ats_dias_trabalho USING gin (tecnicos_ids);

-- 3. Funções auxiliares SECURITY DEFINER em schema privado (sem user_metadata)
CREATE OR REPLACE FUNCTION private.is_gerente()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT
    (SELECT auth.uid()) IS NOT NULL
    AND (
      EXISTS (
        SELECT 1
        FROM public.usuarios u
        WHERE u.id = (SELECT auth.uid())
          AND COALESCE(u.ativo, true) = true
          AND lower(COALESCE(NULLIF(u.role, ''), NULLIF(u.perfil, ''), '')) IN ('gerente', 'gerente_tecnico')
      )
      OR lower(COALESCE((SELECT auth.jwt()) -> 'app_metadata' ->> 'role', '')) IN ('gerente', 'gerente_tecnico')
    );
$$;

CREATE OR REPLACE FUNCTION private.is_active_staff()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT
    (SELECT auth.uid()) IS NOT NULL
    AND (
      EXISTS (
        SELECT 1
        FROM public.usuarios u
        WHERE u.id = (SELECT auth.uid())
          AND COALESCE(u.ativo, true) = true
          AND lower(COALESCE(NULLIF(u.role, ''), NULLIF(u.perfil, ''), '')) IN ('gerente', 'gerente_tecnico', 'tecnico')
      )
      OR lower(COALESCE((SELECT auth.jwt()) -> 'app_metadata' ->> 'role', '')) IN ('gerente', 'gerente_tecnico', 'tecnico')
    );
$$;

CREATE OR REPLACE FUNCTION private.is_tecnico_in_dias(p_chamado_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT
    (SELECT auth.uid()) IS NOT NULL
    AND EXISTS (
      SELECT 1
      FROM public.ats_dias_trabalho d
      WHERE d.chamado_id = p_chamado_id
        AND (SELECT auth.uid()) = ANY(d.tecnicos_ids)
    );
$$;

CREATE OR REPLACE FUNCTION private.can_access_chamado(p_chamado_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT
    private.is_gerente()
    OR (
      private.is_active_staff()
      AND EXISTS (
        SELECT 1
        FROM public.chamados c
        WHERE c.id = p_chamado_id
          AND (
            c.tecnico_id = (SELECT auth.uid())
            OR c.id_tecnico = (SELECT auth.uid())
            OR c.tecnico2_id = (SELECT auth.uid())
            OR EXISTS (
              SELECT 1
              FROM public.ats_dias_trabalho d
              WHERE d.chamado_id = c.id
                AND (SELECT auth.uid()) = ANY(d.tecnicos_ids)
            )
          )
      )
    );
$$;

CREATE OR REPLACE FUNCTION private.can_anon_upload_orcamento_asset(p_object_name text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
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
      WHEN p_object_name ~ '^pdfs/proposta_[A-Za-z0-9_-]+\.pdf$' THEN
        EXISTS (
          SELECT 1
          FROM public.chamados c
          WHERE ('pdfs/proposta_' || regexp_replace(COALESCE(c.numero_ats, ''), '[^a-zA-Z0-9_-]', '_', 'g') || '.pdf') = p_object_name
            AND c.status IN ('orcamento_pendente_envio', 'orcamento_enviado')
            AND COALESCE(c.termos_aceitos, false) = false
        )
      ELSE false
    END;
$$;

REVOKE ALL ON FUNCTION private.is_gerente() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.is_active_staff() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.is_tecnico_in_dias(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.can_access_chamado(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.can_anon_upload_orcamento_asset(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION private.is_gerente() TO authenticated;
GRANT EXECUTE ON FUNCTION private.is_active_staff() TO authenticated;
GRANT EXECUTE ON FUNCTION private.is_tecnico_in_dias(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.can_access_chamado(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.can_anon_upload_orcamento_asset(text) TO anon, authenticated;

-- 4. Revogar privilégios diretos desnecessários de 'anon' nas tabelas internas
REVOKE ALL ON TABLE public.usuarios FROM anon;
REVOKE ALL ON TABLE public.chamados FROM anon;
REVOKE ALL ON TABLE public.equipamentos FROM anon;
REVOKE ALL ON TABLE public.ats_dias_trabalho FROM anon;
REVOKE ALL ON TABLE public.ats_documentacoes FROM anon;
REVOKE ALL ON TABLE public.log_horas_custos FROM anon;
REVOKE ALL ON TABLE public.ats_daily_sequences FROM anon, authenticated;
REVOKE ALL ON TABLE public.planilhas_reembolso FROM anon;
REVOKE ALL ON TABLE public.planilhas_reembolso_itens FROM anon;

-- 5. Hardening de public.usuarios (fim do auto-cadastro e escalada de cargo)
ALTER TABLE public.usuarios ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Acesso seguro usuarios" ON public.usuarios;
DROP POLICY IF EXISTS "Apenas Gerentes alteram cargos" ON public.usuarios;
DROP POLICY IF EXISTS "Permissao leitura usuarios" ON public.usuarios;
DROP POLICY IF EXISTS "Usuarios: leitura equipe ativa ou proprio" ON public.usuarios;
DROP POLICY IF EXISTS "Usuarios: gestao restrita a gerentes" ON public.usuarios;
DROP POLICY IF EXISTS "Usuarios: insercao restrita a gerentes" ON public.usuarios;
DROP POLICY IF EXISTS "Usuarios: atualizacao restrita a gerentes" ON public.usuarios;
DROP POLICY IF EXISTS "Usuarios: exclusao restrita a gerentes" ON public.usuarios;

CREATE POLICY "Usuarios: leitura equipe ativa ou proprio"
  ON public.usuarios
  FOR SELECT
  TO authenticated
  USING (
    id = (SELECT auth.uid())
    OR (SELECT private.is_active_staff())
  );

CREATE POLICY "Usuarios: insercao restrita a gerentes"
  ON public.usuarios
  FOR INSERT
  TO authenticated
  WITH CHECK ((SELECT private.is_gerente()));

CREATE POLICY "Usuarios: atualizacao restrita a gerentes"
  ON public.usuarios
  FOR UPDATE
  TO authenticated
  USING ((SELECT private.is_gerente()))
  WITH CHECK ((SELECT private.is_gerente()));

CREATE POLICY "Usuarios: exclusao restrita a gerentes"
  ON public.usuarios
  FOR DELETE
  TO authenticated
  USING ((SELECT private.is_gerente()));

-- 6. Hardening de public.chamados (remove policies permissivas e acesso anon direto)
ALTER TABLE public.chamados ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Clientes acessam e aprovam via token" ON public.chamados;
DROP POLICY IF EXISTS "Clientes acessam orcamento via token" ON public.chamados;
DROP POLICY IF EXISTS "Clientes aprovam orcamento via token" ON public.chamados;
DROP POLICY IF EXISTS "Gerente tem acesso total aos chamados" ON public.chamados;
DROP POLICY IF EXISTS "Gerentes criam e gerenciam chamados" ON public.chamados;
DROP POLICY IF EXISTS "Gerentes veem todos os chamados" ON public.chamados;
DROP POLICY IF EXISTS "Tecnicos atualizam chamados por tecnico_id" ON public.chamados;
DROP POLICY IF EXISTS "Tecnicos veem chamados por tecnico_id" ON public.chamados;
DROP POLICY IF EXISTS "Tecnicos veem seus chamados atribuidos" ON public.chamados;
DROP POLICY IF EXISTS "Permissao total para usuarios autenticados" ON public.chamados;
DROP POLICY IF EXISTS "Leitura publica de orcamento por token" ON public.chamados;
DROP POLICY IF EXISTS "Atualizacao publica de orcamento por token" ON public.chamados;
DROP POLICY IF EXISTS "Chamados: Gestao total para Gerente" ON public.chamados;
DROP POLICY IF EXISTS "Chamados: Leitura para Tecnicos alocados ou envolvidos" ON public.chamados;
DROP POLICY IF EXISTS "Chamados: Atualizacao para Tecnicos alocados ou envolvidos" ON public.chamados;
DROP POLICY IF EXISTS "Chamados: Insercao para Tecnicos autenticados" ON public.chamados;

CREATE POLICY "Chamados: Gestao total para Gerente"
  ON public.chamados
  FOR ALL
  TO authenticated
  USING ((SELECT private.is_gerente()))
  WITH CHECK ((SELECT private.is_gerente()));

CREATE POLICY "Chamados: Leitura para Tecnicos alocados ou envolvidos"
  ON public.chamados
  FOR SELECT
  TO authenticated
  USING (
    (SELECT private.is_active_staff())
    AND (
      tecnico_id = (SELECT auth.uid())
      OR id_tecnico = (SELECT auth.uid())
      OR tecnico2_id = (SELECT auth.uid())
      OR (SELECT private.is_tecnico_in_dias(id))
    )
  );

CREATE POLICY "Chamados: Atualizacao para Tecnicos alocados ou envolvidos"
  ON public.chamados
  FOR UPDATE
  TO authenticated
  USING (
    (SELECT private.is_active_staff())
    AND (
      tecnico_id = (SELECT auth.uid())
      OR id_tecnico = (SELECT auth.uid())
      OR tecnico2_id = (SELECT auth.uid())
      OR (SELECT private.is_tecnico_in_dias(id))
    )
  )
  WITH CHECK (
    (SELECT private.is_active_staff())
    AND (
      tecnico_id = (SELECT auth.uid())
      OR id_tecnico = (SELECT auth.uid())
      OR tecnico2_id = (SELECT auth.uid())
      OR (SELECT private.is_tecnico_in_dias(id))
    )
  );

-- 7. Hardening de public.equipamentos (remove referência insegura a user_metadata)
ALTER TABLE public.equipamentos ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Equipamentos: gerenciamento restrito a gerentes" ON public.equipamentos;
DROP POLICY IF EXISTS "Equipamentos: leitura permitida para gerente e tecnico autentic" ON public.equipamentos;
DROP POLICY IF EXISTS "Equipamentos: leitura equipe ativa" ON public.equipamentos;
DROP POLICY IF EXISTS "Equipamentos: gestao gerentes" ON public.equipamentos;

CREATE POLICY "Equipamentos: leitura equipe ativa"
  ON public.equipamentos
  FOR SELECT
  TO authenticated
  USING ((SELECT private.is_active_staff()));

CREATE POLICY "Equipamentos: gestao gerentes"
  ON public.equipamentos
  FOR ALL
  TO authenticated
  USING ((SELECT private.is_gerente()))
  WITH CHECK ((SELECT private.is_gerente()));

-- 8. Hardening de public.ats_dias_trabalho
ALTER TABLE public.ats_dias_trabalho ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Dias Trabalho: Acesso autenticado equipe" ON public.ats_dias_trabalho;
DROP POLICY IF EXISTS "Dias Trabalho: Leitura restrita a tecnicos alocados ou gerentes" ON public.ats_dias_trabalho;
DROP POLICY IF EXISTS "Dias Trabalho: Insercao restrita a tecnicos alocados ou gerentes" ON public.ats_dias_trabalho;
DROP POLICY IF EXISTS "Dias Trabalho: Atualizacao restrita a tecnicos alocados ou gerentes" ON public.ats_dias_trabalho;
DROP POLICY IF EXISTS "Dias Trabalho: Exclusao restrita a tecnicos alocados ou gerentes" ON public.ats_dias_trabalho;
DROP POLICY IF EXISTS "Dias Trabalho: Acesso por chamado ou gerente" ON public.ats_dias_trabalho;

CREATE POLICY "Dias Trabalho: Acesso por chamado ou gerente"
  ON public.ats_dias_trabalho
  FOR ALL
  TO authenticated
  USING (
    (SELECT private.can_access_chamado(chamado_id))
    OR ((SELECT private.is_active_staff()) AND (SELECT auth.uid()) = ANY(tecnicos_ids))
  )
  WITH CHECK (
    (SELECT private.can_access_chamado(chamado_id))
    OR ((SELECT private.is_active_staff()) AND (SELECT auth.uid()) = ANY(tecnicos_ids))
  );

-- 9. Hardening de public.ats_documentacoes
ALTER TABLE public.ats_documentacoes ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Documentacoes: Acesso autenticado equipe" ON public.ats_documentacoes;
DROP POLICY IF EXISTS "ats_documentacoes_gerente_total" ON public.ats_documentacoes;
DROP POLICY IF EXISTS "ats_documentacoes_tecnico_select" ON public.ats_documentacoes;
DROP POLICY IF EXISTS "ats_documentacoes_tecnico_insert" ON public.ats_documentacoes;
DROP POLICY IF EXISTS "ats_documentacoes_tecnico_update" ON public.ats_documentacoes;
DROP POLICY IF EXISTS "Documentacoes: Acesso por chamado ou gerente" ON public.ats_documentacoes;

CREATE POLICY "Documentacoes: Acesso por chamado ou gerente"
  ON public.ats_documentacoes
  FOR ALL
  TO authenticated
  USING ((SELECT private.can_access_chamado(chamado_id)))
  WITH CHECK ((SELECT private.can_access_chamado(chamado_id)));

-- 10. Hardening de public.log_horas_custos (técnico apenas em seus próprios chamados)
ALTER TABLE public.log_horas_custos ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Log Custos: Tecnico le apenas chamados que ele mesmo atendeu" ON public.log_horas_custos;
DROP POLICY IF EXISTS "Log Custos: Tecnico insere apenas em chamados proprios" ON public.log_horas_custos;
DROP POLICY IF EXISTS "Log Custos: Tecnico atualiza apenas chamados proprios" ON public.log_horas_custos;
DROP POLICY IF EXISTS "Log Custos: Tecnico exclui apenas registros de chamados proprio" ON public.log_horas_custos;
DROP POLICY IF EXISTS "Log Custos: Acesso por chamado ou gerente" ON public.log_horas_custos;

CREATE POLICY "Log Custos: Acesso por chamado ou gerente"
  ON public.log_horas_custos
  FOR ALL
  TO authenticated
  USING ((SELECT private.can_access_chamado(id_chamado)))
  WITH CHECK ((SELECT private.can_access_chamado(id_chamado)));

-- 11. Hardening de public.ats_daily_sequences (apenas triggers SECURITY DEFINER ou gerentes)
ALTER TABLE public.ats_daily_sequences ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Sequences acessiveis por funcoes de sistema" ON public.ats_daily_sequences;

CREATE POLICY "Sequences: acesso restrito a gerentes"
  ON public.ats_daily_sequences
  FOR ALL
  TO authenticated
  USING ((SELECT private.is_gerente()))
  WITH CHECK ((SELECT private.is_gerente()));

-- 12. Reforço em planilhas_reembolso e planilhas_reembolso_itens para exigir ativo = true
DROP POLICY IF EXISTS "Planilhas Reembolso SELECT" ON public.planilhas_reembolso;
DROP POLICY IF EXISTS "Planilhas Reembolso INSERT" ON public.planilhas_reembolso;
DROP POLICY IF EXISTS "Planilhas Reembolso UPDATE" ON public.planilhas_reembolso;
DROP POLICY IF EXISTS "Planilhas Reembolso DELETE" ON public.planilhas_reembolso;

CREATE POLICY "Planilhas Reembolso SELECT"
  ON public.planilhas_reembolso
  FOR SELECT
  TO authenticated
  USING (
    (SELECT private.is_gerente())
    OR (tecnico_id = (SELECT auth.uid()) AND (SELECT private.is_active_staff()))
  );

CREATE POLICY "Planilhas Reembolso INSERT"
  ON public.planilhas_reembolso
  FOR INSERT
  TO authenticated
  WITH CHECK (
    (SELECT private.is_gerente())
    OR (tecnico_id = (SELECT auth.uid()) AND (SELECT private.is_active_staff()))
  );

CREATE POLICY "Planilhas Reembolso UPDATE"
  ON public.planilhas_reembolso
  FOR UPDATE
  TO authenticated
  USING (
    (SELECT private.is_gerente())
    OR (tecnico_id = (SELECT auth.uid()) AND (SELECT private.is_active_staff()))
  )
  WITH CHECK (
    (SELECT private.is_gerente())
    OR (tecnico_id = (SELECT auth.uid()) AND (SELECT private.is_active_staff()))
  );

CREATE POLICY "Planilhas Reembolso DELETE"
  ON public.planilhas_reembolso
  FOR DELETE
  TO authenticated
  USING (
    (SELECT private.is_gerente())
    OR (tecnico_id = (SELECT auth.uid()) AND (SELECT private.is_active_staff()))
  );

DROP POLICY IF EXISTS "Planilhas Itens SELECT" ON public.planilhas_reembolso_itens;
DROP POLICY IF EXISTS "Planilhas Itens INSERT" ON public.planilhas_reembolso_itens;
DROP POLICY IF EXISTS "Planilhas Itens UPDATE" ON public.planilhas_reembolso_itens;
DROP POLICY IF EXISTS "Planilhas Itens DELETE" ON public.planilhas_reembolso_itens;

CREATE POLICY "Planilhas Itens SELECT"
  ON public.planilhas_reembolso_itens
  FOR SELECT
  TO authenticated
  USING (
    (SELECT private.is_gerente())
    OR (tecnico_id = (SELECT auth.uid()) AND (SELECT private.is_active_staff()))
  );

CREATE POLICY "Planilhas Itens INSERT"
  ON public.planilhas_reembolso_itens
  FOR INSERT
  TO authenticated
  WITH CHECK (
    (
      (SELECT private.is_gerente())
      OR (tecnico_id = (SELECT auth.uid()) AND (SELECT private.is_active_staff()))
    )
    AND EXISTS (
      SELECT 1
      FROM public.planilhas_reembolso p
      WHERE p.id = planilhas_reembolso_itens.planilha_id
        AND p.tecnico_id = planilhas_reembolso_itens.tecnico_id
    )
  );

CREATE POLICY "Planilhas Itens UPDATE"
  ON public.planilhas_reembolso_itens
  FOR UPDATE
  TO authenticated
  USING (
    (SELECT private.is_gerente())
    OR (tecnico_id = (SELECT auth.uid()) AND (SELECT private.is_active_staff()))
  )
  WITH CHECK (
    (
      (SELECT private.is_gerente())
      OR (tecnico_id = (SELECT auth.uid()) AND (SELECT private.is_active_staff()))
    )
    AND EXISTS (
      SELECT 1
      FROM public.planilhas_reembolso p
      WHERE p.id = planilhas_reembolso_itens.planilha_id
        AND p.tecnico_id = planilhas_reembolso_itens.tecnico_id
    )
  );

CREATE POLICY "Planilhas Itens DELETE"
  ON public.planilhas_reembolso_itens
  FOR DELETE
  TO authenticated
  USING (
    (SELECT private.is_gerente())
    OR (tecnico_id = (SELECT auth.uid()) AND (SELECT private.is_active_staff()))
  );

-- 13. Hardening das funções Trigger e RPCs públicas por Token
REVOKE ALL ON FUNCTION public.handle_novo_chamado() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.rls_auto_enable() FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'gerar_numero_ats_sequencial'
  ) THEN
    ALTER FUNCTION public.gerar_numero_ats_sequencial() SET search_path = 'public';
    REVOKE ALL ON FUNCTION public.gerar_numero_ats_sequencial() FROM PUBLIC, anon, authenticated;
  END IF;
END $$;

DROP FUNCTION IF EXISTS public.obter_orcamento_por_token(UUID);
DROP FUNCTION IF EXISTS public.obter_orcamento_por_token(TEXT);

CREATE OR REPLACE FUNCTION public.obter_orcamento_por_token(p_token TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = 'public'
AS $$
DECLARE
  v_token text := trim(COALESCE(p_token, ''));
  v_chamado jsonb;
BEGIN
  IF v_token !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    RETURN NULL;
  END IF;

  SELECT
    to_jsonb(c)
      - 'relatorio_custos_json'
      - 'custo_total_gerado'
      - 'relatorio_pdf_url'
      - 'relatorio_versao'
      - 'relatorio_gerente_enviado'
      - 'relatorio_gerente_data'
  INTO v_chamado
  FROM public.chamados c
  WHERE c.token_url = v_token::uuid
  LIMIT 1;

  RETURN v_chamado;
END;
$$;

REVOKE ALL ON FUNCTION public.obter_orcamento_por_token(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.obter_orcamento_por_token(TEXT) TO anon, authenticated;

DROP FUNCTION IF EXISTS public.aprovar_orcamento_por_token(
  UUID, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT
);
DROP FUNCTION IF EXISTS public.aprovar_orcamento_por_token(
  TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT
);

CREATE OR REPLACE FUNCTION public.aprovar_orcamento_por_token(
  p_token TEXT,
  p_razao_social TEXT DEFAULT NULL,
  p_cnpj TEXT DEFAULT NULL,
  p_inscricao_estadual TEXT DEFAULT NULL,
  p_endereco TEXT DEFAULT NULL,
  p_telefone TEXT DEFAULT NULL,
  p_cidade TEXT DEFAULT NULL,
  p_fabricante TEXT DEFAULT NULL,
  p_modelo_maquina TEXT DEFAULT NULL,
  p_numero_serie TEXT DEFAULT NULL,
  p_defeito_relatado TEXT DEFAULT NULL,
  p_responsavel_nome TEXT DEFAULT NULL,
  p_responsavel_cargo TEXT DEFAULT NULL,
  p_assinatura_url TEXT DEFAULT NULL,
  p_orcamento_pdf_url TEXT DEFAULT NULL
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = 'public'
AS $$
DECLARE
  v_token text := trim(COALESCE(p_token, ''));
  v_sig_url text := NULLIF(trim(COALESCE(p_assinatura_url, '')), '');
  v_pdf_url text := NULLIF(trim(COALESCE(p_orcamento_pdf_url, '')), '');
  v_updated integer;
BEGIN
  IF v_token !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    RETURN FALSE;
  END IF;

  IF v_sig_url IS NOT NULL AND v_sig_url !~* '^https?://' THEN
    v_sig_url := NULL;
  END IF;
  IF v_pdf_url IS NOT NULL AND v_pdf_url !~* '^https?://' THEN
    v_pdf_url := NULL;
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
    assinatura_url = COALESCE(v_sig_url, assinatura_url),
    orcamento_pdf_url = COALESCE(v_pdf_url, orcamento_pdf_url),
    pdf_url = COALESCE(v_pdf_url, pdf_url),
    updated_at = timezone('utc'::text, now()),
    atualizado_em = timezone('utc'::text, now())
  WHERE token_url = v_token::uuid
    AND status IN ('orcamento_pendente_envio', 'orcamento_enviado')
    AND COALESCE(termos_aceitos, false) = false;

  GET DIAGNOSTICS v_updated = ROW_COUNT;
  RETURN v_updated > 0;
END;
$$;

REVOKE ALL ON FUNCTION public.aprovar_orcamento_por_token(
  TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT
) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.aprovar_orcamento_por_token(
  TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT
) TO anon, authenticated;

-- 14. Hardening de Storage bucket 'orcamentos'
DROP POLICY IF EXISTS "Atualizacao orcamentos seguro" ON storage.objects;
DROP POLICY IF EXISTS "Exclusao fotos documentacao equipe" ON storage.objects;
DROP POLICY IF EXISTS "Exclusao orcamentos gerente" ON storage.objects;
DROP POLICY IF EXISTS "Exclusao relatorios antigos equipe" ON storage.objects;
DROP POLICY IF EXISTS "Leitura orcamentos seguro" ON storage.objects;
DROP POLICY IF EXISTS "Upload orcamentos seguro" ON storage.objects;
DROP POLICY IF EXISTS "Orcamentos: Leitura publica de assets" ON storage.objects;
DROP POLICY IF EXISTS "Orcamentos: Upload autenticado irrestrito" ON storage.objects;
DROP POLICY IF EXISTS "Orcamentos: Atualizacao autenticada irrestrita" ON storage.objects;
DROP POLICY IF EXISTS "Orcamentos: Upload anonimo restrito a assinaturas e pdfs" ON storage.objects;
DROP POLICY IF EXISTS "Orcamentos: Atualizacao anonima restrita a assinaturas e pdfs" ON storage.objects;
DROP POLICY IF EXISTS "Orcamentos: Upload equipe ativa" ON storage.objects;
DROP POLICY IF EXISTS "Orcamentos: Atualizacao equipe ativa" ON storage.objects;
DROP POLICY IF EXISTS "Orcamentos: Upload anonimo validado" ON storage.objects;
DROP POLICY IF EXISTS "Orcamentos: Atualizacao anonima validada" ON storage.objects;
DROP POLICY IF EXISTS "Orcamentos: Exclusao equipe ou gerente" ON storage.objects;

CREATE POLICY "Orcamentos: Leitura publica de assets"
  ON storage.objects
  FOR SELECT
  TO public
  USING (bucket_id = 'orcamentos');

CREATE POLICY "Orcamentos: Upload equipe ativa"
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'orcamentos'
    AND (SELECT private.is_active_staff())
  );

CREATE POLICY "Orcamentos: Atualizacao equipe ativa"
  ON storage.objects
  FOR UPDATE
  TO authenticated
  USING (
    bucket_id = 'orcamentos'
    AND (SELECT private.is_active_staff())
  )
  WITH CHECK (
    bucket_id = 'orcamentos'
    AND (SELECT private.is_active_staff())
  );

CREATE POLICY "Orcamentos: Upload anonimo validado"
  ON storage.objects
  FOR INSERT
  TO anon
  WITH CHECK (
    bucket_id = 'orcamentos'
    AND (SELECT private.can_anon_upload_orcamento_asset(name))
  );

CREATE POLICY "Orcamentos: Atualizacao anonima validada"
  ON storage.objects
  FOR UPDATE
  TO anon
  USING (
    bucket_id = 'orcamentos'
    AND (SELECT private.can_anon_upload_orcamento_asset(name))
  )
  WITH CHECK (
    bucket_id = 'orcamentos'
    AND (SELECT private.can_anon_upload_orcamento_asset(name))
  );

CREATE POLICY "Orcamentos: Exclusao equipe ou gerente"
  ON storage.objects
  FOR DELETE
  TO authenticated
  USING (
    bucket_id = 'orcamentos'
    AND (
      (SELECT private.is_gerente())
      OR (
        (SELECT private.is_active_staff())
        AND (name LIKE 'documentacoes/%' OR name LIKE 'relatorios_ats/%' OR name LIKE 'assinaturas/ats_%')
      )
    )
  );

NOTIFY pgrst, 'reload schema';
