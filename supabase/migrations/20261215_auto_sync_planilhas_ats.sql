-- ============================================================================
-- Migration: Auto-sync Planilhas de Reembolso ao finalizar ATS / Relatório p/ Gerente
-- Date: 2026-12-15
-- Description:
--   1. Ajusta o trigger de planilhas_reembolso_itens para travar alterações de
--      técnicos quando a PLANILHA estiver 'enviada' ou 'aprovada' (e não pelo
--      status 'finalizado' do chamado, pois a planilha é preenchida após a ATS).
--   2. Cria a RPC SECURITY DEFINER public.sincronizar_planilha_ats(p_chamado_id)
--      que preenche/atualiza automaticamente a planilha do técnico principal
--      (com KM, pedágio e refeição) e dos demais técnicos alocados (com
--      Cliente, Nº OS, Tipo, Horários/Horas, e KM/pedágio/refeição zerados).
-- ============================================================================

-- 1. Trigger de ciclo de vida específico para planilhas_reembolso_itens
CREATE OR REPLACE FUNCTION private.enforce_planilha_item_not_locked()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_old_planilha_id uuid;
  v_new_planilha_id uuid;
  v_status text;
BEGIN
  IF (SELECT private.is_gerente()) THEN
    IF TG_OP = 'DELETE' THEN
      RETURN OLD;
    END IF;
    RETURN NEW;
  END IF;

  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    v_old_planilha_id := OLD.planilha_id;
  END IF;
  IF TG_OP IN ('INSERT', 'UPDATE') THEN
    v_new_planilha_id := NEW.planilha_id;
  END IF;

  IF v_old_planilha_id IS NOT NULL THEN
    SELECT p.status INTO v_status
    FROM public.planilhas_reembolso p
    WHERE p.id = v_old_planilha_id;

    IF lower(COALESCE(v_status, '')) IN ('enviada', 'aprovada') THEN
      RAISE EXCEPTION 'Planilha ja enviada ou aprovada nao pode ser alterada por tecnico.' USING ERRCODE = '42501';
    END IF;
  END IF;

  IF v_new_planilha_id IS NOT NULL AND v_new_planilha_id IS DISTINCT FROM v_old_planilha_id THEN
    SELECT p.status INTO v_status
    FROM public.planilhas_reembolso p
    WHERE p.id = v_new_planilha_id;

    IF lower(COALESCE(v_status, '')) IN ('enviada', 'aprovada') THEN
      RAISE EXCEPTION 'Nao e permitido inserir itens em planilha ja enviada ou aprovada.' USING ERRCODE = '42501';
    END IF;
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.enforce_planilha_item_not_locked() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_planilhas_reembolso_itens_closed_guard ON public.planilhas_reembolso_itens;
CREATE TRIGGER trg_planilhas_reembolso_itens_closed_guard
  BEFORE INSERT OR UPDATE OR DELETE ON public.planilhas_reembolso_itens
  FOR EACH ROW
  EXECUTE FUNCTION private.enforce_planilha_item_not_locked();

-- 2. RPC segura para sincronizar automaticamente as planilhas de reembolso da ATS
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

    -- Despesas registradas para este chamado nesta data (atribuídas ao técnico principal)
    SELECT
      COALESCE(SUM(l.km_rodado), 0),
      COALESCE(SUM(l.pedagio), 0),
      COALESCE(SUM(l.refeicao), 0)
    INTO v_km, v_pedagio, v_refeicao
    FROM public.log_horas_custos l
    WHERE l.id_chamado = p_chamado_id
      AND l.data::date = v_dia.data::date;

    -- Caso o log tenha sido gravado em outra data (ex: dia único de resumo), usa o último log do chamado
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

    -- Monta lista distinta de técnicos do dia: principal + tecnico2_id + tecnicos_ids do dia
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

      -- Busca ou cria a planilha mensal do técnico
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

      -- Não altera planilhas já enviadas ou aprovadas
      IF lower(COALESCE(v_planilha_status, '')) IN ('enviada', 'aprovada') THEN
        CONTINUE;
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
        ELSE
          -- Demais técnicos: atualiza apenas OS/horários, preservando KM/despesas caso tenham preenchido carro próprio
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
          CASE WHEN v_tecnico_id = v_principal_id THEN COALESCE(v_km, 0) ELSE 0 END,
          CASE WHEN v_tecnico_id = v_principal_id THEN COALESCE(v_pedagio, 0) ELSE 0 END,
          CASE WHEN v_tecnico_id = v_principal_id THEN COALESCE(v_refeicao, 0) ELSE 0 END,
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
