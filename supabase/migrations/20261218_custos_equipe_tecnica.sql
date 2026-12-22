-- ============================================================================
-- Migration: Custos Individuais da Equipe Técnica Alocada + Indicador Pendente
-- Date: 2026-12-18
-- Description:
--   1. Cria tabela public.ats_custos_equipe para registrar gastos individuais
--      (KM, pedágio, refeição, hospedagem, outros ou "sem gastos/carona") de
--      cada técnico alocado no chamado.
--   2. Aplica RLS estrito e GRANTs explícitos (SELECT, INSERT, UPDATE, DELETE
--      separados, sem FOR ALL).
--   3. Atualiza public.sincronizar_planilha_ats() para considerar os gastos
--      individuais lançados em ats_custos_equipe pelos técnicos auxiliares.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.ats_custos_equipe (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  chamado_id uuid NOT NULL REFERENCES public.chamados(id) ON DELETE CASCADE,
  tecnico_id uuid NOT NULL REFERENCES public.usuarios(id) ON DELETE CASCADE,
  tecnico_nome text NOT NULL DEFAULT '',
  km_rodado numeric(10,2) NOT NULL DEFAULT 0.00,
  pedagio numeric(10,2) NOT NULL DEFAULT 0.00,
  refeicao numeric(10,2) NOT NULL DEFAULT 0.00,
  hospedagem numeric(10,2) NOT NULL DEFAULT 0.00,
  outros_custos numeric(10,2) NOT NULL DEFAULT 0.00,
  sem_gastos boolean NOT NULL DEFAULT false,
  confirmado boolean NOT NULL DEFAULT true,
  observacoes text,
  created_at timestamp with time zone NOT NULL DEFAULT timezone('utc'::text, now()),
  updated_at timestamp with time zone NOT NULL DEFAULT timezone('utc'::text, now()),
  CONSTRAINT ats_custos_equipe_chamado_tecnico_key UNIQUE (chamado_id, tecnico_id)
);

CREATE INDEX IF NOT EXISTS idx_ats_custos_equipe_chamado_id
  ON public.ats_custos_equipe (chamado_id);

CREATE INDEX IF NOT EXISTS idx_ats_custos_equipe_tecnico_id
  ON public.ats_custos_equipe (tecnico_id);

ALTER TABLE public.ats_custos_equipe ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.ats_custos_equipe FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.ats_custos_equipe TO authenticated;

DROP POLICY IF EXISTS "Custos Equipe: SELECT" ON public.ats_custos_equipe;
DROP POLICY IF EXISTS "Custos Equipe: INSERT" ON public.ats_custos_equipe;
DROP POLICY IF EXISTS "Custos Equipe: UPDATE" ON public.ats_custos_equipe;
DROP POLICY IF EXISTS "Custos Equipe: DELETE" ON public.ats_custos_equipe;

CREATE POLICY "Custos Equipe: SELECT"
  ON public.ats_custos_equipe
  FOR SELECT
  TO authenticated
  USING (
    (SELECT private.is_gerente())
    OR (SELECT private.can_access_chamado(chamado_id))
  );

CREATE POLICY "Custos Equipe: INSERT"
  ON public.ats_custos_equipe
  FOR INSERT
  TO authenticated
  WITH CHECK (
    (SELECT private.is_gerente())
    OR (
      (SELECT private.is_active_staff())
      AND tecnico_id = (SELECT auth.uid())
      AND (SELECT private.can_access_chamado(chamado_id))
    )
  );

CREATE POLICY "Custos Equipe: UPDATE"
  ON public.ats_custos_equipe
  FOR UPDATE
  TO authenticated
  USING (
    (SELECT private.is_gerente())
    OR (
      (SELECT private.is_active_staff())
      AND tecnico_id = (SELECT auth.uid())
      AND (SELECT private.can_access_chamado(chamado_id))
    )
  )
  WITH CHECK (
    (SELECT private.is_gerente())
    OR (
      (SELECT private.is_active_staff())
      AND tecnico_id = (SELECT auth.uid())
      AND (SELECT private.can_access_chamado(chamado_id))
    )
  );

CREATE POLICY "Custos Equipe: DELETE"
  ON public.ats_custos_equipe
  FOR DELETE
  TO authenticated
  USING ((SELECT private.is_gerente()));

-- Atualiza sincronizar_planilha_ats para usar também os gastos individuais de ats_custos_equipe
CREATE OR REPLACE FUNCTION public.sincronizar_planilha_ats(p_chamado_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_chamado public.chamados%ROWTYPE;
  v_principal_id uuid;
  v_dia record;
  v_tecnico_id uuid;
  v_tecnico_nome text;
  v_tecnicos_dia uuid[];
  v_planilha_id uuid;
  v_planilha_status text;
  v_ano integer;
  v_mes integer;
  v_km numeric(10,2);
  v_pedagio numeric(10,2);
  v_refeicao numeric(10,2);
  v_aux_km numeric(10,2);
  v_aux_pedagio numeric(10,2);
  v_aux_refeicao numeric(10,2);
  v_aux_sem_gastos boolean;
  v_has_aux_row boolean;
  v_numero_os text;
  v_tipo_norm text;
  v_cliente text;
  v_item_id uuid;
  v_ordem integer;
  v_count integer := 0;
BEGIN
  IF p_chamado_id IS NULL THEN
    RETURN 0;
  END IF;

  IF NOT (SELECT private.is_active_staff()) THEN
    RAISE EXCEPTION 'Acesso negado.' USING ERRCODE = '42501';
  END IF;

  IF NOT (SELECT private.can_access_chamado(p_chamado_id)) THEN
    RAISE EXCEPTION 'Sem permissao para acessar este chamado.' USING ERRCODE = '42501';
  END IF;

  SELECT *
  INTO v_chamado
  FROM public.chamados c
  WHERE c.id = p_chamado_id;

  IF NOT FOUND THEN
    RETURN 0;
  END IF;

  v_principal_id := COALESCE(v_chamado.tecnico_id, v_chamado.id_tecnico, (SELECT auth.uid()));
  v_cliente := COALESCE(NULLIF(trim(v_chamado.razao_social), ''), NULLIF(trim(v_chamado.cliente_razao_social), ''), '');
  v_numero_os := trim(regexp_replace(COALESCE(v_chamado.numero_ats, ''), '^ATS-?', '', 'i'));
  IF v_numero_os = '' THEN
    v_numero_os := COALESCE(v_chamado.numero_ats, '');
  END IF;

  v_tipo_norm := CASE lower(trim(COALESCE(v_chamado.tipo_atendimento, '')))
    WHEN 'garantia' THEN 'Garantia Pmach'
    WHEN 'garantia pmach' THEN 'Garantia Pmach'
    WHEN 'contrato' THEN 'Contrato'
    WHEN 'citzen' THEN 'Citzen'
    WHEN 'citizen' THEN 'Citzen'
    WHEN 'pmach interno' THEN 'Pmach Interno'
    WHEN 'visita comercial' THEN 'Visita Comercial'
    ELSE 'Fora de garantia'
  END;

  FOR v_dia IN
    SELECT d.*
    FROM public.ats_dias_trabalho d
    WHERE d.chamado_id = p_chamado_id
    ORDER BY d.data ASC, d.hora_inicio ASC
  LOOP
    v_ano := EXTRACT(YEAR FROM v_dia.data)::integer;
    v_mes := EXTRACT(MONTH FROM v_dia.data)::integer;

    SELECT
      COALESCE(SUM(l.km_rodado), 0),
      COALESCE(SUM(l.pedagio), 0),
      COALESCE(SUM(l.refeicao), 0)
    INTO v_km, v_pedagio, v_refeicao
    FROM public.log_horas_custos l
    WHERE l.id_chamado = p_chamado_id
      AND l.data::date = v_dia.data::date;

    IF v_km = 0 AND v_pedagio = 0 AND v_refeicao = 0 THEN
      SELECT
        COALESCE(l.km_rodado, 0),
        COALESCE(l.pedagio, 0),
        COALESCE(l.refeicao, 0)
      INTO v_km, v_pedagio, v_refeicao
      FROM public.log_horas_custos l
      WHERE l.id_chamado = p_chamado_id
      ORDER BY l.updated_at DESC NULLS LAST, l.created_at DESC NULLS LAST
      LIMIT 1;
    END IF;

    SELECT ARRAY(
      SELECT DISTINCT x.tid
      FROM unnest(
        ARRAY[v_principal_id, v_chamado.tecnico2_id] || COALESCE(v_dia.tecnicos_ids, ARRAY[]::uuid[])
      ) AS x(tid)
      WHERE x.tid IS NOT NULL
    ) INTO v_tecnicos_dia;

    FOREACH v_tecnico_id IN ARRAY v_tecnicos_dia
    LOOP
      SELECT COALESCE(NULLIF(trim(u.nome), ''), 'Técnico')
      INTO v_tecnico_nome
      FROM public.usuarios u
      WHERE u.id = v_tecnico_id
        AND u.ativo IS TRUE;

      IF NOT FOUND THEN
        CONTINUE;
      END IF;

      SELECT p.id, p.status
      INTO v_planilha_id, v_planilha_status
      FROM public.planilhas_reembolso p
      WHERE p.tecnico_id = v_tecnico_id
        AND p.ano = v_ano
        AND p.mes = v_mes;

      IF v_planilha_id IS NULL THEN
        INSERT INTO public.planilhas_reembolso (tecnico_id, tecnico_nome, ano, mes)
        VALUES (v_tecnico_id, v_tecnico_nome, v_ano, v_mes)
        ON CONFLICT (tecnico_id, ano, mes) DO UPDATE
          SET tecnico_nome = EXCLUDED.tecnico_nome
        RETURNING id, status INTO v_planilha_id, v_planilha_status;
      END IF;

      IF lower(COALESCE(v_planilha_status, '')) IN ('enviada', 'aprovada') THEN
        CONTINUE;
      END IF;

      v_has_aux_row := false;
      v_aux_km := 0;
      v_aux_pedagio := 0;
      v_aux_refeicao := 0;
      v_aux_sem_gastos := false;

      IF v_tecnico_id <> v_principal_id THEN
        SELECT
          ce.km_rodado,
          ce.pedagio,
          ce.refeicao,
          ce.sem_gastos
        INTO v_aux_km, v_aux_pedagio, v_aux_refeicao, v_aux_sem_gastos
        FROM public.ats_custos_equipe ce
        WHERE ce.chamado_id = p_chamado_id
          AND ce.tecnico_id = v_tecnico_id
        LIMIT 1;
        IF FOUND THEN
          v_has_aux_row := true;
          IF v_aux_sem_gastos THEN
            v_aux_km := 0;
            v_aux_pedagio := 0;
            v_aux_refeicao := 0;
          END IF;
        END IF;
      END IF;

      SELECT i.id
      INTO v_item_id
      FROM public.planilhas_reembolso_itens i
      WHERE i.planilha_id = v_planilha_id
        AND i.chamado_id = p_chamado_id
        AND i.dia = v_dia.data::date
      LIMIT 1;

      IF v_item_id IS NOT NULL THEN
        IF v_tecnico_id = v_principal_id THEN
          UPDATE public.planilhas_reembolso_itens
          SET
            cliente = v_cliente,
            numero_os = v_numero_os,
            tipo_atendimento = v_tipo_norm,
            horario_inicial = COALESCE(v_dia.hora_inicio, ''),
            pausa_almoco = COALESCE(v_dia.hora_almoco, '01:00'),
            horario_final = COALESCE(v_dia.hora_fim, '17:00'),
            total_horas_trabalhadas_min = COALESCE(v_dia.horas_liquidas_minutos, 0),
            hora_viagem_min = COALESCE(v_dia.horas_viagem_minutos, 0),
            km = COALESCE(v_km, 0),
            pedagio = COALESCE(v_pedagio, 0),
            refeicao = COALESCE(v_refeicao, 0),
            updated_at = timezone('utc'::text, now())
          WHERE id = v_item_id;
        ELSIF v_has_aux_row THEN
          UPDATE public.planilhas_reembolso_itens
          SET
            cliente = v_cliente,
            numero_os = v_numero_os,
            tipo_atendimento = v_tipo_norm,
            horario_inicial = COALESCE(v_dia.hora_inicio, ''),
            pausa_almoco = COALESCE(v_dia.hora_almoco, '01:00'),
            horario_final = COALESCE(v_dia.hora_fim, '17:00'),
            total_horas_trabalhadas_min = COALESCE(v_dia.horas_liquidas_minutos, 0),
            hora_viagem_min = COALESCE(v_dia.horas_viagem_minutos, 0),
            km = COALESCE(v_aux_km, 0),
            pedagio = COALESCE(v_aux_pedagio, 0),
            refeicao = COALESCE(v_aux_refeicao, 0),
            updated_at = timezone('utc'::text, now())
          WHERE id = v_item_id;
        ELSE
          UPDATE public.planilhas_reembolso_itens
          SET
            cliente = v_cliente,
            numero_os = v_numero_os,
            tipo_atendimento = v_tipo_norm,
            horario_inicial = COALESCE(v_dia.hora_inicio, ''),
            pausa_almoco = COALESCE(v_dia.hora_almoco, '01:00'),
            horario_final = COALESCE(v_dia.hora_fim, '17:00'),
            total_horas_trabalhadas_min = COALESCE(v_dia.horas_liquidas_minutos, 0),
            hora_viagem_min = COALESCE(v_dia.horas_viagem_minutos, 0),
            updated_at = timezone('utc'::text, now())
          WHERE id = v_item_id;
        END IF;
      ELSE
        SELECT COALESCE(MAX(ordem), -1) + 1
        INTO v_ordem
        FROM public.planilhas_reembolso_itens
        WHERE planilha_id = v_planilha_id;

        INSERT INTO public.planilhas_reembolso_itens (
          planilha_id,
          tecnico_id,
          chamado_id,
          dia,
          cliente,
          numero_os,
          tipo_atendimento,
          horario_inicial,
          pausa_almoco,
          horario_final,
          total_horas_trabalhadas_min,
          hora_viagem_min,
          km,
          pedagio,
          refeicao,
          ordem
        ) VALUES (
          v_planilha_id,
          v_tecnico_id,
          p_chamado_id,
          v_dia.data::date,
          v_cliente,
          v_numero_os,
          v_tipo_norm,
          COALESCE(v_dia.hora_inicio, ''),
          COALESCE(v_dia.hora_almoco, '01:00'),
          COALESCE(v_dia.hora_fim, '17:00'),
          COALESCE(v_dia.horas_liquidas_minutos, 0),
          COALESCE(v_dia.horas_viagem_minutos, 0),
          CASE
            WHEN v_tecnico_id = v_principal_id THEN COALESCE(v_km, 0)
            WHEN v_has_aux_row THEN COALESCE(v_aux_km, 0)
            ELSE 0
          END,
          CASE
            WHEN v_tecnico_id = v_principal_id THEN COALESCE(v_pedagio, 0)
            WHEN v_has_aux_row THEN COALESCE(v_aux_pedagio, 0)
            ELSE 0
          END,
          CASE
            WHEN v_tecnico_id = v_principal_id THEN COALESCE(v_refeicao, 0)
            WHEN v_has_aux_row THEN COALESCE(v_aux_refeicao, 0)
            ELSE 0
          END,
          v_ordem
        );
      END IF;

      v_count := v_count + 1;
    END LOOP;
  END LOOP;

  RETURN v_count;
END;
$function$;

REVOKE ALL ON FUNCTION public.sincronizar_planilha_ats(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.sincronizar_planilha_ats(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
