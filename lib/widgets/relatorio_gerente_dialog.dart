import 'dart:convert';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/chamado.dart';
import '../models/custo_tecnico_equipe.dart';
import '../models/dia_trabalho.dart';
import '../models/log_horas_custos.dart';
import '../models/relatorio_custos_gerente.dart';
import '../services/ats_pdf_service.dart';
import '../services/chamados_service.dart';
import '../services/custos_equipe_service.dart';
import '../services/offline_storage_service.dart';
import '../services/planilha_reembolso_service.dart';
import '../services/storage_url_helper.dart';

/// Modal de fechamento de custos do atendimento preenchido pelo técnico após
/// concluir o serviço ("Relatório p/ Gerente"). Ao enviar, atualiza KM/despesas,
/// calcula o custo total gerado, regenera o PDF final e muda a barra do gerente
/// de Laranja para Verde.
class RelatorioGerenteDialog extends StatefulWidget {
  final Chamado chamado;
  final bool isGerente;

  const RelatorioGerenteDialog({
    super.key,
    required this.chamado,
    this.isGerente = false,
  });

  @override
  State<RelatorioGerenteDialog> createState() => _RelatorioGerenteDialogState();
}

class _RelatorioGerenteDialogState extends State<RelatorioGerenteDialog> {
  final _currencyFormat = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');

  bool _carregando = true;
  bool _salvando = false;
  bool _baixandoPdf = false;
  bool _marcarEnviadoVerde = false;

  late Chamado _chamadoAtual;
  List<DiaTrabalho> _diasTrabalho = [];
  DateTime _dataReferencia = DateTime.now();
  String _horaInicioRef = '08:00';
  String _horaFimRef = '17:00';

  // Auxiliar opcional para cálculo de KM (Saída / Chegada)
  final _kmSaidaCtrl = TextEditingController();
  final _kmChegadaCtrl = TextEditingController();

  // Controladores principais de custos e horas
  final _kmTotalCtrl = TextEditingController(text: '0.0');
  final _taxaKmCtrl = TextEditingController(text: '3.20');
  final _pedagioCtrl = TextEditingController(text: '0.00');
  final _refeicaoCtrl = TextEditingController(text: '0.00');
  final _hospedagemCtrl = TextEditingController(text: '0.00');
  final _pecasOutrosCtrl = TextEditingController(text: '0.00');

  final _horasNormaisCtrl = TextEditingController(text: '0.00');
  final _taxaNormalCtrl = TextEditingController(text: '306.00');
  final _horasExtrasCtrl = TextEditingController(text: '0.00');
  final _taxaExtraCtrl = TextEditingController(text: '459.00');
  final _horasEspeciaisCtrl = TextEditingController(text: '0.00');
  final _taxaEspecialCtrl = TextEditingController(text: '612.00');
  final _horasViagemCtrl = TextEditingController(text: '0.00');
  final _taxaViagemCtrl = TextEditingController(text: '306.00');

  final _observacoesCtrl = TextEditingController();
  final _despesasEquipeCtrl = TextEditingController(text: '0.00');
  List<CustoTecnicoEquipe> _custosEquipe = [];
  StatusCustosEquipeChamado? _statusEquipe;
  String _descontoTipo = 'valor';
  final _descontoValorCtrl = TextEditingController(text: '0.00');
  final _descontoMotivoCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _chamadoAtual = widget.chamado;
    for (final ctrl in [
      _kmTotalCtrl,
      _taxaKmCtrl,
      _pedagioCtrl,
      _refeicaoCtrl,
      _hospedagemCtrl,
      _pecasOutrosCtrl,
      _horasNormaisCtrl,
      _taxaNormalCtrl,
      _horasExtrasCtrl,
      _taxaExtraCtrl,
      _horasEspeciaisCtrl,
      _taxaEspecialCtrl,
      _horasViagemCtrl,
      _taxaViagemCtrl,
      _despesasEquipeCtrl,
      _descontoValorCtrl,
    ]) {
      ctrl.addListener(_recalcular);
    }
    _kmSaidaCtrl.addListener(_onKmSaidaChegadaChanged);
    _kmChegadaCtrl.addListener(_onKmSaidaChegadaChanged);

    _carregarDadosCompletos();
  }

  void _recalcular() {
    if (mounted) setState(() {});
  }

  void _onKmSaidaChegadaChanged() {
    final saida = _parseDouble(_kmSaidaCtrl.text);
    final chegada = _parseDouble(_kmChegadaCtrl.text);
    if (_kmSaidaCtrl.text.trim().isNotEmpty &&
        _kmChegadaCtrl.text.trim().isNotEmpty &&
        chegada >= saida) {
      final diff = (chegada - saida).toStringAsFixed(1);
      if (_kmTotalCtrl.text != diff) {
        _kmTotalCtrl.text = diff;
      }
    }
  }

  double _parseDouble(String raw, [double fallback = 0.0]) {
    final cleaned = raw.trim().replaceAll(',', '.');
    if (cleaned.isEmpty) return fallback;
    return double.tryParse(cleaned) ?? fallback;
  }

  @override
  void dispose() {
    _kmSaidaCtrl.dispose();
    _kmChegadaCtrl.dispose();
    _kmTotalCtrl.dispose();
    _taxaKmCtrl.dispose();
    _pedagioCtrl.dispose();
    _refeicaoCtrl.dispose();
    _hospedagemCtrl.dispose();
    _pecasOutrosCtrl.dispose();
    _horasNormaisCtrl.dispose();
    _taxaNormalCtrl.dispose();
    _horasExtrasCtrl.dispose();
    _taxaExtraCtrl.dispose();
    _horasEspeciaisCtrl.dispose();
    _taxaEspecialCtrl.dispose();
    _horasViagemCtrl.dispose();
    _taxaViagemCtrl.dispose();
    _observacoesCtrl.dispose();
    _despesasEquipeCtrl.dispose();
    _descontoValorCtrl.dispose();
    _descontoMotivoCtrl.dispose();
    super.dispose();
  }

  Future<void> _carregarDadosCompletos() async {
    double km = 0.0;
    double pedagio = 0.0;
    double refeicao = 0.0;
    double hospedagem = 0.0;
    double pecasOutros = 0.0;
    String observacoes = '';

    final local = OfflineStorageService.instance.obterAtendimento(_chamadoAtual.id);
    if (local != null) {
      km = (local['km_rodado'] as num?)?.toDouble() ??
          _parseDouble(local['km_rodado']?.toString() ?? '');
      pedagio = (local['pedagio'] as num?)?.toDouble() ??
          _parseDouble(local['pedagio']?.toString() ?? '');
      refeicao = (local['refeicao'] as num?)?.toDouble() ??
          _parseDouble(local['refeicao']?.toString() ?? '');
      hospedagem = (local['hospedagem'] as num?)?.toDouble() ??
          _parseDouble(local['hospedagem']?.toString() ?? '');
      pecasOutros = (local['outros_custos'] as num?)?.toDouble() ??
          _parseDouble(local['outros_custos']?.toString() ?? '');
      observacoes = local['observacoes']?.toString() ?? '';
      if (_chamadoAtual.diasTrabalho.isEmpty && local['dias_trabalho'] is List) {
        _diasTrabalho = (local['dias_trabalho'] as List)
            .map((e) => DiaTrabalho.fromMap(Map<String, dynamic>.from(e as Map)))
            .toList();
      }
    }

    if (_diasTrabalho.isEmpty) {
      _diasTrabalho = List<DiaTrabalho>.from(_chamadoAtual.diasTrabalho);
    }

    try {
      final connectivity = await Connectivity().checkConnectivity();
      final online = !connectivity.contains(ConnectivityResult.none) && connectivity.isNotEmpty;
      if (online && _chamadoAtual.id.isNotEmpty && !_chamadoAtual.id.startsWith('c-')) {
        final client = Supabase.instance.client;
        final cRow = await client
            .from('chamados')
            .select(Chamado.selectColumnsCompletas)
            .eq('id', _chamadoAtual.id)
            .maybeSingle();
        if (cRow != null) {
          _chamadoAtual = Chamado.fromMap(Map<String, dynamic>.from(cRow));
        }

        final diasRes = await client
            .from('ats_dias_trabalho')
            .select()
            .eq('chamado_id', _chamadoAtual.id)
            .order('data', ascending: true)
            .order('hora_inicio', ascending: true);
        if (diasRes.isNotEmpty) {
          _diasTrabalho = (diasRes as List)
              .map((d) => DiaTrabalho.fromMap(Map<String, dynamic>.from(d as Map)))
              .toList();
        }

        final logRes = await client
            .from('log_horas_custos')
            .select()
            .eq('id_chamado', _chamadoAtual.id)
            .order('updated_at', ascending: false)
            .limit(1)
            .maybeSingle();
        if (logRes != null) {
          km = (logRes['km_rodado'] as num?)?.toDouble() ?? km;
          pedagio = (logRes['pedagio'] as num?)?.toDouble() ?? pedagio;
          refeicao = (logRes['refeicao'] as num?)?.toDouble() ?? refeicao;
          hospedagem = (logRes['hospedagem'] as num?)?.toDouble() ?? hospedagem;
          pecasOutros = (logRes['outros_custos'] as num?)?.toDouble() ?? pecasOutros;
          if (logRes['observacoes'] != null && logRes['observacoes'].toString().trim().isNotEmpty) {
            observacoes = logRes['observacoes'].toString();
          }
          if (logRes['data'] != null) {
            _dataReferencia = DateTime.tryParse(logRes['data'].toString()) ?? _dataReferencia;
          }
          _horaInicioRef = logRes['hora_inicio']?.toString() ?? _horaInicioRef;
          _horaFimRef = logRes['hora_fim']?.toString() ?? _horaFimRef;
        }
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[RelatorioGerenteDialog] Aviso ao sincronizar dados da nuvem: $e');
      }
    }

    if (_diasTrabalho.isNotEmpty) {
      _dataReferencia = _diasTrabalho.first.data;
      _horaInicioRef = _diasTrabalho.first.horaInicio;
      _horaFimRef = _diasTrabalho.first.horaFim ?? '17:00';
    }

    if (_chamadoAtual.relatorioCustosJson != null) {
      final salvo = RelatorioCustosGerente.fromMap(_chamadoAtual.relatorioCustosJson!);
      _kmTotalCtrl.text = salvo.kmRodado.toStringAsFixed(1);
      _taxaKmCtrl.text = salvo.taxaKm.toStringAsFixed(2);
      _pedagioCtrl.text = salvo.pedagio.toStringAsFixed(2);
      _refeicaoCtrl.text = salvo.refeicao.toStringAsFixed(2);
      _hospedagemCtrl.text = salvo.hospedagem.toStringAsFixed(2);
      _pecasOutrosCtrl.text = salvo.pecasOutros.toStringAsFixed(2);
      _horasNormaisCtrl.text = salvo.horasNormais.toStringAsFixed(2);
      _taxaNormalCtrl.text = salvo.taxaHoraNormal.toStringAsFixed(2);
      _horasExtrasCtrl.text = salvo.horasExtras.toStringAsFixed(2);
      _taxaExtraCtrl.text = salvo.taxaHoraExtra.toStringAsFixed(2);
      _horasEspeciaisCtrl.text = salvo.horasEspeciais.toStringAsFixed(2);
      _taxaEspecialCtrl.text = salvo.taxaHoraEspecial.toStringAsFixed(2);
      _horasViagemCtrl.text = salvo.horasViagem.toStringAsFixed(2);
      _taxaViagemCtrl.text = salvo.taxaHoraViagem.toStringAsFixed(2);
      _despesasEquipeCtrl.text = salvo.despesasEquipeAdicionais.toStringAsFixed(2);
      _descontoTipo = salvo.descontoTipo;
      _descontoValorCtrl.text = salvo.descontoValor.toStringAsFixed(2);
      _descontoMotivoCtrl.text = salvo.descontoMotivo ?? '';
      _observacoesCtrl.text = salvo.observacoes ?? observacoes;
    } else {
      int totalMinutosTrab = 0;
      int totalMinutosViagem = 0;
      for (final d in _diasTrabalho) {
        final mult = d.numeroTecnicos > 0 ? d.numeroTecnicos : 1;
        totalMinutosTrab += d.horasLiquidasMinutos * mult;
        totalMinutosViagem += d.horasViagemMinutos * mult;
      }

      if (km <= 0 && (_chamadoAtual.kmEstimado ?? 0) > 0) {
        km = _chamadoAtual.kmEstimado!;
      }

      _kmTotalCtrl.text = km.toStringAsFixed(1);
      _taxaKmCtrl.text = _chamadoAtual.taxaKm.toStringAsFixed(2);
      _pedagioCtrl.text = pedagio.toStringAsFixed(2);
      _refeicaoCtrl.text = refeicao.toStringAsFixed(2);
      _hospedagemCtrl.text = hospedagem.toStringAsFixed(2);
      _pecasOutrosCtrl.text = pecasOutros.toStringAsFixed(2);

      _horasNormaisCtrl.text = (totalMinutosTrab / 60.0).toStringAsFixed(2);
      _taxaNormalCtrl.text = _chamadoAtual.taxaHorariaComercial.toStringAsFixed(2);
      _horasExtrasCtrl.text = '0.00';
      _taxaExtraCtrl.text = _chamadoAtual.taxaHorariaExtra.toStringAsFixed(2);
      _horasEspeciaisCtrl.text = '0.00';
      _taxaEspecialCtrl.text = _chamadoAtual.taxaHorariaEspecial.toStringAsFixed(2);
      _horasViagemCtrl.text = (totalMinutosViagem / 60.0).toStringAsFixed(2);
      _taxaViagemCtrl.text = _chamadoAtual.taxaHorariaComercial.toStringAsFixed(2);
      _observacoesCtrl.text = observacoes;
    }

    // Carrega gastos individuais da equipe técnica e pendências
    _custosEquipe = await CustosEquipeService.instance.carregarPorChamado(_chamadoAtual.id);
    final statusMap = await CustosEquipeService.instance.carregarStatusPorChamados([_chamadoAtual]);
    _statusEquipe = statusMap[_chamadoAtual.id];
    final principalId = (_chamadoAtual.tecnicoId ?? '').trim();
    final taxaKmAtual = _parseDouble(_taxaKmCtrl.text, _chamadoAtual.taxaKm);
    double somaEquipeAux = 0.0;
    for (final item in _custosEquipe) {
      if (item.tecnicoId != principalId && !item.semGastos) {
        somaEquipeAux += item.calcularSubtotal(taxaKm: taxaKmAtual);
      }
    }
    if (somaEquipeAux > 0) {
      _despesasEquipeCtrl.text = somaEquipeAux.toStringAsFixed(2);
    }

    if (mounted) {
      setState(() {
        _marcarEnviadoVerde = _chamadoAtual.relatorioGerenteEnviado;
        _carregando = false;
      });
    }
  }

  RelatorioCustosGerente _construirCustosAtuais() {
    final descontoValor =
        widget.isGerente ? _parseDouble(_descontoValorCtrl.text) : 0.0;
    final descontoTipo = widget.isGerente ? _descontoTipo : 'valor';
    final descontoMotivo = widget.isGerente ? _descontoMotivoCtrl.text.trim() : null;

    return RelatorioCustosGerente(
      horasNormais: _parseDouble(_horasNormaisCtrl.text),
      taxaHoraNormal: _parseDouble(_taxaNormalCtrl.text, _chamadoAtual.taxaHorariaComercial),
      horasExtras: _parseDouble(_horasExtrasCtrl.text),
      taxaHoraExtra: _parseDouble(_taxaExtraCtrl.text, _chamadoAtual.taxaHorariaExtra),
      horasEspeciais: _parseDouble(_horasEspeciaisCtrl.text),
      taxaHoraEspecial: _parseDouble(_taxaEspecialCtrl.text, _chamadoAtual.taxaHorariaEspecial),
      horasViagem: _parseDouble(_horasViagemCtrl.text),
      taxaHoraViagem: _parseDouble(_taxaViagemCtrl.text),
      kmRodado: _parseDouble(_kmTotalCtrl.text),
      taxaKm: _parseDouble(_taxaKmCtrl.text, _chamadoAtual.taxaKm),
      pedagio: _parseDouble(_pedagioCtrl.text),
      refeicao: _parseDouble(_refeicaoCtrl.text),
      hospedagem: _parseDouble(_hospedagemCtrl.text),
      pecasOutros: _parseDouble(_pecasOutrosCtrl.text),
      despesasEquipeAdicionais: _parseDouble(_despesasEquipeCtrl.text),
      equipeCustosDetalhe: _custosEquipe.map((e) => e.toUpsertMap()).toList(),
      descontoTipo: descontoTipo,
      descontoValor: descontoValor,
      descontoMotivo: descontoMotivo,
      observacoes: _observacoesCtrl.text.trim(),
      enviadoEm: DateTime.now(),
    );
  }

  Future<void> _visualizarOuBaixarPdf() async {
    setState(() => _baixandoPdf = true);
    try {
      final custos = _construirCustosAtuais();
      final versao = _chamadoAtual.relatorioVersao > 0 ? _chamadoAtual.relatorioVersao : 1;
      final logHoras = LogHorasCustos(
        id: 'preview-${DateTime.now().millisecondsSinceEpoch}',
        idChamado: _chamadoAtual.id,
        data: _dataReferencia,
        horaInicio: _horaInicioRef,
        horaFim: _horaFimRef,
        kmRodado: custos.kmRodado,
        pedagio: custos.pedagio,
        refeicao: custos.refeicao,
        hospedagem: custos.hospedagem,
        outrosCustos: custos.pecasOutros,
        observacoes: custos.observacoes,
      );

      final assinaturaBytes = await _obterAssinaturaPreservadaBytes();
      final pdfBytes = await AtsPdfService.instance.gerarRelatorioAtsPdf(
        chamado: _chamadoAtual,
        logHoras: logHoras,
        diasTrabalho: _diasTrabalho,
        servicoExecutado: (_chamadoAtual.servicoExecutado != null &&
                _chamadoAtual.servicoExecutado!.trim().isNotEmpty)
            ? _chamadoAtual.servicoExecutado!.trim()
            : 'Atendimento e revisão técnica industrial concluídos.',
        assinaturaBytes: assinaturaBytes,
        responsavelNome: (_chamadoAtual.responsavelAceiteNome != null &&
                _chamadoAtual.responsavelAceiteNome!.trim().isNotEmpty)
            ? _chamadoAtual.responsavelAceiteNome!.trim()
            : (_chamadoAtual.contato ?? 'Cliente Responsável'),
        videoUrl: _chamadoAtual.videoUrl ?? 'https://pmach.com.br/ats/video/${_chamadoAtual.numeroAts}',
        versao: versao,
        custosGerente: custos,
      );

      await Printing.layoutPdf(
        onLayout: (_) => pdfBytes,
        name: 'Relatorio_ATS_${_chamadoAtual.numeroAts}_v$versao.pdf',
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[RelatorioGerenteDialog] Erro ao gerar PDF para download: $e');
      }
      // Carrega gastos individuais da equipe técnica e pendências
    _custosEquipe = await CustosEquipeService.instance.carregarPorChamado(_chamadoAtual.id);
    final statusMap = await CustosEquipeService.instance.carregarStatusPorChamados([_chamadoAtual]);
    _statusEquipe = statusMap[_chamadoAtual.id];
    final principalId = (_chamadoAtual.tecnicoId ?? '').trim();
    final taxaKmAtual = _parseDouble(_taxaKmCtrl.text, _chamadoAtual.taxaKm);
    double somaEquipeAux = 0.0;
    for (final item in _custosEquipe) {
      if (item.tecnicoId != principalId && !item.semGastos) {
        somaEquipeAux += item.calcularSubtotal(taxaKm: taxaKmAtual);
      }
    }
    if (somaEquipeAux > 0) {
      _despesasEquipeCtrl.text = somaEquipeAux.toStringAsFixed(2);
    }

    if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Não foi possível gerar o PDF para visualização/download.'),
            backgroundColor: Color(0xFFDC2626),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      // Carrega gastos individuais da equipe técnica e pendências
    _custosEquipe = await CustosEquipeService.instance.carregarPorChamado(_chamadoAtual.id);
    final statusMap = await CustosEquipeService.instance.carregarStatusPorChamados([_chamadoAtual]);
    _statusEquipe = statusMap[_chamadoAtual.id];
    final principalId = (_chamadoAtual.tecnicoId ?? '').trim();
    final taxaKmAtual = _parseDouble(_taxaKmCtrl.text, _chamadoAtual.taxaKm);
    double somaEquipeAux = 0.0;
    for (final item in _custosEquipe) {
      if (item.tecnicoId != principalId && !item.semGastos) {
        somaEquipeAux += item.calcularSubtotal(taxaKm: taxaKmAtual);
      }
    }
    if (somaEquipeAux > 0) {
      _despesasEquipeCtrl.text = somaEquipeAux.toStringAsFixed(2);
    }

    if (mounted) {
        setState(() => _baixandoPdf = false);
      }
    }
  }

  Future<Uint8List> _obterAssinaturaPreservadaBytes() async {
    final local = OfflineStorageService.instance.obterAtendimento(_chamadoAtual.id);
    if (local != null &&
        local['assinatura_png_base64'] != null &&
        local['assinatura_png_base64'].toString().isNotEmpty) {
      try {
        final decoded = base64Decode(local['assinatura_png_base64'].toString());
        if (decoded.length >= 8 &&
            decoded[0] == 0x89 &&
            decoded[1] == 0x50 &&
            decoded[2] == 0x4E &&
            decoded[3] == 0x47) {
          return decoded;
        }
      } catch (_) {}
    }

    final url = _chamadoAtual.assinaturaUrl?.trim();
    if (url != null && url.isNotEmpty && !url.contains('storage.local')) {
      try {
        String path = url;
        if (path.contains('/orcamentos/')) {
          path = path.split('/orcamentos/').last.split('?').first;
          try {
            path = Uri.decodeFull(path);
          } catch (_) {}
          path = path.replaceFirst(RegExp(r'^/+'), '').trim();
        }
        final downloaded = await Supabase.instance.client.storage
            .from('orcamentos')
            .download(path);
        if (downloaded.isNotEmpty) return downloaded;
      } catch (_) {}
    }

    // Fallback mínimo transparente 1x1 PNG
    return Uint8List.fromList([
      137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1,
      0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137, 0, 0, 0, 11, 73, 68, 65, 84,
      120, 1, 99, 96, 0, 0, 0, 2, 0, 1, 244, 113, 100, 166, 0, 0, 0, 0, 73, 69,
      78, 68, 174, 66, 96, 130
    ]);
  }

  Future<void> _enviarRelatorioParaGerente() async {
    setState(() => _salvando = true);

    try {
      final custos = _construirCustosAtuais();
      final custosMap = custos.toMap();
      final totalGerado = custos.custoTotalGerado;
      final versao = _chamadoAtual.relatorioVersao > 0 ? _chamadoAtual.relatorioVersao : 1;

      final logHoras = LogHorasCustos(
        id: 'log-${DateTime.now().millisecondsSinceEpoch}',
        idChamado: _chamadoAtual.id,
        data: _dataReferencia,
        horaInicio: _horaInicioRef,
        horaFim: _horaFimRef,
        kmRodado: custos.kmRodado,
        pedagio: custos.pedagio,
        refeicao: custos.refeicao,
        hospedagem: custos.hospedagem,
        outrosCustos: custos.pecasOutros,
        observacoes: custos.observacoes,
      );

      // 1. Atualiza cache local no Hive
      final existingLocal = OfflineStorageService.instance.obterAtendimento(_chamadoAtual.id) ?? {};
      await OfflineStorageService.instance.salvarAtendimentoLocal(
        id: _chamadoAtual.id,
        dados: {
          ...existingLocal,
          'chamado_id': _chamadoAtual.id,
          'numero_ats': _chamadoAtual.numeroAts,
          'km_rodado': custos.kmRodado,
          'pedagio': custos.pedagio,
          'refeicao': custos.refeicao,
          'hospedagem': custos.hospedagem,
          'outros_custos': custos.pecasOutros,
          if (custos.observacoes != null) 'observacoes': custos.observacoes,
        },
        pendingSync: true,
      );

      final connectivity = await Connectivity().checkConnectivity();
      final isOffline = connectivity.contains(ConnectivityResult.none) || connectivity.isEmpty;

      String? pdfUrl = _chamadoAtual.relatorioPdfUrl;

      if (!isOffline) {
        final client = Supabase.instance.client;

        // 2. Atualiza log_horas_custos no Supabase
        if (_chamadoAtual.id.isNotEmpty && !_chamadoAtual.id.startsWith('c-')) {
          await client.from('log_horas_custos').delete().eq('id_chamado', _chamadoAtual.id);
          await client.from('log_horas_custos').insert({
            'id_chamado': _chamadoAtual.id,
            'data': '${_dataReferencia.year.toString().padLeft(4, '0')}-${_dataReferencia.month.toString().padLeft(2, '0')}-${_dataReferencia.day.toString().padLeft(2, '0')}',
            'hora_inicio': _horaInicioRef,
            'hora_fim': _horaFimRef,
            'km_rodado': custos.kmRodado,
            'pedagio': custos.pedagio,
            'refeicao': custos.refeicao,
            'hospedagem': custos.hospedagem,
            'outros_custos': custos.pecasOutros,
            if (custos.observacoes != null && custos.observacoes!.isNotEmpty)
              'observacoes': custos.observacoes,
          });
        }

        // 3. Regenera PDF da versão atual com Demonstrativo de Custos e Assinatura preservada
        try {
          final assinaturaBytes = await _obterAssinaturaPreservadaBytes();
          final pdfBytes = await AtsPdfService.instance.gerarRelatorioAtsPdf(
            chamado: _chamadoAtual,
            logHoras: logHoras,
            diasTrabalho: _diasTrabalho,
            servicoExecutado: (_chamadoAtual.servicoExecutado != null &&
                    _chamadoAtual.servicoExecutado!.trim().isNotEmpty)
                ? _chamadoAtual.servicoExecutado!.trim()
                : 'Atendimento e revisão técnica industrial concluídos.',
            assinaturaBytes: assinaturaBytes,
            responsavelNome: (_chamadoAtual.responsavelAceiteNome != null &&
                    _chamadoAtual.responsavelAceiteNome!.trim().isNotEmpty)
                ? _chamadoAtual.responsavelAceiteNome!.trim()
                : (_chamadoAtual.contato ?? 'Cliente Responsável'),
            videoUrl: _chamadoAtual.videoUrl ?? 'https://pmach.com.br/ats/video/${_chamadoAtual.numeroAts}',
            versao: versao,
            custosGerente: custos,
          );

          final pdfPath = 'relatorios_ats/${_chamadoAtual.id}/${const Uuid().v4()}.pdf';
          await client.storage.from(StorageUrlHelper.privateBucket).uploadBinary(
                pdfPath,
                pdfBytes,
                fileOptions: const FileOptions(contentType: 'application/pdf', upsert: false),
              );
          pdfUrl = '${StorageUrlHelper.privatePrefix}$pdfPath';
        } catch (pdfErr) {
          if (kDebugMode) {
            debugPrint('[RelatorioGerenteDialog] Aviso ao atualizar PDF com custos: $pdfErr');
          }
        }

        await OfflineStorageService.instance.marcarSincronizado(_chamadoAtual.id);
      }

      // 4. Registra cálculo de custos no chamado (mantém ou marca Verde conforme status/confirmação)
      await ChamadosService.instance.registrarRelatorioGerente(
        chamadoId: _chamadoAtual.id,
        numeroAts: _chamadoAtual.numeroAts,
        custoTotalGerado: totalGerado,
        relatorioCustosJson: custosMap,
        relatorioPdfUrl: pdfUrl,
        relatorioVersao: versao,
        marcarComoEnviado: _chamadoAtual.relatorioGerenteEnviado || _marcarEnviadoVerde,
      );

      // 5. Atualiza automaticamente as planilhas de reembolso com os gastos finalizados
      await PlanilhaReembolsoService.instance.sincronizarPlanilhaDaAts(_chamadoAtual.id);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Cálculo de custos salvo! Total do atendimento: ${_currencyFormat.format(totalGerado)}',
          ),
          backgroundColor: const Color(0xFF10B981),
          behavior: SnackBarBehavior.floating,
        ),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[RelatorioGerenteDialog] Erro ao salvar relatório de custos: $e');
      }
      // Carrega gastos individuais da equipe técnica e pendências
    _custosEquipe = await CustosEquipeService.instance.carregarPorChamado(_chamadoAtual.id);
    final statusMap = await CustosEquipeService.instance.carregarStatusPorChamados([_chamadoAtual]);
    _statusEquipe = statusMap[_chamadoAtual.id];
    final principalId = (_chamadoAtual.tecnicoId ?? '').trim();
    final taxaKmAtual = _parseDouble(_taxaKmCtrl.text, _chamadoAtual.taxaKm);
    double somaEquipeAux = 0.0;
    for (final item in _custosEquipe) {
      if (item.tecnicoId != principalId && !item.semGastos) {
        somaEquipeAux += item.calcularSubtotal(taxaKm: taxaKmAtual);
      }
    }
    if (somaEquipeAux > 0) {
      _despesasEquipeCtrl.text = somaEquipeAux.toStringAsFixed(2);
    }

    if (mounted) {
        setState(() => _salvando = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Não foi possível salvar o relatório de custos. Tente novamente.'),
            backgroundColor: Color(0xFFDC2626),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Widget _buildCampoNumero({
    required TextEditingController controller,
    required String label,
    String? prefixText,
    String? suffixText,
    String? helperText,
  }) {
    return TextFormField(
      controller: controller,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(fontSize: 12),
        prefixText: prefixText,
        suffixText: suffixText,
        helperText: helperText,
        helperStyle: const TextStyle(fontSize: 10),
        filled: true,
        fillColor: const Color(0xFFF8FAFC),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        isDense: true,
      ),
      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    );
  }

  Widget _buildSectionTitle(IconData icon, String title) {
    return Row(
      children: [
        Icon(icon, size: 18, color: const Color(0xFF0A369D)),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            title,
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.bold,
              color: Color(0xFF0F172A),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final custos = _construirCustosAtuais();
    final atsLabel = _chamadoAtual.numeroAts.toUpperCase().startsWith('ATS-')
        ? _chamadoAtual.numeroAts
        : 'ATS-${_chamadoAtual.numeroAts}';

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
      contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: _chamadoAtual.relatorioGerenteEnviado
                  ? const Color(0xFFDCFCE7)
                  : const Color(0xFFFFF7ED),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              Icons.calculate_outlined,
              color: _chamadoAtual.relatorioGerenteEnviado
                  ? const Color(0xFF15803D)
                  : const Color(0xFFEA580C),
              size: 22,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Cálculo de Custos do Chamado • $atsLabel',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                Text(
                  '${_chamadoAtual.razaoSocial} • ${_chamadoAtual.tipoAtendimento}',
                  style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B), fontWeight: FontWeight.w500),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _salvando ? null : () => Navigator.pop(context, false),
            icon: const Icon(Icons.close, size: 20),
          ),
        ],
      ),
      content: SizedBox(
        width: 660,
        child: _carregando
            ? const SizedBox(
                height: 180,
                child: Center(child: CircularProgressIndicator(color: Color(0xFF0A369D))),
              )
            : SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEFF6FF),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFFBFDBFE)),
                      ),
                      child: const Text(
                        'Confira ou ajuste o KM informado pelo técnico, despesas, horas e taxas unitárias para apurar o custo gasto total do atendimento.',
                        style: TextStyle(fontSize: 12, color: Color(0xFF1E3A8A), height: 1.35),
                      ),
                    ),
                    const SizedBox(height: 14),

                    // SEÇÃO 1: KM RODADO
                    _buildSectionTitle(Icons.directions_car_outlined, '1. Quilometragem (Ida e Volta)'),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _buildCampoNumero(
                            controller: _kmSaidaCtrl,
                            label: 'KM Saída (opcional)',
                            suffixText: 'km',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _buildCampoNumero(
                            controller: _kmChegadaCtrl,
                            label: 'KM Chegada (opcional)',
                            suffixText: 'km',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: _buildCampoNumero(
                            controller: _kmTotalCtrl,
                            label: 'KM Total Rodado *',
                            suffixText: 'km',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: _buildCampoNumero(
                            controller: _taxaKmCtrl,
                            label: 'Taxa / KM (R\$)',
                            prefixText: 'R\$ ',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF1F5F9),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                const Text('Subtotal KM', style: TextStyle(fontSize: 10, color: Color(0xFF64748B))),
                                Text(
                                  _currencyFormat.format(custos.subtotalKm),
                                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Color(0xFF0A369D)),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    // SEÇÃO 2: DESPESAS EXTRAS
                    _buildSectionTitle(Icons.receipt_long_outlined, '2. Despesas do Atendimento'),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _buildCampoNumero(
                            controller: _pedagioCtrl,
                            label: 'Pedágio (R\$)',
                            prefixText: 'R\$ ',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _buildCampoNumero(
                            controller: _refeicaoCtrl,
                            label: 'Refeição (R\$)',
                            prefixText: 'R\$ ',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _buildCampoNumero(
                            controller: _hospedagemCtrl,
                            label: 'Hospedagem / Estadia',
                            prefixText: 'R\$ ',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _buildCampoNumero(
                            controller: _pecasOutrosCtrl,
                            label: 'Peças / Outros Custos',
                            prefixText: 'R\$ ',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    // SEÇÃO 3: HORAS APONTADAS E TAXAS
                    _buildSectionTitle(Icons.schedule_outlined, '3. Horas Apontadas e Valores Unitários'),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _buildCampoNumero(
                            controller: _horasNormaisCtrl,
                            label: 'Horas Comerciais',
                            suffixText: 'h',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _buildCampoNumero(
                            controller: _taxaNormalCtrl,
                            label: 'Valor/h Normal',
                            prefixText: 'R\$ ',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _buildCampoNumero(
                            controller: _horasExtrasCtrl,
                            label: 'Horas Extras (+50%)',
                            suffixText: 'h',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _buildCampoNumero(
                            controller: _taxaExtraCtrl,
                            label: 'Valor/h Extra',
                            prefixText: 'R\$ ',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _buildCampoNumero(
                            controller: _horasEspeciaisCtrl,
                            label: 'Horas Especiais (+100%)',
                            suffixText: 'h',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _buildCampoNumero(
                            controller: _taxaEspecialCtrl,
                            label: 'Valor/h Especial',
                            prefixText: 'R\$ ',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _buildCampoNumero(
                            controller: _horasViagemCtrl,
                            label: 'Horas de Viagem',
                            suffixText: 'h',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _buildCampoNumero(
                            controller: _taxaViagemCtrl,
                            label: 'Valor/h Viagem',
                            prefixText: 'R\$ ',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // SEÇÃO 4: OBSERVAÇÕES
                    TextFormField(
                      controller: _observacoesCtrl,
                      maxLines: 2,
                      decoration: InputDecoration(
                        labelText: 'Observações de fechamento p/ o Gerente (opcional)',
                        hintText: 'Ex: KM atualizado após retorno; peça substituída conforme OS...',
                        filled: true,
                        fillColor: const Color(0xFFF8FAFC),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                        contentPadding: const EdgeInsets.all(10),
                        isDense: true,
                      ),
                      style: const TextStyle(fontSize: 12.5),
                    ),
                    if (widget.isGerente) ...[
                      const SizedBox(height: 14),
                      const Row(
                        children: [
                          Icon(Icons.groups_outlined, size: 17, color: Color(0xFF0A369D)),
                          SizedBox(width: 6),
                          Text(
                            '4. Despesas dos Demais Técnicos Alocados',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF0A369D),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (_statusEquipe != null && _statusEquipe!.pendentesNomes.isNotEmpty)
                        Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(9),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFEF2F2),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: const Color(0xFFFCA5A5)),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.warning_amber_rounded, size: 16, color: Color(0xFFDC2626)),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Pendente envio de dados/gastos de: ${_statusEquipe!.pendentesNomes.join(", ")}',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFFB91C1C),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (_custosEquipe.isNotEmpty) ...[
                        ..._custosEquipe.map((item) {
                          final sub = item.calcularSubtotal(
                            taxaKm: _parseDouble(_taxaKmCtrl.text, _chamadoAtual.taxaKm),
                          );
                          return Container(
                            width: double.infinity,
                            margin: const EdgeInsets.only(bottom: 6),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF8FAFC),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: const Color(0xFFE2E8F0)),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Text(
                                    item.semGastos
                                        ? '${item.tecnicoNome}: Sem gastos (carona)'
                                        : '${item.tecnicoNome}: ${item.kmRodado.toStringAsFixed(1)} km | Extras: ${_currencyFormat.format(item.totalDespesasExtras)}',
                                    style: const TextStyle(fontSize: 11.5, color: Color(0xFF334155)),
                                  ),
                                ),
                                Text(
                                  _currencyFormat.format(sub),
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: Color(0xFF0A369D),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }),
                        const SizedBox(height: 4),
                      ],
                      _buildCampoNumero(
                        controller: _despesasEquipeCtrl,
                        label: 'Despesas Adicionais da Equipe (R\$)',
                        prefixText: 'R\$ ',
                      ),
                      const SizedBox(height: 14),
                      const Row(
                        children: [
                          Icon(Icons.discount_outlined, size: 17, color: Color(0xFF0A369D)),
                          SizedBox(width: 6),
                          Text(
                            '5. Desconto Comercial (Exclusivo Gerente)',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF0A369D),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          ChoiceChip(
                            label: const Text('Valor (R\$)'),
                            selected: _descontoTipo == 'valor',
                            onSelected: (_) => setState(() => _descontoTipo = 'valor'),
                          ),
                          const SizedBox(width: 8),
                          ChoiceChip(
                            label: const Text('Percentual (%)'),
                            selected: _descontoTipo == 'percentual',
                            onSelected: (_) => setState(() => _descontoTipo = 'percentual'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            flex: 2,
                            child: _buildCampoNumero(
                              controller: _descontoValorCtrl,
                              label: _descontoTipo == 'percentual'
                                  ? 'Desconto (%)'
                                  : 'Desconto (R\$)',
                              prefixText: _descontoTipo == 'valor' ? 'R\$ ' : null,
                              suffixText: _descontoTipo == 'percentual' ? '%' : null,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 3,
                            child: TextFormField(
                              controller: _descontoMotivoCtrl,
                              decoration: InputDecoration(
                                labelText: 'Motivo do desconto (opcional)',
                                hintText: 'Ex: Negociação comercial',
                                filled: true,
                                fillColor: const Color(0xFFF8FAFC),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                                isDense: true,
                              ),
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 14),

                    // RESUMO EM TEMPO REAL
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Column(
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('Total Horas (Mão de Obra + Viagem):',
                                  style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 11.5)),
                              Text(_currencyFormat.format(custos.subtotalHorasTotal),
                                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12)),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text('Deslocamento (${custos.kmRodado.toStringAsFixed(1)} km):',
                                  style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 11.5)),
                              Text(_currencyFormat.format(custos.subtotalKm),
                                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12)),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('Despesas Extras + Peças:',
                                  style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 11.5)),
                              Text(_currencyFormat.format(custos.subtotalDespesasExtras),
                                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12)),
                            ],
                          ),
                          if (custos.despesasEquipeAdicionais > 0) ...[
                            const SizedBox(height: 4),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text('Despesas Adicionais Equipe:',
                                    style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 11.5)),
                                Text(_currencyFormat.format(custos.despesasEquipeAdicionais),
                                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12)),
                              ],
                            ),
                          ],
                          if (custos.valorDescontoCalculado > 0) ...[
                            const Divider(color: Color(0xFF334155), height: 14),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text('Subtotal Bruto:',
                                    style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 11.5)),
                                Text(_currencyFormat.format(custos.subtotalBruto),
                                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12)),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  custos.descontoTipo == 'percentual'
                                      ? 'Desconto (${custos.descontoValor.toStringAsFixed(1)}%):'
                                      : 'Desconto Concedido:',
                                  style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 11.5),
                                ),
                                Text(
                                  '- ${_currencyFormat.format(custos.valorDescontoCalculado)}',
                                  style: const TextStyle(color: Color(0xFFFCA5A5), fontWeight: FontWeight.bold, fontSize: 12),
                                ),
                              ],
                            ),
                          ],
                          const Divider(color: Color(0xFF334155), height: 14),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'CUSTO TOTAL GERADO:',
                                style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13.5),
                              ),
                              Text(
                                _currencyFormat.format(custos.custoTotalGerado),
                                style: const TextStyle(color: Color(0xFF34D399), fontWeight: FontWeight.bold, fontSize: 17),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (!_chamadoAtual.relatorioGerenteEnviado) ...[
                      const SizedBox(height: 8),
                      CheckboxListTile(
                        value: _marcarEnviadoVerde,
                        onChanged: (val) => setState(() => _marcarEnviadoVerde = val ?? false),
                        activeColor: const Color(0xFF10B981),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: const Text(
                          'Confirmar fechamento e marcar Relatório Finalizado em Verde',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF334155)),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: (_salvando || _baixandoPdf) ? null : () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
        if (widget.isGerente)
          OutlinedButton.icon(
            onPressed: (_carregando || _salvando || _baixandoPdf)
                ? null
                : _visualizarOuBaixarPdf,
            icon: _baixandoPdf
                ? const SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.picture_as_pdf_outlined, size: 17),
            label: Text(_baixandoPdf ? 'Gerando...' : 'Visualizar / Baixar PDF'),
            style: OutlinedButton.styleFrom(
              foregroundColor: const Color(0xFF0A369D),
              side: const BorderSide(color: Color(0xFF93C5FD)),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
          ),
        ElevatedButton.icon(
          onPressed: (_carregando || _salvando || _baixandoPdf) ? null : _enviarRelatorioParaGerente,
          icon: _salvando
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                )
              : const Icon(Icons.save_outlined, size: 17),
          label: Text(_salvando ? 'Salvando...' : 'Salvar Cálculo de Custos'),
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF10B981),
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          ),
        ),
      ],
    );
  }
}
