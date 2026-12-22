import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/chamado.dart';
import '../models/custo_tecnico_equipe.dart';
import 'planilha_reembolso_service.dart';
import 'tecnicos_service.dart';

/// Serviço para gerenciar gastos individuais de técnicos alocados em um chamado
/// e calcular pendências de preenchimento da equipe para o Gerente.
class CustosEquipeService {
  CustosEquipeService._internal();
  static final CustosEquipeService instance = CustosEquipeService._internal();

  /// Carrega todos os registros de gastos da equipe para um chamado específico.
  Future<List<CustoTecnicoEquipe>> carregarPorChamado(String chamadoId) async {
    if (chamadoId.trim().isEmpty || chamadoId.startsWith('c-')) return [];
    try {
      final res = await Supabase.instance.client
          .from('ats_custos_equipe')
          .select()
          .eq('chamado_id', chamadoId.trim())
          .order('tecnico_nome', ascending: true);
      return (res as List)
          .map((e) => CustoTecnicoEquipe.fromMap(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[CustosEquipeService] Erro ao carregar custos da equipe: $e');
      }
      return [];
    }
  }

  /// Salva/atualiza os gastos individuais de um técnico alocado e sincroniza sua planilha.
  Future<void> salvarCustoTecnico(CustoTecnicoEquipe registro) async {
    await Supabase.instance.client
        .from('ats_custos_equipe')
        .upsert(
          registro.toUpsertMap(),
          onConflict: 'chamado_id,tecnico_id',
        );
    await PlanilhaReembolsoService.instance.sincronizarPlanilhaDaAts(registro.chamadoId);
  }

  /// Carrega o status consolidado de preenchimento de custos da equipe para vários chamados.
  Future<Map<String, StatusCustosEquipeChamado>> carregarStatusPorChamados(
    List<Chamado> chamados,
  ) async {
    final validos = chamados
        .where((c) => c.id.isNotEmpty && !c.id.startsWith('c-'))
        .toList();
    if (validos.isEmpty) return {};

    final ids = validos.map((c) => c.id).toList();
    final diasPorChamado = <String, Set<String>>{};
    final enviadosPorChamado = <String, Set<String>>{};

    try {
      final client = Supabase.instance.client;
      final diasRes = await client
          .from('ats_dias_trabalho')
          .select('chamado_id, tecnicos_ids')
          .inFilter('chamado_id', ids);
      for (final raw in (diasRes as List)) {
        final m = raw as Map;
        final cId = m['chamado_id']?.toString() ?? '';
        final tIds = (m['tecnicos_ids'] as List?) ?? const [];
        if (cId.isNotEmpty) {
          final set = diasPorChamado.putIfAbsent(cId, () => <String>{});
          for (final t in tIds) {
            final ts = t?.toString().trim() ?? '';
            if (ts.isNotEmpty) set.add(ts);
          }
        }
      }

      final custosRes = await client
          .from('ats_custos_equipe')
          .select('chamado_id, tecnico_id, confirmado')
          .inFilter('chamado_id', ids);
      for (final raw in (custosRes as List)) {
        final m = raw as Map;
        final cId = m['chamado_id']?.toString() ?? '';
        final tId = m['tecnico_id']?.toString() ?? '';
        final conf = m['confirmado'] != false;
        if (cId.isNotEmpty && tId.isNotEmpty && conf) {
          enviadosPorChamado.putIfAbsent(cId, () => <String>{}).add(tId);
        }
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[CustosEquipeService] Erro ao carregar status da equipe: $e');
      }
    }

    final result = <String, StatusCustosEquipeChamado>{};
    for (final c in validos) {
      final principalId = (c.tecnicoId ?? '').trim();
      final alocados = <String>{};
      if (principalId.isNotEmpty) alocados.add(principalId);
      if ((c.tecnico2Id ?? '').trim().isNotEmpty) {
        alocados.add(c.tecnico2Id!.trim());
      }
      alocados.addAll(diasPorChamado[c.id] ?? const <String>{});

      final enviados = enviadosPorChamado[c.id] ?? const <String>{};
      final principalOk = c.relatorioGerenteEnviado ||
          (principalId.isNotEmpty && enviados.contains(principalId));

      final pendentesNomes = <String>[];
      int confirmados = 0;

      for (final tid in alocados) {
        final isPrincipal = tid == principalId;
        final ok = isPrincipal ? principalOk : enviados.contains(tid);
        if (ok) {
          confirmados++;
        } else {
          final tec = TecnicosService.instance.buscarPorId(tid);
          final nome = tec?.nome.trim().isNotEmpty == true
              ? tec!.nome.trim()
              : (isPrincipal ? (c.tecnicoNome ?? 'Técnico Principal') : 'Técnico Auxiliar');
          pendentesNomes.add(nome);
        }
      }

      if (alocados.isEmpty && !principalOk) {
        pendentesNomes.add(c.tecnicoNome ?? 'Técnico');
      }

      result[c.id] = StatusCustosEquipeChamado(
        chamadoId: c.id,
        principalConfirmado: principalOk,
        totalAlocados: alocados.isEmpty ? 1 : alocados.length,
        totalConfirmados: confirmados,
        pendentesNomes: pendentesNomes,
      );
    }

    return result;
  }
}
