import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../models/chamado.dart';
import '../../models/custo_tecnico_equipe.dart';
import '../../models/dia_trabalho.dart';
import '../../models/log_horas_custos.dart';
import '../../models/relatorio_custos_gerente.dart';
import '../../services/ats_pdf_service.dart';
import '../../services/chamados_service.dart';
import '../../services/custos_equipe_service.dart';
import '../../services/orcamento_pdf_service.dart';
import '../../services/tecnicos_service.dart';
import '../../utils/url_helper.dart';
import '../../widgets/horizontal_scrollbar_wrapper.dart';
import '../../widgets/relatorio_gerente_dialog.dart';

class ChamadosListScreen extends StatefulWidget {
  final VoidCallback? onAlternarParaTabela;
  const ChamadosListScreen({super.key, this.onAlternarParaTabela});

  @override
  State<ChamadosListScreen> createState() => _ChamadosListScreenState();
}

class _ChamadosListScreenState extends State<ChamadosListScreen> {
  String _selectedFilter = 'todos'; // 'todos', 'aprovado_pendente', 'orcamento_enviado', 'atribuido'
  String? _enviandoEmailChamadoId;
  String? _excluindoChamadoId;
  final _dateFormat = DateFormat('dd/MM/yyyy HH:mm');
  Map<String, StatusCustosEquipeChamado> _statusEquipeMap = {};
  int _lastEquipeSyncHash = 0;

  Future<void> _atualizarStatusEquipe(List<Chamado> chamados) async {
    final finalizados = chamados
        .where((c) => c.status == ChamadoStatus.finalizado)
        .toList();
    if (finalizados.isEmpty) return;
    final hash = Object.hashAll(
      finalizados.map((c) => '${c.id}:${c.relatorioGerenteEnviado}:${c.custoTotalGerado}'),
    );
    if (hash == _lastEquipeSyncHash) return;
    _lastEquipeSyncHash = hash;
    final map = await CustosEquipeService.instance.carregarStatusPorChamados(finalizados);
    if (mounted) {
      setState(() => _statusEquipeMap = map);
    }
  }

  List<String> get _tecnicosDisponiveis => TecnicosService.instance.nomesTecnicos;

  Future<void> _confirmarLimpezaSimulacao() async {
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.cleaning_services_rounded, color: Color(0xFFEF4444)),
            SizedBox(width: 8),
            Text('Limpar Simulação?'),
          ],
        ),
        content: const Text(
          'Deseja limpar todos os chamados e propostas (criados, abertos, enviados e concluídos) para reiniciar os testes do zero?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFEF4444)),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Limpar Tudo', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirmar == true && mounted) {
      await ChamadosService.instance.limparTudo(limparRemoto: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Todos os chamados foram limpos. Pronto para nova simulação!'),
            backgroundColor: Color(0xFF10B981),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<Chamado>>(
      valueListenable: ChamadosService.instance.chamadosNotifier,
      builder: (context, chamados, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _atualizarStatusEquipe(chamados);
        });
        final chamadosFiltrados = _filtrarChamados(chamados);
        final pendentesCount = chamados.where((c) => c.status == ChamadoStatus.aprovadoPendente).length;
        final orcamentosCount = chamados.where((c) =>
            c.status == ChamadoStatus.orcamentoEnviado ||
            c.status == ChamadoStatus.orcamentoPendenteEnvio ||
            c.status == ChamadoStatus.novo).length;
        final atribuidosCount = chamados.where((c) => c.status == ChamadoStatus.atribuido).length;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Barra Superior: Filtros com Contadores + Botão de Abertura de Novo Orçamento
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(
                children: [
                  Expanded(
                    child: HorizontalScrollbarWrapper(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        children: [
                          _buildFilterChip('Todos (${chamados.length})', 'todos'),
                          const SizedBox(width: 8),
                          _buildFilterChip(
                            'Aprovados ($pendentesCount)',
                            'aprovado_pendente',
                            isAlert: pendentesCount > 0,
                          ),
                          const SizedBox(width: 8),
                          _buildFilterChip(
                            'Orçamentos ($orcamentosCount)',
                            'orcamentos',
                          ),
                          const SizedBox(width: 8),
                          _buildFilterChip(
                            'Técnico Atribuído ($atribuidosCount)',
                            'atribuido',
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: _confirmarLimpezaSimulacao,
                    icon: const Icon(Icons.cleaning_services_outlined, size: 16, color: Color(0xFFEF4444)),
                    label: const Text('Limpar Simulação', style: TextStyle(color: Color(0xFFEF4444))),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: Color(0xFFFCA5A5)),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton.icon(
                    onPressed: () => _mostrarModalNovaProposta(context),
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('Nova Proposta Comercial'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0A369D),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      elevation: 1,
                    ),
                  ),
                  if (widget.onAlternarParaTabela != null) ...[
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: widget.onAlternarParaTabela,
                      icon: const Icon(Icons.table_rows_outlined, size: 16),
                      label: const Text('Visão em Tabela'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF0A369D),
                        side: const BorderSide(color: Color(0xFF93C5FD)),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                  ],
                ],
              ),
            ),

            Expanded(
              child: chamadosFiltrados.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.inbox_outlined, size: 48, color: Colors.grey.shade400),
                          const SizedBox(height: 12),
                          Text(
                            'Nenhum chamado encontrado para este filtro.',
                            style: TextStyle(color: Colors.grey.shade600, fontSize: 14),
                          ),
                        ],
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: () => ChamadosService.instance.recarregarChamados(),
                      color: const Color(0xFF0A369D),
                      child: ListView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        itemCount: chamadosFiltrados.length,
                        itemBuilder: (context, index) {
                          final chamado = chamadosFiltrados[index];
                          return _buildChamadoCard(chamado);
                        },
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }

  List<Chamado> _filtrarChamados(List<Chamado> lista) {
    if (_selectedFilter == 'todos') return lista;
    if (_selectedFilter == 'orcamentos') {
      return lista.where((c) =>
          c.status == ChamadoStatus.orcamentoEnviado ||
          c.status == ChamadoStatus.orcamentoPendenteEnvio ||
          c.status == ChamadoStatus.novo).toList();
    }
    return lista.where((c) => c.status == _selectedFilter).toList();
  }

  Widget _buildFilterChip(String label, String value, {bool isAlert = false}) {
    final isSelected = _selectedFilter == value;
    return FilterChip(
      selected: isSelected,
      label: Text(label),
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
        color: isSelected
            ? Colors.white
            : (isAlert ? const Color(0xFFB45309) : const Color(0xFF334155)),
      ),
      backgroundColor: isAlert ? const Color(0xFFFEF3C7) : Colors.white,
      selectedColor: isAlert ? const Color(0xFFD97706) : const Color(0xFF0A369D),
      side: BorderSide(
        color: isAlert ? const Color(0xFFF59E0B) : Colors.grey.shade300,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      onSelected: (_) {
        setState(() {
          _selectedFilter = value;
        });
      },
    );
  }

  Widget _buildChamadoCard(Chamado chamado) {
    final isAprovadoPendente = chamado.status == ChamadoStatus.aprovadoPendente;
    final isOrcamentoEnviado = chamado.status == ChamadoStatus.orcamentoEnviado;
    final isPendenteEnvio = chamado.status == ChamadoStatus.orcamentoPendenteEnvio;
    final isAtribuido = chamado.status == ChamadoStatus.atribuido;

    Color borderColor = const Color(0xFFE2E8F0);
    if (isAprovadoPendente) {
      borderColor = const Color(0xFF10B981); // Verde esmeralda destacando aprovação
    } else if (isOrcamentoEnviado) {
      borderColor = const Color(0xFFFDBA74); // Laranja para orçamento enviado
    } else if (isPendenteEnvio) {
      borderColor = const Color(0xFFFCD34D); // Âmbar para pendente de envio
    } else if (isAtribuido) {
      borderColor = const Color(0xFF3B82F6);
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: borderColor,
          width: isAprovadoPendente ? 1.8 : 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: isAprovadoPendente
                ? const Color(0xFF10B981).withValues(alpha: 0.12)
                : (isOrcamentoEnviado
                    ? const Color(0xFFEA580C).withValues(alpha: 0.08)
                    : Colors.black.withValues(alpha: 0.03)),
            blurRadius: isAprovadoPendente ? 12 : 6,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Linha do Topo: Nº ATS + Badges em Wrap + Lixeira de exclusão
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: const Color(0xFFE2E8F0)),
                        ),
                        child: Text(
                          'O.S. Nº ${chamado.numeroAts}',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF0A369D),
                          ),
                        ),
                      ),
                      _buildStatusBadge(chamado.status),
                    ],
                  ),
                ),
                if (_excluindoChamadoId == chamado.id)
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Color(0xFFDC2626),
                      ),
                    ),
                  )
                else
                  IconButton(
                    icon: const Icon(
                      Icons.delete_outline_rounded,
                      size: 20,
                      color: Color(0xFFDC2626),
                    ),
                    tooltip: 'Excluir chamado permanentemente',
                    visualDensity: VisualDensity.compact,
                    onPressed: _excluindoChamadoId != null
                        ? null
                        : () => _confirmarExclusaoChamado(context, chamado),
                  ),
              ],
            ),
            const SizedBox(height: 10),

            // Razão Social & Máquina
            Text(
              chamado.razaoSocial,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Color(0xFF0F172A),
              ),
            ),
            if (chamado.contato != null && chamado.contato!.isNotEmpty) ...[
              const SizedBox(height: 2),
              Row(
                children: [
                  const Icon(Icons.person_outline, size: 14, color: Color(0xFF64748B)),
                  const SizedBox(width: 4),
                  Text(
                    'Contato: ${chamado.contato} | Tel: ${chamado.telefone ?? "Não informado"}',
                    style: const TextStyle(fontSize: 12, color: Color(0xFF475569), fontWeight: FontWeight.w500),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 4),
            Row(
              children: [
                const Icon(Icons.precision_manufacturing, size: 14, color: Color(0xFF64748B)),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    '${chamado.fabricante ?? "Pmach"} - ${chamado.modeloMaquina ?? "Máquina CNC"} (S/N: ${chamado.numeroSerie ?? "S/N"})',
                    style: const TextStyle(fontSize: 12, color: Color(0xFF475569)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),

            // Defeito Relatado
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                'Defeito: ${chamado.defeitoRelatado ?? "Diagnóstico e reparo geral."}',
                style: const TextStyle(fontSize: 12, color: Color(0xFF334155)),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),

            // Informações de Aceite (se houver)
            if (chamado.termosAceitos && chamado.responsavelAceiteNome != null) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(Icons.check_circle, size: 13, color: Color(0xFF10B981)),
                  const SizedBox(width: 4),
                  Text(
                    'Aceito por ${chamado.responsavelAceiteNome} (${chamado.responsavelAceiteCargo ?? "Cliente"}) em ${_dateFormat.format(chamado.aceiteData ?? DateTime.now())}',
                    style: const TextStyle(fontSize: 11, color: Color(0xFF059669), fontWeight: FontWeight.w500),
                  ),
                ],
              ),
            ],

            if (isAtribuido && chamado.tecnicoNome != null) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(Icons.person, size: 14, color: Color(0xFF2563EB)),
                  const SizedBox(width: 4),
                  Text(
                    (chamado.tecnico2Nome != null && chamado.tecnico2Nome!.trim().isNotEmpty)
                        ? 'Técnicos: ${chamado.tecnicoNome} | ${chamado.tecnico2Nome}'
                        : 'Técnico Responsável: ${chamado.tecnicoNome}',
                    style: const TextStyle(fontSize: 12, color: Color(0xFF1D4ED8), fontWeight: FontWeight.bold),
                  ),
                ],
              ),
            ],

            // Seção de Envio para o Cliente (para chamados que aguardam aprovação de orçamento)
            if (chamado.status == ChamadoStatus.orcamentoEnviado ||
                chamado.status == ChamadoStatus.orcamentoPendenteEnvio ||
                chamado.status == ChamadoStatus.novo) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFEFF6FF),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFBFDBFE)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.share_outlined, size: 15, color: Color(0xFF1E40AF)),
                        SizedBox(width: 6),
                        Text(
                          'Enviar para Aprovação do Cliente:',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF1E40AF),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),

                    // Anotação interna de geração e envio do link
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: const Color(0xFFDBEAFE)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.link, size: 14, color: Color(0xFF2563EB)),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Link gerado para: ${chamado.contato ?? chamado.razaoSocial} em ${_dateFormat.format(chamado.createdAt)}',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFF1E3A8A),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (chamado.anotacaoEnvio != null && chamado.anotacaoEnvio!.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                const Icon(Icons.check_circle_outline, size: 14, color: Color(0xFFEA580C)),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    chamado.anotacaoEnvio!,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFFC2410C),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),

                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        // a) Botão "Copiar Link de Aprovação"
                        OutlinedButton.icon(
                          onPressed: () => _copiarLinkAprovacao(context, chamado),
                          icon: const Icon(Icons.link, size: 15),
                          label: const Text('Copiar Link de Aprovação'),
                          style: OutlinedButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: const Color(0xFF0A369D),
                            side: const BorderSide(color: Color(0xFF93C5FD)),
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                          ),
                        ),
                        // b) Botão "Enviar WhatsApp"
                        ElevatedButton.icon(
                          onPressed: () => _compartilharWhatsApp(context, chamado),
                          icon: const Icon(Icons.chat, size: 15),
                          label: const Text('Enviar WhatsApp'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF25D366),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                            textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                            elevation: 0,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],

            const Divider(height: 20),

            // Ações
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                // Botão de Baixar / Ver PDF Orçamento
                OutlinedButton.icon(
                  onPressed: () => _visualizarPdfOrcamento(chamado),
                  icon: const Icon(Icons.picture_as_pdf, size: 16),
                  label: const Text('Ver PDF da Proposta'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF0A369D),
                    side: const BorderSide(color: Color(0xFFBFDBFE)),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),

                if (chamado.status == ChamadoStatus.finalizado ||
                    (chamado.relatorioPdfUrl != null && chamado.relatorioPdfUrl!.trim().isNotEmpty)) ...[
                  Builder(builder: (_) {
                    final stEquipe = _statusEquipeMap[chamado.id];
                    final todosOk = stEquipe != null
                        ? stEquipe.todosConfirmados
                        : chamado.relatorioGerenteEnviado;
                    final temPendentes = stEquipe != null && stEquipe.pendentesNomes.isNotEmpty;
                    final tooltipMsg = todosOk
                        ? 'Relatório e gastos de toda a equipe confirmados — Pronto para faturar'
                        : (temPendentes
                            ? 'Aguardando técnico(s) preencherem dados/gastos: ${stEquipe.pendentesNomes.join(", ")}'
                            : 'Aguardando técnico atualizar KM em Relatório p/ Gerente');
                    final versaoLabel = chamado.relatorioVersao > 0 ? chamado.relatorioVersao : 1;
                    final btnLabel = (stEquipe != null && !todosOk && stEquipe.totalAlocados > 1)
                        ? 'Finalizado v$versaoLabel (${stEquipe.totalConfirmados}/${stEquipe.totalAlocados})'
                        : 'Finalizado v$versaoLabel';
                    return Tooltip(
                      message: tooltipMsg,
                      child: OutlinedButton.icon(
                        onPressed: () => _visualizarRelatorioFinalizado(chamado),
                        icon: Icon(
                          todosOk
                              ? Icons.picture_as_pdf_rounded
                              : Icons.warning_amber_rounded,
                          size: 16,
                        ),
                        label: Text(btnLabel),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: todosOk
                              ? const Color(0xFF15803D)
                              : (temPendentes ? const Color(0xFFDC2626) : const Color(0xFFC2410C)),
                          backgroundColor: todosOk
                              ? const Color(0xFFF0FDF4)
                              : (temPendentes ? const Color(0xFFFEF2F2) : const Color(0xFFFFF7ED)),
                          side: BorderSide(
                            color: todosOk
                                ? const Color(0xFF86EFAC)
                                : (temPendentes ? const Color(0xFFFCA5A5) : const Color(0xFFFDBA74)),
                            width: 1.3,
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                        ),
                      ),
                    );
                  }),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final atualizado = await showDialog<bool>(
                        context: context,
                        barrierDismissible: false,
                        builder: (_) => RelatorioGerenteDialog(chamado: chamado, isGerente: true),
                      );
                      if (atualizado == true && mounted) {
                        _lastEquipeSyncHash = 0;
                        await ChamadosService.instance.recarregarChamados();
                      }
                    },
                    icon: const Icon(Icons.calculate_outlined, size: 16),
                    label: Text(
                      (chamado.custoTotalGerado > 0 || chamado.relatorioGerenteEnviado)
                          ? 'Custo Total: ${NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$').format(chamado.custoTotalGerado)}'
                          : 'Calcular Custos',
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: chamado.relatorioGerenteEnviado
                          ? const Color(0xFF0A369D)
                          : const Color(0xFFD97706),
                      backgroundColor: chamado.relatorioGerenteEnviado
                          ? const Color(0xFFEFF6FF)
                          : const Color(0xFFFFFBEB),
                      side: BorderSide(
                        color: chamado.relatorioGerenteEnviado
                            ? const Color(0xFF93C5FD)
                            : const Color(0xFFFCD34D),
                        width: 1.3,
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],

                // Botão "Atribuir Técnico" (habilitado quando status for aprovado_pendente)
                if (isAprovadoPendente)
                  ElevatedButton.icon(
                    onPressed: () => _mostrarModalAtribuirTecnico(context, chamado),
                    icon: const Icon(Icons.person_add_alt_1, size: 16),
                    label: const Text('Atribuir Técnico'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF10B981),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                  ),
                if (chamado.status == ChamadoStatus.finalizado)
                  ElevatedButton.icon(
                    onPressed: _enviandoEmailChamadoId == chamado.id
                        ? null
                        : () => _gerarPdfEEnviarCliente(chamado),
                    icon: _enviandoEmailChamadoId == chamado.id
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.send_rounded, size: 16),
                    label: Text(_enviandoEmailChamadoId == chamado.id
                        ? 'Enviando...'
                        : 'Gerar PDF e Enviar para o Cliente'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0A369D),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusBadge(String status) {
    Color bg = const Color(0xFFF1F5F9);
    Color fg = const Color(0xFF475569);
    Color border = const Color(0xFFCBD5E1);
    Color dotColor = const Color(0xFF64748B);

    switch (status) {
      case ChamadoStatus.orcamentoPendenteEnvio:
        bg = const Color(0xFFFEF3C7);
        fg = const Color(0xFFB45309);
        border = const Color(0xFFFCD34D);
        dotColor = const Color(0xFFD97706);
        break;
      case ChamadoStatus.orcamentoEnviado:
        // Badge na cor LARANJA com indicador circular laranja
        bg = const Color(0xFFFFF7ED);
        fg = const Color(0xFFC2410C);
        border = const Color(0xFFFDBA74);
        dotColor = const Color(0xFFEA580C);
        break;
      case ChamadoStatus.aprovadoPendente:
        // Badge VERDE com bolinha verde e texto ORÇAMENTO APROVADO
        bg = const Color(0xFFDCFCE7);
        fg = const Color(0xFF166534);
        border = const Color(0xFF86EFAC);
        dotColor = const Color(0xFF16A34A);
        break;
      case ChamadoStatus.atribuido:
        bg = const Color(0xFFEFF6FF);
        fg = const Color(0xFF1D4ED8);
        border = const Color(0xFFBFDBFE);
        dotColor = const Color(0xFF2563EB);
        break;
      case ChamadoStatus.emAtendimento:
        bg = const Color(0xFFFEF9C3);
        fg = const Color(0xFFA16207);
        border = const Color(0xFFFDE047);
        dotColor = const Color(0xFFCA8A04);
        break;
      case ChamadoStatus.finalizado:
        bg = const Color(0xFFF3E8FF);
        fg = const Color(0xFF6B21A8);
        border = const Color(0xFFD8B4FE);
        dotColor = const Color(0xFF9333EA);
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: dotColor,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 5),
          Text(
            ChamadoStatus.getLabel(status),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _visualizarPdfOrcamento(Chamado chamado) async {
    try {
      Uint8List? pdfBytes;

      // 1. Tenta obter o PDF oficial assinado do Supabase Storage caso exista
      final pdfUrl = chamado.orcamentoPdfUrl;
      if (pdfUrl != null && pdfUrl.isNotEmpty) {
        try {
          String path = pdfUrl;
          if (path.contains('/orcamentos/')) {
            path = path.split('/orcamentos/').last;
          }
          final downloaded = await Supabase.instance.client.storage.from('orcamentos').download(path);
          if (downloaded.isNotEmpty) {
            pdfBytes = downloaded;
          }
        } catch (e) {
          debugPrint('[ChamadosList] Erro ao baixar PDF da proposta do storage: $e');
        }
      }

      // 2. Se não baixou do storage, renderiza em memória com assinatura digital (se houver)
      if (pdfBytes == null) {
        Uint8List signatureBytes;
        if (chamado.assinaturaUrl != null && chamado.assinaturaUrl!.isNotEmpty) {
          signatureBytes = await _obterAssinaturaBytes(chamado.assinaturaUrl);
        } else {
          // Imagem PNG 1x1 transparente para propostas ainda sem assinatura
          signatureBytes = Uint8List.fromList([
            137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1,
            0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137, 0, 0, 0, 11, 73, 68, 65, 84,
            120, 1, 99, 96, 0, 0, 0, 2, 0, 1, 244, 113, 100, 166, 0, 0, 0, 0, 73, 69,
            78, 68, 174, 66, 96, 130
          ]);
        }

        pdfBytes = await OrcamentoPdfService.generatePdf(
          chamado: chamado,
          signatureBytes: signatureBytes,
          responsavelNome: chamado.responsavelAceiteNome ?? 'Cliente Responsável',
          responsavelCargo: chamado.responsavelAceiteCargo ?? 'Representante Autorizado',
        );
      }

      await Printing.layoutPdf(
        onLayout: (_) => pdfBytes!,
        name: 'Proposta_ATS_${chamado.numeroAts}.pdf',
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[ChamadosList] Erro ao visualizar PDF da proposta: $e');
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Não foi possível abrir o PDF da proposta.'),
            backgroundColor: Color(0xFFDC2626),
          ),
        );
      }
    }
  }

  Future<void> _visualizarRelatorioFinalizado(Chamado chamado) async {
    try {
      final versao = chamado.relatorioVersao > 0 ? chamado.relatorioVersao : 1;
      final relatorioUrl = chamado.relatorioPdfUrl?.trim();

      if (relatorioUrl != null &&
          relatorioUrl.isNotEmpty &&
          relatorioUrl.startsWith('http') &&
          !relatorioUrl.contains('storage.local')) {
        try {
          final uri = Uri.parse(relatorioUrl);
          var launched = await launchUrl(
            uri,
            webOnlyWindowName: '_blank',
            mode: LaunchMode.externalApplication,
          );
          if (!launched) {
            launched = await launchUrl(
              uri,
              webOnlyWindowName: '_blank',
              mode: LaunchMode.platformDefault,
            );
          }
          if (launched) return;
        } catch (_) {}
      }

      Uint8List? pdfBytes;
      if (relatorioUrl != null && relatorioUrl.contains('/orcamentos/')) {
        try {
          final path = relatorioUrl.split('/orcamentos/').last.split('?').first;
          final downloaded = await Supabase.instance.client.storage.from('orcamentos').download(path);
          if (downloaded.isNotEmpty) {
            pdfBytes = downloaded;
          }
        } catch (e) {
          debugPrint('[ChamadosList] Erro ao baixar relatório finalizado do storage: $e');
        }
      }

      if (pdfBytes == null) {
        final client = Supabase.instance.client;
        List<DiaTrabalho> dias = chamado.diasTrabalho;
        if (dias.isEmpty && chamado.id.isNotEmpty && !chamado.id.startsWith('chamado-')) {
          try {
            final diasRes = await client
                .from('ats_dias_trabalho')
                .select()
                .eq('chamado_id', chamado.id)
                .order('data', ascending: true);
            if (diasRes.isNotEmpty) {
              dias = (diasRes as List)
                  .map((d) => DiaTrabalho.fromMap(Map<String, dynamic>.from(d as Map)))
                  .toList();
            }
          } catch (_) {}
        }

        LogHorasCustos logHoras = LogHorasCustos(
          id: 'log-${DateTime.now().millisecondsSinceEpoch}',
          idChamado: chamado.id,
          data: dias.isNotEmpty ? dias.first.data : DateTime.now(),
          horaInicio: dias.isNotEmpty ? dias.first.horaInicio : '08:00',
          horaFim: dias.isNotEmpty ? (dias.first.horaFim ?? '17:00') : '17:00',
          kmRodado: chamado.kmEstimado ?? 0.0,
        );
        if (chamado.id.isNotEmpty && !chamado.id.startsWith('chamado-')) {
          try {
            final logRes = await client
                .from('log_horas_custos')
                .select()
                .eq('id_chamado', chamado.id)
                .order('updated_at', ascending: false)
                .limit(1)
                .maybeSingle();
            if (logRes != null) {
              logHoras = LogHorasCustos.fromJson(Map<String, dynamic>.from(logRes));
            }
          } catch (_) {}
        }

        final custosParaPdf =
            (chamado.relatorioGerenteEnviado && chamado.relatorioCustosJson != null)
                ? RelatorioCustosGerente.fromMap(chamado.relatorioCustosJson!)
                : null;

        pdfBytes = await AtsPdfService.instance.gerarRelatorioAtsPdf(
          chamado: chamado,
          logHoras: logHoras,
          diasTrabalho: dias,
          servicoExecutado: (chamado.servicoExecutado != null && chamado.servicoExecutado!.trim().isNotEmpty)
              ? chamado.servicoExecutado!.trim()
              : 'Atendimento e revisão técnica industrial concluídos.',
          assinaturaBytes: await _obterAssinaturaBytes(chamado.assinaturaUrl),
          responsavelNome: (chamado.responsavelAceiteNome != null && chamado.responsavelAceiteNome!.trim().isNotEmpty)
              ? chamado.responsavelAceiteNome!.trim()
              : (chamado.contato ?? 'Cliente Responsável'),
          videoUrl: chamado.videoUrl,
          versao: versao,
          custosGerente: custosParaPdf,
        );
      }

      await Printing.layoutPdf(
        onLayout: (_) => pdfBytes!,
        name: 'Relatorio_ATS_${chamado.numeroAts}_v$versao.pdf',
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[ChamadosList] Erro ao visualizar relatório finalizado: $e');
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Não foi possível abrir o relatório finalizado.'),
            backgroundColor: Color(0xFFDC2626),
          ),
        );
      }
    }
  }

  // ============================================================================
  // GERAÇÃO DE PDF E DISPARO DE E-MAIL VIA SUPABASE EDGE FUNCTIONS
  // ============================================================================
  Future<void> _gerarPdfEEnviarCliente(Chamado chamado) async {
    if (!chamado.relatorioGerenteEnviado) {
      final prosseguir = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: const Row(
            children: [
              Icon(Icons.schedule_rounded, color: Color(0xFFEA580C), size: 26),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Custos Finais Pendentes (Laranja)',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          content: const Text(
            'O técnico ainda não enviou o "Relatório p/ Gerente" com o fechamento de KM e custos finais deste atendimento.\n\n'
            'Quando o técnico enviar, o botão "Finalizado" ficará Verde com o valor total.\n\n'
            'Deseja aguardar o técnico ou gerar/enviar para o cliente mesmo assim?',
            style: TextStyle(fontSize: 13, height: 1.4, color: Color(0xFF334155)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Aguardar Técnico'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFEA580C),
                foregroundColor: Colors.white,
              ),
              child: const Text('Enviar Mesmo Assim'),
            ),
          ],
        ),
      );
      if (prosseguir != true) return;
    }

    setState(() => _enviandoEmailChamadoId = chamado.id);

    try {
      final client = Supabase.instance.client;
      Chamado chamadoAtual = chamado;

      if (chamado.id.isNotEmpty && !chamado.id.startsWith('chamado-')) {
        try {
          final freshRow = await client
              .from('chamados')
              .select(Chamado.selectColumnsCompletas)
              .eq('id', chamado.id)
              .maybeSingle();
          if (freshRow != null) {
            chamadoAtual = Chamado.fromMap(Map<String, dynamic>.from(freshRow));
          }
        } catch (_) {}
      }

      // 1. Busca os dias de trabalho atualizados
      List<DiaTrabalho> dias = chamadoAtual.diasTrabalho;
      if (chamadoAtual.id.isNotEmpty && !chamadoAtual.id.startsWith('chamado-')) {
        try {
          final diasRes = await client
              .from('ats_dias_trabalho')
              .select()
              .eq('chamado_id', chamadoAtual.id)
              .order('data', ascending: true);
          if (diasRes.isNotEmpty) {
            dias = (diasRes as List)
                .map((d) => DiaTrabalho.fromMap(Map<String, dynamic>.from(d as Map)))
                .toList();
          }
        } catch (e, stackTrace) {
          if (kDebugMode) {
            debugPrint('[ChamadosList] Falha ao carregar dias de trabalho da nuvem: $e\n$stackTrace');
          }
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Falha na comunicação. Não foi possível sincronizar os dias de trabalho remotos.'),
                backgroundColor: Colors.orange,
              ),
            );
          }
        }
      }

      // 2. Busca log_horas_custos real
      LogHorasCustos logHoras = LogHorasCustos(
        id: 'log-${DateTime.now().millisecondsSinceEpoch}',
        idChamado: chamadoAtual.id,
        data: dias.isNotEmpty ? dias.first.data : DateTime.now(),
        horaInicio: dias.isNotEmpty ? dias.first.horaInicio : '08:00',
        horaFim: dias.isNotEmpty ? (dias.first.horaFim ?? '17:00') : '17:00',
        kmRodado: chamadoAtual.kmEstimado ?? 0.0,
      );
      if (chamadoAtual.id.isNotEmpty && !chamadoAtual.id.startsWith('chamado-')) {
        try {
          final logRes = await client
              .from('log_horas_custos')
              .select()
              .eq('id_chamado', chamadoAtual.id)
              .order('updated_at', ascending: false)
              .limit(1)
              .maybeSingle();
          if (logRes != null) {
            logHoras = LogHorasCustos.fromJson(Map<String, dynamic>.from(logRes));
          }
        } catch (_) {}
      }

      final RelatorioCustosGerente? custosParaPdf =
          (chamadoAtual.relatorioGerenteEnviado && chamadoAtual.relatorioCustosJson != null)
              ? RelatorioCustosGerente.fromMap(chamadoAtual.relatorioCustosJson!)
              : null;

      // 3. Obtém assinatura (ou fallback transparente)
      final assinaturaBytes = await _obterAssinaturaBytes(chamadoAtual.assinaturaUrl);

      // 4. Gera o PDF oficial da ATS na versão atual com demonstrativo completo
      final versao = chamadoAtual.relatorioVersao > 0 ? chamadoAtual.relatorioVersao : 1;
      final pdfBytes = await AtsPdfService.instance.gerarRelatorioAtsPdf(
        chamado: chamadoAtual,
        logHoras: logHoras,
        diasTrabalho: dias,
        servicoExecutado: (chamadoAtual.servicoExecutado != null && chamadoAtual.servicoExecutado!.trim().isNotEmpty)
            ? chamadoAtual.servicoExecutado!.trim()
            : 'Atendimento e revisão técnica industrial concluídos.',
        assinaturaBytes: assinaturaBytes,
        responsavelNome: (chamadoAtual.responsavelAceiteNome != null && chamadoAtual.responsavelAceiteNome!.trim().isNotEmpty)
            ? chamadoAtual.responsavelAceiteNome!.trim()
            : (chamadoAtual.contato ?? 'Cliente Responsável'),
        videoUrl: chamadoAtual.videoUrl,
        versao: versao,
        custosGerente: custosParaPdf,
      );

      // 5. Upload do PDF (v$versao) para o Supabase Storage
      final cleanAts = chamadoAtual.numeroAts.replaceAll('ATS-', '').trim();
      final pdfPath = 'relatorios_ats/ats_${cleanAts}_v$versao.pdf';
      final ts = DateTime.now().millisecondsSinceEpoch;
      await client.storage.from('orcamentos').uploadBinary(
            pdfPath,
            pdfBytes,
            fileOptions: const FileOptions(contentType: 'application/pdf', upsert: true),
          );
      final pdfUrl = '${client.storage.from('orcamentos').getPublicUrl(pdfPath)}?t=$ts';

      // 6. UPDATE na tabela chamados atualizando relatorio_pdf_url (preserva orcamento_pdf_url)
      if (chamadoAtual.id.isNotEmpty && !chamadoAtual.id.startsWith('chamado-')) {
        await client.from('chamados').update({
          'relatorio_pdf_url': pdfUrl,
          'relatorio_versao': versao,
          'updated_at': DateTime.now().toIso8601String(),
        }).eq('id', chamadoAtual.id);
      } else {
        await client.from('chamados').update({
          'relatorio_pdf_url': pdfUrl,
          'relatorio_versao': versao,
          'updated_at': DateTime.now().toIso8601String(),
        }).eq('numero_ats', cleanAts);
      }

      // Atualiza o chamado no cache reativo local
      await ChamadosService.instance.atualizarChamado(
        chamadoAtual.copyWith(relatorioPdfUrl: pdfUrl, relatorioVersao: versao),
      );

      // 7. Invoca a Supabase Edge Function send-ats-pdf
      final response = await client.functions.invoke(
        'send-ats-pdf',
        body: {
          'chamado_id': chamadoAtual.id,
          'pdf_url': pdfUrl,
          'origem': 'gerente',
        },
      );

      final data = response.data;
      if (response.status != 200 || (data is Map && data['emailSent'] == false)) {
        final errMsg = (data is Map && data['error'] != null)
            ? data['error'].toString()
            : 'Falha ao disparar Edge Function: status ${response.status}';
        throw Exception(errMsg);
      }

      final destino = (data is Map &&
              data['emailDestino'] != null &&
              data['emailDestino'].toString().trim().isNotEmpty)
          ? data['emailDestino'].toString().trim()
          : (chamadoAtual.emailCliente ?? 'o e-mail do cliente');

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('PDF gerado e enviado para $destino com sucesso!'),
            backgroundColor: const Color(0xFF10B981),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } on FunctionException catch (e) {
      debugPrint('Erro Edge Function ao enviar PDF para o cliente: $e');
      final details = e.details;
      final msgErro = (details is Map && details['error'] != null)
          ? details['error'].toString()
          : (e.reasonPhrase ?? e.toString());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erro ao enviar PDF: $msgErro'),
            backgroundColor: const Color(0xFFDC2626),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Erro ao gerar e enviar PDF para o cliente: $e');
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Não foi possível enviar o PDF. Tente novamente.'),
            backgroundColor: Color(0xFFDC2626),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _enviandoEmailChamadoId = null);
      }
    }
  }

  Future<Uint8List> _obterAssinaturaBytes(String? assinaturaUrl) async {
    if (assinaturaUrl != null && assinaturaUrl.isNotEmpty) {
      try {
        final client = Supabase.instance.client;
        String path = assinaturaUrl;
        if (path.contains('/orcamentos/')) {
          path = path.split('/orcamentos/').last;
        }
        final bytes = await client.storage.from('orcamentos').download(path);
        if (bytes.isNotEmpty) return bytes;
      } catch (e, stackTrace) {
        if (kDebugMode) {
          debugPrint('[ChamadosList] Erro ao baixar assinatura do Storage: $e\n$stackTrace');
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Falha na comunicação ao carregar assinatura remota do cliente.'),
              backgroundColor: Colors.orange,
            ),
          );
        }
      }
    }
    // 1x1 Transparent PNG fallback
    return Uint8List.fromList([
      137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1,
      0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137, 0, 0, 0, 11, 73, 68, 65, 84,
      120, 1, 99, 96, 0, 0, 0, 2, 0, 1, 244, 113, 100, 166, 0, 0, 0, 0, 73, 69,
      78, 68, 174, 66, 96, 130
    ]);
  }

  void _mostrarModalAtribuirTecnico(BuildContext context, Chamado chamado) {
    if (_tecnicosDisponiveis.isEmpty) {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Nenhum Técnico Cadastrado'),
          content: const Text(
            'Para atribuir um chamado, cadastre primeiro ao menos um profissional na aba "Equipe de Técnicos em Campo".',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }

    String tecnico1Selecionado = chamado.tecnicoNome ?? _tecnicosDisponiveis.first;
    String tecnico2Selecionado = (chamado.tecnico2Nome != null && chamado.tecnico2Nome!.trim().isNotEmpty)
        ? chamado.tecnico2Nome!
        : 'Nenhum';

    showDialog(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (context, setModalState) {
          return AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEFF6FF),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(Icons.assignment_ind, color: Color(0xFF0A369D)),
                ),
                const SizedBox(width: 12),
                const Text('Atribuir Técnicos', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              ],
            ),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Ordem de Serviço Nº ${chamado.numeroAts}',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Cliente: ${chamado.razaoSocial}',
                    style: TextStyle(color: Colors.grey.shade600, fontSize: 13),
                  ),
                  Text(
                    'Equipamento: ${chamado.modeloMaquina ?? "Máquina CNC"}',
                    style: TextStyle(color: Colors.grey.shade600, fontSize: 13),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Técnico 1 (Principal):',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<String>(
                    value: _tecnicosDisponiveis.contains(tecnico1Selecionado)
                        ? tecnico1Selecionado
                        : _tecnicosDisponiveis.first,
                    decoration: InputDecoration(
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    items: _tecnicosDisponiveis.map((tec) {
                      return DropdownMenuItem(value: tec, child: Text(tec));
                    }).toList(),
                    onChanged: (val) {
                      if (val != null) {
                        setModalState(() {
                          tecnico1Selecionado = val;
                        });
                      }
                    },
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Técnico 2 (Auxiliar - Opcional):',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<String>(
                    value: (_tecnicosDisponiveis.contains(tecnico2Selecionado) || tecnico2Selecionado == 'Nenhum')
                        ? tecnico2Selecionado
                        : 'Nenhum',
                    decoration: InputDecoration(
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    items: [
                      const DropdownMenuItem(value: 'Nenhum', child: Text('Nenhum (Apenas 1 técnico)')),
                      ..._tecnicosDisponiveis.map((tec) {
                        return DropdownMenuItem(value: tec, child: Text(tec));
                      }),
                    ],
                    onChanged: (val) {
                      if (val != null) {
                        setModalState(() {
                          tecnico2Selecionado = val;
                        });
                      }
                    },
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.info_outline, size: 16, color: Color(0xFF475569)),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'O chamado passará para o status "atribuido" e será imediatamente disponibilizado no aplicativo dos técnicos selecionados.',
                            style: TextStyle(fontSize: 11, color: Color(0xFF475569)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx),
                child: const Text('Cancelar'),
              ),
              ElevatedButton(
                onPressed: () async {
                  Navigator.pop(dialogCtx);
                  final tec2 = (tecnico2Selecionado != 'Nenhum' && tecnico2Selecionado.trim().isNotEmpty)
                      ? tecnico2Selecionado.trim()
                      : null;
                  final tec1Obj = TecnicosService.instance.buscarPorNome(tecnico1Selecionado);
                  final tec2Obj = tec2 != null ? TecnicosService.instance.buscarPorNome(tec2) : null;
                  final success = await ChamadosService.instance.atribuirTecnico(
                    chamadoId: chamado.id,
                    tecnicoNome: tecnico1Selecionado,
                    tecnicoId: tec1Obj?.id,
                    tecnico2Nome: tec2,
                    tecnico2Id: tec2Obj?.id,
                  );

                  if (context.mounted && success) {
                    final msg = tec2 != null
                        ? 'Chamado Nº ${chamado.numeroAts} atribuído aos técnicos $tecnico1Selecionado e $tec2 com sucesso!'
                        : 'Chamado Nº ${chamado.numeroAts} atribuído a $tecnico1Selecionado com sucesso!';
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(msg),
                        backgroundColor: const Color(0xFF10B981),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  }
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0A369D),
                  foregroundColor: Colors.white,
                ),
                child: const Text('Confirmar Atribuição'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _copiarLinkAprovacao(BuildContext context, Chamado chamado) async {
    final url = UrlHelper.buildOrcamentoUrl(chamado.tokenUrl);
    await Clipboard.setData(ClipboardData(text: url));

    final carimbo = 'Link copiado em ${DateFormat('dd/MM/yyyy às HH:mm').format(DateTime.now())}';
    await ChamadosService.instance.registrarEnvioLink(
      chamadoId: chamado.id,
      anotacao: carimbo,
    );

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Link de aprovação copiado! Status alterado para Orçamento Enviado.\n$url'),
          backgroundColor: const Color(0xFF0A369D),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 4),
          action: SnackBarAction(
            label: 'OK',
            textColor: Colors.white,
            onPressed: () {},
          ),
        ),
      );
    }
  }

  Future<void> _compartilharWhatsApp(BuildContext context, Chamado chamado) async {
    final url = UrlHelper.buildOrcamentoUrl(chamado.tokenUrl);
    final destinatario = (chamado.contato != null && chamado.contato!.trim().isNotEmpty)
        ? chamado.contato!.trim()
        : chamado.razaoSocial;
    final equipamento = (chamado.modeloMaquina != null && chamado.modeloMaquina!.trim().isNotEmpty)
        ? '${chamado.fabricante ?? "Pmach"} - ${chamado.modeloMaquina}'
        : 'Máquina CNC Industrial';

    final mensagem = '''
Olá, $destinatario!

Segue o link para conferência e aprovação digital da Proposta Comercial / O.S. Nº ${chamado.numeroAts}.

🔧 Equipamento: $equipamento
🏢 Empresa: ${chamado.razaoSocial}

Link da Proposta:
$url

Por favor, acesse o link acima para conferir os dados cadastrais da empresa e realizar a assinatura eletrônica da proposta. O atendimento técnico será imediatamente programado após a confirmação.
'''.trim();

    String phoneParam = '';
    if (chamado.telefone != null && chamado.telefone!.trim().isNotEmpty) {
      final apenasDigitos = chamado.telefone!.replaceAll(RegExp(r'\D'), '');
      if (apenasDigitos.length >= 10) {
        final ddi = apenasDigitos.startsWith('55') ? apenasDigitos : '55$apenasDigitos';
        phoneParam = 'phone=$ddi&';
      }
    }

    final carimbo = 'Enviado via WhatsApp em ${DateFormat('dd/MM/yyyy às HH:mm').format(DateTime.now())}';
    await ChamadosService.instance.registrarEnvioLink(
      chamadoId: chamado.id,
      anotacao: carimbo,
    );

    final whatsappUrl = Uri.parse('https://api.whatsapp.com/send?${phoneParam}text=${Uri.encodeComponent(mensagem)}');

    try {
      final launched = await launchUrl(whatsappUrl, mode: LaunchMode.externalApplication);
      if (!launched && context.mounted) {
        await launchUrl(whatsappUrl, mode: LaunchMode.platformDefault);
      }
    } catch (e, stackTrace) {
      if (kDebugMode) {
        debugPrint('[ChamadosList] Erro ao abrir WhatsApp: $e\n$stackTrace');
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Não foi possível abrir o WhatsApp. O link foi copiado para sua área de transferência.'),
            backgroundColor: Color(0xFF0A369D),
          ),
        );
        await _copiarLinkAprovacao(context, chamado);
      }
    }
  }

  void _mostrarModalNovaProposta(BuildContext context) {
    final formKey = GlobalKey<FormState>();
    final contatoCtrl = TextEditingController();
    final emailCtrl = TextEditingController();
    final telefoneCtrl = TextEditingController();
    final maquinaCtrl = TextEditingController();
    final defeitoCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: const Color(0xFFEFF6FF),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.request_quote_outlined, color: Color(0xFF0A369D)),
            ),
            const SizedBox(width: 12),
            const Text('Nova Proposta Comercial', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ],
        ),
        content: SizedBox(
          width: 500,
          child: Form(
            key: formKey,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.info_outline, size: 16, color: Color(0xFF475569)),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'A proposta será aberta com status Pendente de Envio para validação e assinatura do cliente antes da alocação de técnico.',
                            style: TextStyle(fontSize: 11, color: Color(0xFF475569)),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: contatoCtrl,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: 'Cliente / Solicitante *',
                      hintText: 'Ex: Indústria Haas / Roberto Mendes',
                      prefixIcon: const Icon(Icons.person_outline, size: 18),
                      filled: true,
                      fillColor: const Color(0xFFF8FAFC),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty) ? 'Informe o nome do cliente / solicitante' : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: 'E-mail do Cliente',
                      hintText: 'cliente@empresa.com.br',
                      prefixIcon: const Icon(Icons.email_outlined, size: 18),
                      filled: true,
                      fillColor: const Color(0xFFF8FAFC),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: telefoneCtrl,
                          decoration: InputDecoration(
                            labelText: 'Telefone / WhatsApp',
                            hintText: '(47) 99999-0000',
                            prefixIcon: const Icon(Icons.phone_outlined, size: 18),
                            filled: true,
                            fillColor: const Color(0xFFF8FAFC),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextFormField(
                          controller: maquinaCtrl,
                          decoration: InputDecoration(
                            labelText: 'Máquina / Modelo',
                            hintText: 'Ex: Haas CNC ST-20',
                            prefixIcon: const Icon(Icons.precision_manufacturing_outlined, size: 18),
                            filled: true,
                            fillColor: const Color(0xFFF8FAFC),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: defeitoCtrl,
                    maxLines: 2,
                    decoration: InputDecoration(
                      labelText: 'Defeito Breve / Ocorrência',
                      hintText: 'Descreva a anomalia ou serviço solicitado',
                      filled: true,
                      fillColor: const Color(0xFFF8FAFC),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                      contentPadding: const EdgeInsets.all(12),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('Cancelar'),
          ),
          ElevatedButton.icon(
            onPressed: () async {
              if (formKey.currentState?.validate() ?? false) {
                Navigator.pop(dialogCtx);
                final novo = await ChamadosService.instance.criarNovoChamado(
                  contato: contatoCtrl.text.trim(),
                  emailCliente: emailCtrl.text.trim().isNotEmpty ? emailCtrl.text.trim() : null,
                  telefone: telefoneCtrl.text.trim(),
                  modeloMaquina: maquinaCtrl.text.trim(),
                  defeitoRelatado: defeitoCtrl.text.trim(),
                );

                if (context.mounted) {
                  final msg = novo.pendingSync
                      ? 'Nova Proposta O.S. Nº ${novo.numeroAts} salva localmente (offline/pendente de sincronização com o banco).'
                      : 'Nova Proposta O.S. Nº ${novo.numeroAts} criada com sucesso!';
                  final cor = novo.pendingSync ? Colors.orange.shade800 : const Color(0xFF10B981);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(msg),
                      backgroundColor: cor,
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                }
              }
            },
            icon: const Icon(Icons.link, size: 18),
            label: const Text('Gerar Link de Proposta'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF0A369D),
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmarExclusaoChamado(BuildContext context, Chamado chamado) async {
    final atsLabel = chamado.numeroAts.toUpperCase().startsWith('ATS-')
        ? chamado.numeroAts
        : 'ATS-${chamado.numeroAts}';
    final tecnicosVinculados = [
      if (chamado.tecnicoNome != null && chamado.tecnicoNome!.trim().isNotEmpty)
        chamado.tecnicoNome!.trim(),
      if (chamado.tecnico2Nome != null && chamado.tecnico2Nome!.trim().isNotEmpty)
        chamado.tecnico2Nome!.trim(),
    ];

    final confirmar = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: const Row(
          children: [
            Icon(Icons.delete_forever_rounded, color: Color(0xFFDC2626), size: 26),
            SizedBox(width: 8),
            Text('Excluir Chamado?', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
          ],
        ),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Deseja apagar definitivamente o chamado $atsLabel?',
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: Color(0xFF0F172A)),
              ),
              const SizedBox(height: 6),
              Text(
                'Cliente: ${chamado.razaoSocial}',
                style: const TextStyle(fontSize: 13, color: Color(0xFF475569)),
              ),
              const SizedBox(height: 12),
              if (tecnicosVinculados.isNotEmpty) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFFFCA5A5)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.warning_amber_rounded, color: Color(0xFFDC2626), size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Este chamado está vinculado a: ${tecnicosVinculados.join(", ")}. Ao apagar, ele também será removido da tela do(s) técnico(s), junto com todos os registros vinculados e PDFs aprovados.',
                          style: const TextStyle(fontSize: 12, color: Color(0xFF991B1B), fontWeight: FontWeight.w500),
                        ),
                      ),
                    ],
                  ),
                ),
              ] else ...[
                const Text(
                  'Esta ação apagará permanentemente o chamado, registros vinculados e PDFs aprovados do sistema e não pode ser desfeita.',
                  style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
              foregroundColor: Colors.white,
            ),
            child: const Text('Apagar Definitivamente'),
          ),
        ],
      ),
    );

    if (confirmar != true || !mounted) return;

    setState(() => _excluindoChamadoId = chamado.id);
    try {
      final sucesso = await ChamadosService.instance.excluirChamado(chamado);
      if (mounted) {
        ScaffoldMessenger.of(this.context).showSnackBar(
          SnackBar(
            content: Text(
              sucesso
                  ? 'Chamado $atsLabel excluído definitivamente.'
                  : (ChamadosService.instance.syncErrorNotifier.value ??
                      'Erro ao excluir o chamado $atsLabel.'),
            ),
            backgroundColor: sucesso ? const Color(0xFF10B981) : const Color(0xFFDC2626),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _excluindoChamadoId = null);
      }
    }
  }
}
