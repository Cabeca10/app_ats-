import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:signature/signature.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../models/chamado.dart';
import '../../models/log_horas_custos.dart';
import '../../models/dia_trabalho.dart';
import '../../models/relatorio_custos_gerente.dart';
import '../../services/ats_pdf_service.dart';
import '../../services/chamados_service.dart';
import '../../services/offline_storage_service.dart';
import '../../services/planilha_reembolso_service.dart';
import 'tecnico_dashboard.dart';

class AtsFormScreen extends StatefulWidget {
  final Ticket? ticket;
  final Chamado? chamado;
  final bool isEmbedded;
  final bool isRevisao;
  final bool isEnvioGerente;

  const AtsFormScreen({
    super.key,
    this.ticket,
    this.chamado,
    this.isEmbedded = false,
    this.isRevisao = false,
    this.isEnvioGerente = false,
  });

  @override
  State<AtsFormScreen> createState() => _AtsFormScreenState();
}

/// Alias para manter compatibilidade com códigos legados
typedef AtsReportScreen = AtsFormScreen;

class _AtsFormScreenState extends State<AtsFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _despesasGeraisKey = GlobalKey();
  bool _isSubmitting = false;
  bool _isSyncing = false;
  bool _isSavingDraft = false;
  late final PageController _diasPageController;
  int _diaAtualIndex = 0;

  // 1. Dados do Cabeçalho (Editáveis pelo técnico para correções)
  late String _numeroAts;
  late String _chamadoId;
  late String _razaoSocial;
  late String _endereco;
  late String _emailCliente;
  late String _modeloMaquina;
  late String _fabricante;
  late String _numeroSerie;
  late String _defeitoRelatado;
  final _razaoSocialCtrl = TextEditingController();
  final _emailClienteCtrl = TextEditingController();
  final _enderecoCtrl = TextEditingController();
  final _modeloMaquinaCtrl = TextEditingController();
  final _fabricanteCtrl = TextEditingController();
  final _numeroSerieCtrl = TextEditingController();
  final _defeitoRelatadoCtrl = TextEditingController();

  void _syncCabecalhoFromControllers() {
    _razaoSocial = _razaoSocialCtrl.text.trim();
    final emailTrim = _emailClienteCtrl.text.trim();
    _emailCliente = emailTrim.isNotEmpty ? emailTrim : 'Não informado';
    final endTrim = _enderecoCtrl.text.trim();
    _endereco = endTrim.isNotEmpty ? endTrim : 'Não informado';
    final modTrim = _modeloMaquinaCtrl.text.trim();
    _modeloMaquina = modTrim.isNotEmpty ? modTrim : 'Em levantamento';
    final fabTrim = _fabricanteCtrl.text.trim();
    _fabricante = fabTrim.isNotEmpty ? fabTrim : 'N/A';
    final serieTrim = _numeroSerieCtrl.text.trim();
    _numeroSerie = serieTrim.isNotEmpty ? serieTrim : 'N/A';
    final defTrim = _defeitoRelatadoCtrl.text.trim();
    _defeitoRelatado = defTrim.isNotEmpty ? defTrim : 'Nenhum defeito cadastrado';
  }

  // 1.1 Classificação do Atendimento e Equipe Técnica
  String _tipoAtendimento = 'MANUTENÇÃO';
  List<Map<String, dynamic>> _listaTecnicosDisponiveis = [];

  // 2. Dias Trabalhados e Despesas
  List<DiaTrabalho> _diasTrabalho = [];
  final _kmRodadoCtrl = TextEditingController(text: '0.0');
  final _pedagioCtrl = TextEditingController(text: '0.00');
  final _refeicaoCtrl = TextEditingController(text: '0.00');

  // 3. Serviço Executado
  final _servicoExecutadoCtrl = TextEditingController();

  // 4. Assinatura e Versionamento
  late final SignatureController _signatureController;
  late final SignatureController _tecnicoSignatureController;
  final _responsavelNomeCtrl = TextEditingController();
  final _tecnicoAssinaturaNomeCtrl = TextEditingController();
  final _emailRelatorioCtrl = TextEditingController();
  final _whatsappRelatorioCtrl = TextEditingController();
  final _whatsappContato2Ctrl = TextEditingController();
  final _whatsappTecnicoCtrl = TextEditingController();
  int _versaoRelatorioAtual = 0;
  String? _relatorioPdfUrlAnterior;
  String? _assinaturaUrlAnterior;
  Uint8List? _assinaturaSalvaBytes;
  bool _manterAssinaturaExistente = false;
  bool _relatorioGerenteEnviadoAtual = false;
  DateTime? _relatorioGerenteDataAtual;
  double _custoTotalGeradoAtual = 0.0;
  Map<String, dynamic>? _relatorioCustosJsonAtual;
  double _hospedagemAnterior = 0.0;
  double _outrosCustosAnterior = 0.0;
  String? _observacoesLogAnterior;

  int get _proximaVersaoRelatorio => _versaoRelatorioAtual > 0 ? _versaoRelatorioAtual + 1 : 1;

  String _emailValido(String? raw) {
    final v = (raw ?? '').trim();
    if (v.isEmpty || v == 'Não informado' || !v.contains('@') || !v.contains('.')) {
      return '';
    }
    return v;
  }

  bool _isPngValido(Uint8List bytes) {
    return bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A;
  }

  @override
  void initState() {
    super.initState();

    // Inicializa SignatureController e PageController do carrossel
    _signatureController = SignatureController(
      penStrokeWidth: 3.0,
      penColor: const Color(0xFF0F172A),
      exportBackgroundColor: Colors.white,
    );
    _tecnicoSignatureController = SignatureController(
      penStrokeWidth: 3.0,
      penColor: const Color(0xFF0F172A),
      exportBackgroundColor: Colors.white,
    );
    _diasPageController = PageController(viewportFraction: 0.88);

    // Carrega dados a partir do chamado ou ticket recebido
    if (widget.chamado != null) {
      final c = widget.chamado!;
      _chamadoId = c.id;
      _numeroAts = c.numeroAts;
      _razaoSocial = c.razaoSocial;
      _endereco = c.endereco ?? 'Não informado';
      _emailCliente = c.emailCliente ?? 'Não informado';
      _tipoAtendimento = c.tipoAtendimento;
      _modeloMaquina = c.modeloMaquina ?? 'Em levantamento';
      _fabricante = c.fabricante ?? 'N/A';
      _numeroSerie = c.numeroSerie ?? 'N/A';
      _defeitoRelatado = c.defeitoRelatado ?? 'Nenhum defeito cadastrado';
      _versaoRelatorioAtual = c.relatorioVersao;
      _responsavelNomeCtrl.text =
          (widget.isRevisao || widget.isEnvioGerente || _versaoRelatorioAtual > 0)
              ? (c.responsavelAceiteNome ?? '')
              : '';
      _emailRelatorioCtrl.text = _emailValido(c.emailCliente);
      _whatsappRelatorioCtrl.text = (c.telefone ?? '').trim();
      _relatorioPdfUrlAnterior = c.relatorioPdfUrl;
      _assinaturaUrlAnterior = c.assinaturaUrl;
      if (_tecnicoAssinaturaNomeCtrl.text.trim().isEmpty && (c.tecnicoNome ?? '').trim().isNotEmpty) {
        _tecnicoAssinaturaNomeCtrl.text = c.tecnicoNome!.trim();
      }
      _relatorioGerenteEnviadoAtual = c.relatorioGerenteEnviado;
      _relatorioGerenteDataAtual = c.relatorioGerenteData;
      _custoTotalGeradoAtual = c.custoTotalGerado;
      _relatorioCustosJsonAtual = c.relatorioCustosJson;
      if (c.servicoExecutado != null && c.servicoExecutado!.trim().isNotEmpty) {
        _servicoExecutadoCtrl.text = c.servicoExecutado!.trim();
      }
    } else if (widget.ticket != null) {
      final t = widget.ticket!;
      _chamadoId = t.chamadoId ?? t.id;
      _numeroAts = (t.numeroAts != null && t.numeroAts!.isNotEmpty) ? t.numeroAts! : t.id.replaceAll('ATS-', '').trim();
      _razaoSocial = t.companyName;
      _endereco = t.address.isNotEmpty ? t.address : 'Conforme cadastro';
      _emailCliente = 'Não informado';
      _modeloMaquina = t.machineModel.isNotEmpty ? t.machineModel : 'Em levantamento';
      _fabricante = 'N/A';
      _numeroSerie = 'N/A';
      _defeitoRelatado = t.defeitoRelatado ?? 'Anomalia informada pelo solicitante';
      _versaoRelatorioAtual = t.relatorioVersao;
      _relatorioPdfUrlAnterior = t.relatorioPdfUrl;
      _relatorioGerenteEnviadoAtual = t.relatorioGerenteEnviado;
      _custoTotalGeradoAtual = t.custoTotalGerado;

      // Tenta recuperar do ChamadosService em memória se disponível
      final cMemoria = ChamadosService.instance.obterChamadoPorNumeroAts(_numeroAts) ??
          ChamadosService.instance.obterChamadoPorId(_chamadoId);
      if (cMemoria != null) {
        _chamadoId = cMemoria.id;
        _tipoAtendimento = cMemoria.tipoAtendimento;
        _emailCliente = cMemoria.emailCliente ?? _emailCliente;
        if (cMemoria.relatorioVersao > 0) {
          _versaoRelatorioAtual = cMemoria.relatorioVersao;
        }
        _relatorioPdfUrlAnterior ??= cMemoria.relatorioPdfUrl;
        _assinaturaUrlAnterior ??= cMemoria.assinaturaUrl;
        _relatorioGerenteEnviadoAtual = cMemoria.relatorioGerenteEnviado;
        _relatorioGerenteDataAtual ??= cMemoria.relatorioGerenteData;
        if (cMemoria.custoTotalGerado > 0) {
          _custoTotalGeradoAtual = cMemoria.custoTotalGerado;
        }
        _relatorioCustosJsonAtual ??= cMemoria.relatorioCustosJson;
        if (cMemoria.responsavelAceiteNome != null &&
            cMemoria.responsavelAceiteNome!.trim().isNotEmpty &&
            _responsavelNomeCtrl.text.trim().isEmpty &&
            (widget.isRevisao || widget.isEnvioGerente || _versaoRelatorioAtual > 0)) {
          _responsavelNomeCtrl.text = cMemoria.responsavelAceiteNome!.trim();
        }
        if (_emailRelatorioCtrl.text.trim().isEmpty) {
          _emailRelatorioCtrl.text = _emailValido(cMemoria.emailCliente);
        }
        if (_whatsappRelatorioCtrl.text.trim().isEmpty &&
            cMemoria.telefone != null &&
            cMemoria.telefone!.trim().isNotEmpty) {
          _whatsappRelatorioCtrl.text = cMemoria.telefone!.trim();
        }
        if (cMemoria.servicoExecutado != null && cMemoria.servicoExecutado!.trim().isNotEmpty) {
          _servicoExecutadoCtrl.text = cMemoria.servicoExecutado!.trim();
        }
      }
    } else {
      _chamadoId = '';
      _numeroAts = '';
      _razaoSocial = '';
      _endereco = '';
      _emailCliente = '';
      _tipoAtendimento = 'MANUTENÇÃO';
      _modeloMaquina = '';
      _fabricante = '';
      _numeroSerie = '';
      _defeitoRelatado = '';
    }

    _razaoSocialCtrl.text = _razaoSocial;
    _emailClienteCtrl.text = (_emailCliente == 'Não informado') ? '' : _emailCliente;
    _enderecoCtrl.text = (_endereco == 'Não informado' || _endereco == 'Conforme cadastro') ? '' : _endereco;
    _modeloMaquinaCtrl.text = (_modeloMaquina == 'Em levantamento' || _modeloMaquina == 'N/A') ? '' : _modeloMaquina;
    _fabricanteCtrl.text = (_fabricante == 'N/A') ? '' : _fabricante;
    _numeroSerieCtrl.text = (_numeroSerie == 'N/A') ? '' : _numeroSerie;
    _defeitoRelatadoCtrl.text = (_defeitoRelatado == 'Nenhum defeito cadastrado' || _defeitoRelatado == 'N/A') ? '' : _defeitoRelatado;

    if ((widget.isRevisao || widget.isEnvioGerente) && _versaoRelatorioAtual <= 0) {
      _versaoRelatorioAtual = 1;
    }
    if (widget.isEnvioGerente) {
      _manterAssinaturaExistente = true;
    }

    // Inicializa lista de dias trabalhados
    if (widget.chamado != null && widget.chamado!.diasTrabalho.isNotEmpty) {
      _diasTrabalho = List.from(widget.chamado!.diasTrabalho);
    } else {
      _diasTrabalho = [];
    }

    // Tenta restaurar dados locais offline previamente salvos se houver
    _carregarRascunhoLocal();

    // Carrega a equipe de técnicos cadastrados no sistema
    _carregarTecnicosDisponiveis();

    // Sincroniza dados com o Supabase automaticamente ao abrir a tela (carrega o que foi salvo no PC)
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _carregarAssinaturaSalvaSeNecessario();
      await _sincronizarDadosComSupabase();
      if (widget.isEnvioGerente && mounted && _despesasGeraisKey.currentContext != null) {
        Scrollable.ensureVisible(
          _despesasGeraisKey.currentContext!,
          duration: const Duration(milliseconds: 450),
          curve: Curves.easeOutCubic,
          alignment: 0.15,
        );
      }
    });
  }

  Future<void> _carregarAssinaturaSalvaSeNecessario() async {
    if (_assinaturaSalvaBytes != null) return;
    final url = _assinaturaUrlAnterior?.trim();
    if (url == null || url.isEmpty) return;

    final ehRevisaoOuAts = widget.isRevisao ||
        widget.isEnvioGerente ||
        _versaoRelatorioAtual >= 1 ||
        url.contains('assinaturas/ats_');
    if (!ehRevisaoOuAts) return;

    try {
      if (url.contains('/orcamentos/')) {
        var path = url.split('/orcamentos/').last.split('?').first;
        try {
          path = Uri.decodeFull(path);
        } catch (_) {}
        path = path.replaceFirst(RegExp(r'^/+'), '').trim();
        if (path.isNotEmpty) {
          final bytes = await Supabase.instance.client.storage
              .from('orcamentos')
              .download(path);
          if (bytes.isNotEmpty && _isPngValido(bytes) && mounted) {
            setState(() {
              _assinaturaSalvaBytes = bytes;
              _manterAssinaturaExistente = true;
            });
          }
        }
      }
    } catch (e, stackTrace) {
      if (kDebugMode) {
        debugPrint('[AtsForm] Aviso ao recuperar assinatura salva: $e\n$stackTrace');
      }
    }
  }

  Future<void> _carregarRascunhoLocal() async {
    final offlineData = OfflineStorageService.instance.obterAtendimento(_chamadoId);
    if (offlineData != null && mounted) {
      setState(() {
        if (offlineData['tipo_atendimento'] != null) {
          _tipoAtendimento = offlineData['tipo_atendimento'].toString();
        }
        if (offlineData['servico_executado'] != null) {
          _servicoExecutadoCtrl.text = offlineData['servico_executado'].toString();
        }
        if (offlineData['km_rodado'] != null) {
          _kmRodadoCtrl.text = offlineData['km_rodado'].toString();
        }
        if (offlineData['pedagio'] != null) {
          _pedagioCtrl.text = offlineData['pedagio'].toString();
        }
        if (offlineData['refeicao'] != null) {
          _refeicaoCtrl.text = offlineData['refeicao'].toString();
        }
        if (offlineData['hospedagem'] != null) {
          _hospedagemAnterior = (offlineData['hospedagem'] as num?)?.toDouble() ??
              double.tryParse(offlineData['hospedagem'].toString()) ?? 0.0;
        }
        if (offlineData['outros_custos'] != null) {
          _outrosCustosAnterior = (offlineData['outros_custos'] as num?)?.toDouble() ??
              double.tryParse(offlineData['outros_custos'].toString()) ?? 0.0;
        }
        if (offlineData['observacoes'] != null) {
          _observacoesLogAnterior = offlineData['observacoes'].toString();
        }
        if (offlineData['responsavel_nome'] != null &&
            offlineData['responsavel_nome'].toString().trim().isNotEmpty) {
          _responsavelNomeCtrl.text = offlineData['responsavel_nome'].toString();
        }
        if (offlineData['email_relatorio'] != null &&
            offlineData['email_relatorio'].toString().trim().isNotEmpty) {
          _emailRelatorioCtrl.text = offlineData['email_relatorio'].toString().trim();
        }
        if (offlineData['whatsapp_relatorio'] != null &&
            offlineData['whatsapp_relatorio'].toString().trim().isNotEmpty) {
          _whatsappRelatorioCtrl.text = offlineData['whatsapp_relatorio'].toString().trim();
        }
        if (offlineData['whatsapp_contato2'] != null &&
            offlineData['whatsapp_contato2'].toString().trim().isNotEmpty) {
          _whatsappContato2Ctrl.text = offlineData['whatsapp_contato2'].toString().trim();
        }
        if (offlineData['whatsapp_tecnico'] != null &&
            offlineData['whatsapp_tecnico'].toString().trim().isNotEmpty) {
          _whatsappTecnicoCtrl.text = offlineData['whatsapp_tecnico'].toString().trim();
        }
        if (offlineData['assinatura_png_base64'] != null &&
            offlineData['assinatura_png_base64'].toString().isNotEmpty) {
          try {
            final decoded = base64Decode(offlineData['assinatura_png_base64'].toString());
            if (_isPngValido(decoded)) {
              _assinaturaSalvaBytes = decoded;
              if (widget.isRevisao || widget.isEnvioGerente || _versaoRelatorioAtual >= 1) {
                _manterAssinaturaExistente = true;
              }
            }
          } catch (_) {}
        }
        if (offlineData['dias_trabalho'] != null && (offlineData['dias_trabalho'] is List)) {
          final list = (offlineData['dias_trabalho'] as List)
              .map((e) => DiaTrabalho.fromMap(Map<String, dynamic>.from(e as Map)))
              .toList();
          if (list.isNotEmpty) {
            _diasTrabalho = list;
          }
        }
      });
    }
  }

  /// Carrega lista de técnicos cadastrados na tabela usuarios para alocação nos dias
  Future<void> _carregarTecnicosDisponiveis() async {
    try {
      final client = Supabase.instance.client;
      final res = await client
          .from('usuarios')
          .select('id, nome, email, perfil, telefone')
          .order('nome', ascending: true);

      if (res.isNotEmpty && mounted) {
        final lista = List<Map<String, dynamic>>.from(res);
        final meuId = client.auth.currentUser?.id;
        String? meuTelefone;
        if (meuId != null) {
          for (final u in lista) {
            if (u['id']?.toString() == meuId) {
              final tel = u['telefone']?.toString().trim();
              if (tel != null && tel.isNotEmpty) {
                meuTelefone = tel;
              }
              break;
            }
          }
        }
        setState(() {
          _listaTecnicosDisponiveis = lista;
          if (_whatsappTecnicoCtrl.text.trim().isEmpty && meuTelefone != null) {
            _whatsappTecnicoCtrl.text = meuTelefone;
          }
        });
        return;
      }
    } catch (e, stackTrace) {
      if (kDebugMode) {
        debugPrint('[AtsForm] Falha ao carregar lista de técnicos da nuvem: $e\n$stackTrace');
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Falha na comunicação. Utilizando lista de técnicos em cache local.'),
            backgroundColor: Colors.orange,
            duration: Duration(seconds: 3),
          ),
        );
      }
    }

    // Fallback caso offline ou usuarios vazio: inclui tecnico atribuido e equipe cadastrada
    if (_listaTecnicosDisponiveis.isEmpty && mounted) {
      final List<Map<String, dynamic>> defaults = [];
      if (widget.chamado?.tecnicoId != null) {
        defaults.add({
          'id': widget.chamado!.tecnicoId!,
          'nome': widget.chamado!.tecnicoNome ?? 'Técnico Responsável',
          'email': 'responsavel@pmach.com.br',
          'perfil': 'Técnico',
        });
      }
      final equipeCadastrada = OfflineStorageService.instance.obterTecnicosCache();
      for (final tec in equipeCadastrada) {
        if (!defaults.any((d) => d['id'] == tec['id'])) {
          defaults.add({
            'id': tec['id'] ?? '',
            'nome': tec['nome'] ?? '',
            'email': tec['email'] ?? '',
            'perfil': 'Técnico',
          });
        }
      }
      setState(() {
        _listaTecnicosDisponiveis = defaults;
      });
    }
  }

  /// Sincroniza dados do chamado e dos dias trabalhados da nuvem (Supabase)
  /// Permite que o celular carregue instantaneamente o que o técnico digitou no PC
  Future<void> _sincronizarDadosComSupabase({bool manual = false}) async {
    final connectivityResult = await Connectivity().checkConnectivity();
    final isOffline = connectivityResult.contains(ConnectivityResult.none) || connectivityResult.isEmpty;

    if (isOffline) {
      if (manual && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Dispositivo offline. Exibindo rascunho armazenado localmente.'),
            backgroundColor: Color(0xFFD97706),
          ),
        );
      }
      return;
    }

    if (mounted) setState(() => _isSyncing = true);

    try {
      final client = Supabase.instance.client;

      // 1. Busca dados atualizados do chamado (memorial servico_executado, responsavel, tipo_atendimento, email)
      Map<String, dynamic>? chamadoRes;
      const selectFieldsSync =
          'id, servico_executado, responsavel_aceite_nome, tipo_atendimento, email_cliente, cliente_email, telefone, relatorio_pdf_url, relatorio_versao, assinatura_url, relatorio_gerente_enviado, relatorio_gerente_data, custo_total_gerado, relatorio_custos_json';
      if (_chamadoId.isNotEmpty && !_chamadoId.startsWith('c-')) {
        chamadoRes = await client
            .from('chamados')
            .select(selectFieldsSync)
            .eq('id', _chamadoId)
            .maybeSingle();
      }
      if (chamadoRes == null && _numeroAts.isNotEmpty) {
        chamadoRes = await client
            .from('chamados')
            .select(selectFieldsSync)
            .eq('numero_ats', _numeroAts)
            .maybeSingle();
      }

      if (chamadoRes != null) {
        if (chamadoRes['id'] != null) {
          _chamadoId = chamadoRes['id'].toString();
        }
        final servicoCloud = chamadoRes['servico_executado']?.toString();
        final responsavelCloud = chamadoRes['responsavel_aceite_nome']?.toString();
        final tipoCloud = chamadoRes['tipo_atendimento']?.toString();
        final emailCloud = (chamadoRes['email_cliente'] ?? chamadoRes['cliente_email'])?.toString();
        final telefoneCloud = chamadoRes['telefone']?.toString();
        final relatorioPdfCloud = chamadoRes['relatorio_pdf_url']?.toString();
        final relatorioVersaoCloud = (chamadoRes['relatorio_versao'] as num?)?.toInt() ?? 0;
        final assinaturaCloud = chamadoRes['assinatura_url']?.toString();

        if (relatorioPdfCloud != null && relatorioPdfCloud.trim().isNotEmpty) {
          _relatorioPdfUrlAnterior = relatorioPdfCloud.trim();
        }
        if (relatorioVersaoCloud > 0) {
          _versaoRelatorioAtual = relatorioVersaoCloud;
        }
        if (assinaturaCloud != null && assinaturaCloud.trim().isNotEmpty) {
          _assinaturaUrlAnterior = assinaturaCloud.trim();
        }
        if (chamadoRes['relatorio_gerente_enviado'] == true) {
          _relatorioGerenteEnviadoAtual = true;
        }
        if (chamadoRes['relatorio_gerente_data'] != null) {
          _relatorioGerenteDataAtual =
              DateTime.tryParse(chamadoRes['relatorio_gerente_data'].toString());
        }
        if (chamadoRes['custo_total_gerado'] != null) {
          _custoTotalGeradoAtual =
              (chamadoRes['custo_total_gerado'] as num?)?.toDouble() ?? _custoTotalGeradoAtual;
        }
        if (chamadoRes['relatorio_custos_json'] is Map) {
          _relatorioCustosJsonAtual =
              Map<String, dynamic>.from(chamadoRes['relatorio_custos_json'] as Map);
        }

        if (servicoCloud != null && servicoCloud.trim().isNotEmpty) {
          _servicoExecutadoCtrl.text = servicoCloud.trim();
        }
        if (responsavelCloud != null &&
            responsavelCloud.trim().isNotEmpty &&
            _responsavelNomeCtrl.text.trim().isEmpty &&
            (widget.isRevisao || widget.isEnvioGerente || relatorioVersaoCloud > 0 || _versaoRelatorioAtual > 0)) {
          _responsavelNomeCtrl.text = responsavelCloud.trim();
        }
        if (tipoCloud != null && tipoCloud.trim().isNotEmpty) {
          _tipoAtendimento = tipoCloud.trim();
        }
        if (emailCloud != null && emailCloud.trim().isNotEmpty) {
          _emailCliente = emailCloud.trim();
          if (_emailRelatorioCtrl.text.trim().isEmpty) {
            _emailRelatorioCtrl.text = _emailValido(emailCloud);
          }
        }
        if (telefoneCloud != null &&
            telefoneCloud.trim().isNotEmpty &&
            _whatsappRelatorioCtrl.text.trim().isEmpty) {
          _whatsappRelatorioCtrl.text = telefoneCloud.trim();
        }
      }

      // Recupera assinatura anterior do Storage (permite Refazer Relatório mantendo assinatura)
      await _carregarAssinaturaSalvaSeNecessario();

      // 1.1 Atualiza lista de técnicos da base
      await _carregarTecnicosDisponiveis();

      // 2. Busca dias de trabalho na nuvem (ats_dias_trabalho)
      if (_chamadoId.isNotEmpty && !_chamadoId.startsWith('c-')) {
        final diasRes = await client
            .from('ats_dias_trabalho')
            .select()
            .eq('chamado_id', _chamadoId)
            .order('data', ascending: true)
            .order('hora_inicio', ascending: true);

        if (diasRes.isNotEmpty) {
          final List<DiaTrabalho> diasNuvem = diasRes
              .map((d) => DiaTrabalho.fromMap(Map<String, dynamic>.from(d)))
              .toList();
          if (diasNuvem.isNotEmpty) {
            _diasTrabalho = diasNuvem;
          }
        }

        // 3. Busca despesas em log_horas_custos
        final logRes = await client
            .from('log_horas_custos')
            .select()
            .eq('id_chamado', _chamadoId)
            .order('updated_at', ascending: false)
            .limit(1)
            .maybeSingle();

        if (logRes != null) {
          if (logRes['km_rodado'] != null && logRes['km_rodado'].toString() != '0.0') {
            _kmRodadoCtrl.text = logRes['km_rodado'].toString();
          }
          if (logRes['pedagio'] != null && logRes['pedagio'].toString() != '0.00') {
            _pedagioCtrl.text = logRes['pedagio'].toString();
          }
          if (logRes['refeicao'] != null && logRes['refeicao'].toString() != '0.00') {
            _refeicaoCtrl.text = logRes['refeicao'].toString();
          }
          if (logRes['hospedagem'] != null) {
            _hospedagemAnterior = (logRes['hospedagem'] as num?)?.toDouble() ?? _hospedagemAnterior;
          }
          if (logRes['outros_custos'] != null) {
            _outrosCustosAnterior = (logRes['outros_custos'] as num?)?.toDouble() ?? _outrosCustosAnterior;
          }
          if (logRes['observacoes'] != null && logRes['observacoes'].toString().trim().isNotEmpty) {
            _observacoesLogAnterior = logRes['observacoes'].toString();
          }
        }
      }

      // 4. Salva no Hive localmente para manter o cache atualizado
      await OfflineStorageService.instance.salvarAtendimentoLocal(
        id: _chamadoId,
        dados: {
          'chamado_id': _chamadoId,
          'numero_ats': _numeroAts,
          'razao_social': _razaoSocial,
          'tipo_atendimento': _tipoAtendimento,
          'dias_trabalho': _diasTrabalho.map((d) => d.toMap()).toList(),
          'km_rodado': double.tryParse(_kmRodadoCtrl.text.replaceAll(',', '.')) ?? 0.0,
          'pedagio': double.tryParse(_pedagioCtrl.text.replaceAll(',', '.')) ?? 0.0,
          'refeicao': double.tryParse(_refeicaoCtrl.text.replaceAll(',', '.')) ?? 0.0,
          'hospedagem': _hospedagemAnterior,
          'outros_custos': _outrosCustosAnterior,
          if (_observacoesLogAnterior != null) 'observacoes': _observacoesLogAnterior,
          if (_assinaturaSalvaBytes != null) 'assinatura_png_base64': base64Encode(_assinaturaSalvaBytes!),
          'servico_executado': _servicoExecutadoCtrl.text.trim(),
          'responsavel_nome': _responsavelNomeCtrl.text.trim(),
          'pending_sync': false,
        },
        pendingSync: false,
      );

      if (mounted) {
        setState(() {});
        if (manual) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Dados atualizados com sucesso a partir da nuvem!'),
              backgroundColor: Color(0xFF10B981),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    } catch (e, stackTrace) {
      if (kDebugMode) {
        debugPrint('[AtsForm] Erro ao sincronizar dados da nuvem: $e\n$stackTrace');
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Falha na comunicação ao sincronizar dados com a nuvem. Verifique sua conexão com a internet.'),
            backgroundColor: Colors.redAccent,
            duration: Duration(seconds: 4),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSyncing = false);
    }
  }

  /// Salva rascunho das informações (memorial, despesas e dias de trabalho)
  /// sem exigir assinatura imediata, permitindo alternar entre PC e Celular
  Future<void> _salvarRascunho({bool silencioso = false}) async {
    _syncCabecalhoFromControllers();
    setState(() => _isSavingDraft = true);

    final kmRodado = double.tryParse(_kmRodadoCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final pedagio = double.tryParse(_pedagioCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final refeicao = double.tryParse(_refeicaoCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final primeiroDia = _diasTrabalho.isNotEmpty ? _diasTrabalho.first : null;
    final dataAtendimento = primeiroDia?.data ?? DateTime.now();
    final horaInicioStr = primeiroDia?.horaInicio ?? '08:00';
    final horaFimStr = primeiroDia?.horaFim ?? '17:00';

    // 1. Armazena localmente no Hive (offline-first garantido)
    final payloadLocal = {
      'chamado_id': _chamadoId,
      'numero_ats': _numeroAts,
      'razao_social': _razaoSocial,
      'tipo_atendimento': _tipoAtendimento,
      'dias_trabalho': _diasTrabalho.map((d) => d.toMap()).toList(),
      'data_atendimento': dataAtendimento.toIso8601String(),
      'hora_inicio': horaInicioStr,
      'hora_fim': horaFimStr,
      'km_rodado': kmRodado,
      'pedagio': pedagio,
      'refeicao': refeicao,
      'hospedagem': _hospedagemAnterior,
      'outros_custos': _outrosCustosAnterior,
      if (_observacoesLogAnterior != null) 'observacoes': _observacoesLogAnterior,
      if (_assinaturaSalvaBytes != null) 'assinatura_png_base64': base64Encode(_assinaturaSalvaBytes!),
      'servico_executado': _servicoExecutadoCtrl.text.trim(),
      'responsavel_nome': _responsavelNomeCtrl.text.trim(),
      'email_relatorio': _emailRelatorioCtrl.text.trim(),
      'whatsapp_relatorio': _whatsappRelatorioCtrl.text.trim(),
      'whatsapp_contato2': _whatsappContato2Ctrl.text.trim(),
      'whatsapp_tecnico': _whatsappTecnicoCtrl.text.trim(),
      'qtd_fotos': 0,
      'tem_video': false,
      'pending_sync': true,
    };

    await OfflineStorageService.instance.salvarAtendimentoLocal(
      id: _chamadoId,
      dados: payloadLocal,
      pendingSync: true,
    );

    // 2. Se online, envia imediatamente ao Supabase (para que o outro dispositivo veja)
    final connectivityResult = await Connectivity().checkConnectivity();
    final bool isOffline = connectivityResult.contains(ConnectivityResult.none) ||
        connectivityResult.isEmpty;

    if (!isOffline) {
      try {
        final client = Supabase.instance.client;

        // Atualiza chamado mantendo status atual (sem rebaixar finalizado durante revisão)
        final emailCabecalho = _emailValido(_emailClienteCtrl.text);
        final emailRascunho = _emailValido(_emailRelatorioCtrl.text);
        final emailFinalRascunho = emailCabecalho.isNotEmpty ? emailCabecalho : emailRascunho;
        final whatsRascunho = _whatsappRelatorioCtrl.text.trim();
        final chamadoUpdate = <String, dynamic>{
          if (_razaoSocialCtrl.text.trim().isNotEmpty)
            'razao_social': _razaoSocialCtrl.text.trim(),
          if (_enderecoCtrl.text.trim().isNotEmpty)
            'endereco': _enderecoCtrl.text.trim(),
          if (_modeloMaquinaCtrl.text.trim().isNotEmpty)
            'modelo_maquina': _modeloMaquinaCtrl.text.trim(),
          if (_fabricanteCtrl.text.trim().isNotEmpty)
            'fabricante': _fabricanteCtrl.text.trim(),
          if (_numeroSerieCtrl.text.trim().isNotEmpty)
            'numero_serie': _numeroSerieCtrl.text.trim(),
          if (_defeitoRelatadoCtrl.text.trim().isNotEmpty)
            'defeito_relatado': _defeitoRelatadoCtrl.text.trim(),
          'servico_executado': _servicoExecutadoCtrl.text.trim(),
          'status': widget.isRevisao ? ChamadoStatus.finalizado : ChamadoStatus.emAtendimento,
          'tipo_atendimento': _tipoAtendimento,
          if (_responsavelNomeCtrl.text.trim().isNotEmpty)
            'responsavel_aceite_nome': _responsavelNomeCtrl.text.trim(),
          if (emailFinalRascunho.isNotEmpty) 'email_cliente': emailFinalRascunho,
          if (emailFinalRascunho.isNotEmpty) 'cliente_email': emailFinalRascunho,
          if (whatsRascunho.isNotEmpty) 'telefone': whatsRascunho,
          'updated_at': DateTime.now().toIso8601String(),
        };

        if (_chamadoId.isNotEmpty && !_chamadoId.startsWith('c-')) {
          await client.from('chamados').update(chamadoUpdate).eq('id', _chamadoId);
        } else {
          final res = await client
              .from('chamados')
              .update(chamadoUpdate)
              .eq('numero_ats', _numeroAts)
              .select('id')
              .maybeSingle();
          if (res != null && res['id'] != null) {
            _chamadoId = res['id'].toString();
          }
        }

        // Grava dias de trabalho em lote em ats_dias_trabalho
        if (_chamadoId.isNotEmpty && !_chamadoId.startsWith('c-')) {
          await client.from('ats_dias_trabalho').delete().eq('chamado_id', _chamadoId);
          if (_diasTrabalho.isNotEmpty) {
            final diasRows = _diasTrabalho.map((d) => {
              'chamado_id': _chamadoId,
              'data': '${d.data.year.toString().padLeft(4, '0')}-${d.data.month.toString().padLeft(2, '0')}-${d.data.day.toString().padLeft(2, '0')}',
              'hora_inicio': d.horaInicio,
              'hora_fim': d.horaFim ?? '17:00',
              'hora_almoco': d.horaAlmoco,
              'hora_viagem': d.horaViagem,
              'numero_tecnicos': d.numeroTecnicos,
              'nomes_tecnicos': d.nomesTecnicos.trim().isNotEmpty ? d.nomesTecnicos.trim() : 'Técnico Responsável',
              'tecnicos_ids': d.tecnicosIds,
              'horas_liquidas_minutos': d.horasLiquidasMinutos,
            }).toList();
            await client.from('ats_dias_trabalho').insert(diasRows);
          }

          // Grava despesas em log_horas_custos
          await client.from('log_horas_custos').delete().eq('id_chamado', _chamadoId);
          await client.from('log_horas_custos').insert({
            'id_chamado': _chamadoId,
            'data': '${dataAtendimento.year.toString().padLeft(4, '0')}-${dataAtendimento.month.toString().padLeft(2, '0')}-${dataAtendimento.day.toString().padLeft(2, '0')}',
            'hora_inicio': horaInicioStr,
            'hora_fim': horaFimStr,
            'km_rodado': kmRodado,
            'pedagio': pedagio,
            'refeicao': refeicao,
            'hospedagem': _hospedagemAnterior,
            'outros_custos': _outrosCustosAnterior,
            if (_observacoesLogAnterior != null) 'observacoes': _observacoesLogAnterior,
          });

          await OfflineStorageService.instance.marcarSincronizado(_chamadoId);
        }

        if (!silencioso && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Rascunho salvo na nuvem com sucesso! Disponível no celular/PC.'),
              backgroundColor: Color(0xFF0A369D),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      } catch (e) {
        debugPrint('[AtsForm] Erro ao sincronizar rascunho online: $e');
        if (!silencioso && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Rascunho salvo localmente. A sincronização na nuvem será tentada novamente.'),
              backgroundColor: const Color(0xFFD97706),
            ),
          );
        }
      }
    } else {
      if (!silencioso && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Rascunho salvo localmente no dispositivo (offline).'),
            backgroundColor: Color(0xFFD97706),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }

    if (mounted) {
      setState(() => _isSavingDraft = false);
    }
  }

  @override
  void dispose() {
    _diasPageController.dispose();
    _signatureController.dispose();
    _tecnicoSignatureController.dispose();
    _razaoSocialCtrl.dispose();
    _emailClienteCtrl.dispose();
    _enderecoCtrl.dispose();
    _modeloMaquinaCtrl.dispose();
    _fabricanteCtrl.dispose();
    _numeroSerieCtrl.dispose();
    _defeitoRelatadoCtrl.dispose();
    _kmRodadoCtrl.dispose();
    _pedagioCtrl.dispose();
    _refeicaoCtrl.dispose();
    _servicoExecutadoCtrl.dispose();
    _responsavelNomeCtrl.dispose();
    _tecnicoAssinaturaNomeCtrl.dispose();
    _emailRelatorioCtrl.dispose();
    _whatsappRelatorioCtrl.dispose();
    _whatsappContato2Ctrl.dispose();
    _whatsappTecnicoCtrl.dispose();
    super.dispose();
  }



  // ============================================================================
  // FLUXO DE FINALIZAÇÃO (OFFLINE-FIRST)
  // ============================================================================
  Future<void> _finalizarAtendimento() async {
    _syncCabecalhoFromControllers();
    // 1. Validações (aceita assinatura mantida automaticamente no modo revisão ou Relatório p/ Gerente)
    final bool usandoAssinaturaNova = _signatureController.isNotEmpty;
    final bool podeUsarAssinaturaMantida =
        _manterAssinaturaExistente && _assinaturaSalvaBytes != null;

    if (!usandoAssinaturaNova && !podeUsarAssinaturaMantida && !widget.isEnvioGerente) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Por favor, colete a assinatura do cliente antes de finalizar.'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    if (_responsavelNomeCtrl.text.trim().isEmpty && !widget.isEnvioGerente) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Por favor, informe o nome legível de quem está assinando o relatório.'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    if (_tecnicoSignatureController.isEmpty && !widget.isEnvioGerente) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Por favor, colete a assinatura do técnico antes de finalizar.'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    if (_tecnicoAssinaturaNomeCtrl.text.trim().isEmpty && !widget.isEnvioGerente) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Por favor, informe o nome legível do técnico antes de finalizar.'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    final String emailRawDigitado = _emailRelatorioCtrl.text.trim();
    if (emailRawDigitado.isNotEmpty &&
        (!emailRawDigitado.contains('@') || !emailRawDigitado.contains('.'))) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('O e-mail informado para envio do PDF não é válido.'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }
    final String emailDigitado = _emailValido(emailRawDigitado);
    final String whatsappDigitado = _whatsappRelatorioCtrl.text.trim();
    final String whatsappContato2Digitado = _whatsappContato2Ctrl.text.trim();
    final String whatsappTecnicoDigitado = _whatsappTecnicoCtrl.text.trim();
    if (emailDigitado.isNotEmpty) {
      _emailCliente = emailDigitado;
    }

    setState(() {
      _isSubmitting = true;
    });

    final primeiroDia = _diasTrabalho.isNotEmpty ? _diasTrabalho.first : null;
    final dataAtendimento = primeiroDia?.data ?? DateTime.now();
    final horaInicioStr = primeiroDia?.horaInicio ?? '08:00';
    final horaFimStr = primeiroDia?.horaFim ?? '17:00';
    final kmRodado = double.tryParse(_kmRodadoCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final pedagio = double.tryParse(_pedagioCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final refeicao = double.tryParse(_refeicaoCtrl.text.replaceAll(',', '.')) ?? 0.0;

    final logHoras = LogHorasCustos(
      id: 'log-${DateTime.now().millisecondsSinceEpoch}',
      idChamado: _chamadoId,
      data: dataAtendimento,
      horaInicio: horaInicioStr,
      horaFim: horaFimStr,
      kmRodado: kmRodado,
      pedagio: pedagio,
      refeicao: refeicao,
      hospedagem: _hospedagemAnterior,
      outrosCustos: _outrosCustosAnterior,
      observacoes: _observacoesLogAnterior,
    );

    // Extrai imagem PNG da assinatura do técnico (quando coletada)
    final Uint8List? assinaturaTecnicoBytes = _tecnicoSignatureController.isNotEmpty
        ? await _tecnicoSignatureController.toPngBytes()
        : null;

    // Extrai imagem PNG da nova assinatura ou reaproveita assinatura salva (ou fallback 1x1 no modo envio p/ gerente)
    Uint8List? assinaturaBytes = usandoAssinaturaNova
        ? await _signatureController.toPngBytes()
        : _assinaturaSalvaBytes;
    if ((assinaturaBytes == null || assinaturaBytes.isEmpty) && widget.isEnvioGerente) {
      assinaturaBytes = Uint8List.fromList([
        137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1,
        0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137, 0, 0, 0, 11, 73, 68, 65, 84,
        120, 1, 99, 96, 0, 0, 0, 2, 0, 1, 244, 113, 100, 166, 0, 0, 0, 0, 73, 69,
        78, 68, 174, 66, 96, 130
      ]);
    }
    if (assinaturaBytes == null || assinaturaBytes.isEmpty) {
      setState(() => _isSubmitting = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Erro ao processar assinatura.'), backgroundColor: Colors.redAccent),
        );
      }
      return;
    }

    // Validação estrita de segurança: validação de cabeçalho PNG (magic number) e bloqueio de SVG
    if (!_isPngValido(assinaturaBytes)) {
      setState(() => _isSubmitting = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Formato de assinatura inválido. Apenas buffer PNG é aceito.'), backgroundColor: Colors.redAccent),
        );
      }
      return;
    }

    _assinaturaSalvaBytes = assinaturaBytes;

    // Quando enviado pelo botão "Relatório p/ Gerente", consolida custos automaticamente e ativa status Verde no Gerente
    if (widget.isEnvioGerente) {
      double horasNormaisCalc = 0.0;
      double horasViagemCalc = 0.0;
      for (final d in _diasTrabalho) {
        final mult = d.numeroTecnicos > 0 ? d.numeroTecnicos : 1;
        horasNormaisCalc += (d.horasLiquidasMinutos * mult) / 60.0;
        horasViagemCalc += (d.horasViagemMinutos * mult) / 60.0;
      }
      final chamadoBase = widget.chamado ??
          ChamadosService.instance.obterChamadoPorId(_chamadoId) ??
          ChamadosService.instance.obterChamadoPorNumeroAts(_numeroAts);
      final existingCustos = _relatorioCustosJsonAtual != null
          ? RelatorioCustosGerente.fromMap(_relatorioCustosJsonAtual!)
          : null;

      final custosAtualizados = RelatorioCustosGerente(
        horasNormais: existingCustos != null && existingCustos.horasNormais > 0
            ? existingCustos.horasNormais
            : horasNormaisCalc,
        taxaHoraNormal: existingCustos?.taxaHoraNormal ??
            chamadoBase?.taxaHorariaComercial ??
            306.0,
        horasExtras: existingCustos?.horasExtras ?? 0.0,
        taxaHoraExtra: existingCustos?.taxaHoraExtra ??
            chamadoBase?.taxaHorariaExtra ??
            459.0,
        horasEspeciais: existingCustos?.horasEspeciais ?? 0.0,
        taxaHoraEspecial: existingCustos?.taxaHoraEspecial ??
            chamadoBase?.taxaHorariaEspecial ??
            612.0,
        horasViagem: existingCustos != null && existingCustos.horasViagem > 0
            ? existingCustos.horasViagem
            : horasViagemCalc,
        taxaHoraViagem: existingCustos?.taxaHoraViagem ??
            chamadoBase?.taxaHorariaComercial ??
            306.0,
        kmRodado: kmRodado,
        taxaKm: existingCustos?.taxaKm ?? chamadoBase?.taxaKm ?? 3.20,
        pedagio: pedagio,
        refeicao: refeicao,
        hospedagem: _hospedagemAnterior,
        pecasOutros: _outrosCustosAnterior,
        observacoes: _observacoesLogAnterior,
        enviadoEm: DateTime.now(),
      );

      _relatorioGerenteEnviadoAtual = true;
      _relatorioGerenteDataAtual = DateTime.now();
      _custoTotalGeradoAtual = custosAtualizados.custoTotalGerado;
      _relatorioCustosJsonAtual = custosAtualizados.toMap();
    }

    // --------------------------------------------------------------------------
    // PASSO 1: Salvar localmente no banco de dados local (Hive) - Offline-First
    // --------------------------------------------------------------------------
    final payloadLocal = {
      'chamado_id': _chamadoId,
      'numero_ats': _numeroAts,
      'razao_social': _razaoSocial,
      'tipo_atendimento': _tipoAtendimento,
      'dias_trabalho': _diasTrabalho.map((d) => d.toMap()).toList(),
      'data_atendimento': dataAtendimento.toIso8601String(),
      'hora_inicio': horaInicioStr,
      'hora_fim': horaFimStr,
      'km_rodado': kmRodado,
      'pedagio': pedagio,
      'refeicao': refeicao,
      'hospedagem': _hospedagemAnterior,
      'outros_custos': _outrosCustosAnterior,
      if (_observacoesLogAnterior != null) 'observacoes': _observacoesLogAnterior,
      'assinatura_png_base64': base64Encode(assinaturaBytes),
      'servico_executado': _servicoExecutadoCtrl.text.trim(),
      'responsavel_nome': _responsavelNomeCtrl.text.trim(),
      'email_relatorio': _emailRelatorioCtrl.text.trim(),
      'whatsapp_relatorio': _whatsappRelatorioCtrl.text.trim(),
      'whatsapp_contato2': _whatsappContato2Ctrl.text.trim(),
      'whatsapp_tecnico': _whatsappTecnicoCtrl.text.trim(),
      'qtd_fotos': 0,
      'tem_video': false,
      'pending_sync': true,
    };

    await OfflineStorageService.instance.salvarAtendimentoLocal(
      id: _chamadoId,
      dados: payloadLocal,
      pendingSync: true,
    );

    // --------------------------------------------------------------------------
    // PASSO 2: Verificar conectividade de rede com connectivity_plus
    // --------------------------------------------------------------------------
    final connectivityResult = await Connectivity().checkConnectivity();
    final bool isOffline = connectivityResult.contains(ConnectivityResult.none) ||
        connectivityResult.isEmpty;

    if (isOffline) {
      // CENÁRIO OFFLINE: Notifica o usuário e conclui localmente
      final int versaoOffline = widget.isEnvioGerente
          ? (_versaoRelatorioAtual > 0 ? _versaoRelatorioAtual : 1)
          : _proximaVersaoRelatorio;
      await ChamadosService.instance.finalizarChamado(
        numeroAts: _numeroAts,
        chamadoId: _chamadoId,
        responsavelNome: _responsavelNomeCtrl.text.trim(),
        defeitoRelatado: _defeitoRelatado,
        servicoExecutado: _servicoExecutadoCtrl.text.trim(),
        relatorioVersao: versaoOffline,
        relatorioGerenteEnviado: _relatorioGerenteEnviadoAtual,
        relatorioGerenteData: _relatorioGerenteDataAtual,
        custoTotalGerado: _custoTotalGeradoAtual,
        relatorioCustosJson: _relatorioCustosJsonAtual,
        razaoSocial: _razaoSocial,
      );

      setState(() => _isSubmitting = false);
      if (!mounted) return;

      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: const Icon(Icons.cloud_off, color: Colors.orange, size: 48),
          title: const Text('Atendimento Salvo Offline!'),
          content: const Text(
            'Você está sem conexão com a internet no momento.\n\n'
            'Todos os dados, fotos e assinaturas foram armazenados com segurança no seu dispositivo (pending_sync = true) e serão sincronizados automaticamente assim que a conexão for restabelecida.',
          ),
          actions: [
            ElevatedButton(
              onPressed: () {
                Navigator.pop(ctx);
                Navigator.pop(context, true);
              },
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0A369D), foregroundColor: Colors.white),
              child: const Text('Entendido'),
            ),
          ],
        ),
      );
      return;
    }

    // --------------------------------------------------------------------------
    // CENÁRIO ONLINE: Upload de mídias, geração de PDF com QR Code e UPDATE no Supabase
    // --------------------------------------------------------------------------
    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              CircularProgressIndicator(color: Color(0xFF0A369D)),
              SizedBox(width: 20),
              Expanded(
                child: Text('Enviando mídias, gerando PDF e finalizando no Supabase...'),
              ),
            ],
          ),
        ),
      ),
    );

    try {
      final client = Supabase.instance.client;
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final int novaVersao = widget.isEnvioGerente
          ? (_versaoRelatorioAtual > 0 ? _versaoRelatorioAtual : 1)
          : (widget.isRevisao
              ? (_versaoRelatorioAtual > 0 ? _versaoRelatorioAtual + 1 : 2)
              : (_versaoRelatorioAtual > 0 ? _versaoRelatorioAtual + 1 : 1));
      final cleanAts = _numeroAts.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');

      // A. Upload da assinatura (apenas se nova assinatura desenhada ou se não havia URL anterior)
      String? assinaturaUrl;
      final sigPath = 'assinaturas/ats_${cleanAts}_v${novaVersao}_$timestamp.png';
      if (sigPath.toLowerCase().endsWith('.svg')) {
        throw Exception('Upload de arquivos SVG é bloqueado por diretrizes de segurança.');
      }
      if (!usandoAssinaturaNova &&
          _assinaturaUrlAnterior != null &&
          _assinaturaUrlAnterior!.trim().isNotEmpty &&
          _assinaturaUrlAnterior!.contains('/orcamentos/')) {
        assinaturaUrl = _assinaturaUrlAnterior!.trim();
      } else {
        try {
          await client.storage.from('orcamentos').uploadBinary(
                sigPath,
                assinaturaBytes,
                fileOptions: const FileOptions(contentType: 'image/png', upsert: true),
              );
          assinaturaUrl = client.storage.from('orcamentos').getPublicUrl(sigPath);
        } catch (e, stackTrace) {
          if (kDebugMode) {
            debugPrint('[AtsForm] Falha no upload da assinatura no Storage: $e\n$stackTrace');
          }
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Aviso: Assinatura salva no aparelho. Falha no envio para o servidor por instabilidade de rede.'),
                backgroundColor: Colors.orange,
              ),
            );
          }
        }
      }

      // B. URL de referência do atendimento
      final String videoUrl = 'https://pmach.com.br/ats/video/$_numeroAts';

      // C. Gerar layout do relatório em PDF (preservando custos do gerente se já enviados)
      final emailParaPdf = emailDigitado.isNotEmpty ? emailDigitado : _emailValido(_emailCliente);
      final telefoneParaPdf = whatsappDigitado.isNotEmpty ? whatsappDigitado : widget.chamado?.telefone;
      final chamadoAtual = (widget.chamado != null)
          ? widget.chamado!.copyWith(
              tipoAtendimento: _tipoAtendimento,
              servicoExecutado: _servicoExecutadoCtrl.text.trim(),
              responsavelAceiteNome: _responsavelNomeCtrl.text.trim(),
              emailCliente: emailParaPdf.isNotEmpty ? emailParaPdf : widget.chamado!.emailCliente,
              telefone: telefoneParaPdf,
              relatorioVersao: novaVersao,
              relatorioGerenteEnviado: _relatorioGerenteEnviadoAtual,
              relatorioGerenteData: _relatorioGerenteDataAtual,
              custoTotalGerado: _custoTotalGeradoAtual,
              relatorioCustosJson: _relatorioCustosJsonAtual,
              status: ChamadoStatus.finalizado,
            )
          : Chamado(
              id: _chamadoId,
              numeroAts: _numeroAts,
              razaoSocial: _razaoSocial,
              endereco: _endereco,
              emailCliente: emailParaPdf.isNotEmpty ? emailParaPdf : null,
              telefone: telefoneParaPdf,
              tipoAtendimento: _tipoAtendimento,
              modeloMaquina: _modeloMaquina,
              fabricante: _fabricante,
              numeroSerie: _numeroSerie,
              defeitoRelatado: _defeitoRelatado,
              servicoExecutado: _servicoExecutadoCtrl.text.trim(),
              relatorioVersao: novaVersao,
              relatorioGerenteEnviado: _relatorioGerenteEnviadoAtual,
              relatorioGerenteData: _relatorioGerenteDataAtual,
              custoTotalGerado: _custoTotalGeradoAtual,
              relatorioCustosJson: _relatorioCustosJsonAtual,
              tokenUrl: _chamadoId,
              status: ChamadoStatus.finalizado,
            );

      final RelatorioCustosGerente? custosParaPdf =
          (_relatorioGerenteEnviadoAtual && _relatorioCustosJsonAtual != null)
              ? RelatorioCustosGerente.fromMap(_relatorioCustosJsonAtual!)
              : null;

      final pdfBytes = await AtsPdfService.instance.gerarRelatorioAtsPdf(
        chamado: chamadoAtual,
        logHoras: logHoras,
        diasTrabalho: _diasTrabalho,
        servicoExecutado: _servicoExecutadoCtrl.text.trim(),
        assinaturaBytes: assinaturaBytes,
        responsavelNome: _responsavelNomeCtrl.text.trim(),
        assinaturaTecnicoBytes: assinaturaTecnicoBytes,
        tecnicoAssinaturaNome: _tecnicoAssinaturaNomeCtrl.text.trim(),
        videoUrl: videoUrl,
        versao: novaVersao,
        custosGerente: custosParaPdf,
      );

      // D. Upload do PDF finalizado versionado (v1, v2, v3...) para o Storage
      String? pdfUrl;
      final pdfPath = 'relatorios_ats/ats_${cleanAts}_v$novaVersao.pdf';
      try {
        await client.storage.from('orcamentos').uploadBinary(
              pdfPath,
              pdfBytes,
              fileOptions: const FileOptions(contentType: 'application/pdf', upsert: true),
            );
        pdfUrl = '${client.storage.from('orcamentos').getPublicUrl(pdfPath)}?t=$timestamp';
      } catch (e, stackTrace) {
        if (kDebugMode) {
          debugPrint('[AtsForm] Falha no upload do PDF final no Storage: $e\n$stackTrace');
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Aviso: PDF gerado localmente. Upload pendente de conexão estável com a nuvem.'),
              backgroundColor: Colors.orange,
            ),
          );
        }
      }

      // E. UPDATE na tabela chamados atualizando relatório final (mantém barra p/ Gerente Laranja até enviar Relatório p/ Gerente)
      final updateData = <String, dynamic>{
        'status': ChamadoStatus.finalizado,
        'tipo_atendimento': _tipoAtendimento,
        if (assinaturaUrl != null) 'assinatura_url': assinaturaUrl,
        if (pdfUrl != null) 'relatorio_pdf_url': pdfUrl,
        'relatorio_versao': novaVersao,
        'relatorio_gerente_enviado': _relatorioGerenteEnviadoAtual,
        if (_relatorioGerenteDataAtual != null)
          'relatorio_gerente_data': _relatorioGerenteDataAtual!.toIso8601String(),
        if (widget.isEnvioGerente) 'custo_total_gerado': _custoTotalGeradoAtual,
        if (widget.isEnvioGerente && _relatorioCustosJsonAtual != null)
          'relatorio_custos_json': _relatorioCustosJsonAtual,
        if (_razaoSocialCtrl.text.trim().isNotEmpty)
          'razao_social': _razaoSocialCtrl.text.trim(),
        if (_enderecoCtrl.text.trim().isNotEmpty)
          'endereco': _enderecoCtrl.text.trim(),
        if (_modeloMaquinaCtrl.text.trim().isNotEmpty)
          'modelo_maquina': _modeloMaquinaCtrl.text.trim(),
        if (_fabricanteCtrl.text.trim().isNotEmpty)
          'fabricante': _fabricanteCtrl.text.trim(),
        if (_numeroSerieCtrl.text.trim().isNotEmpty)
          'numero_serie': _numeroSerieCtrl.text.trim(),
        if (_defeitoRelatadoCtrl.text.trim().isNotEmpty)
          'defeito_relatado': _defeitoRelatadoCtrl.text.trim(),
        'servico_executado': _servicoExecutadoCtrl.text.trim(),
        'termos_aceitos': true,
        'responsavel_aceite_nome': _responsavelNomeCtrl.text.trim(),
        if (emailDigitado.isNotEmpty || _emailValido(_emailClienteCtrl.text).isNotEmpty)
          'email_cliente': emailDigitado.isNotEmpty ? emailDigitado : _emailValido(_emailClienteCtrl.text),
        if (emailDigitado.isNotEmpty || _emailValido(_emailClienteCtrl.text).isNotEmpty)
          'cliente_email': emailDigitado.isNotEmpty ? emailDigitado : _emailValido(_emailClienteCtrl.text),
        if (whatsappDigitado.isNotEmpty) 'telefone': whatsappDigitado,
        'aceite_data': DateTime.now().toIso8601String(),
        'updated_at': DateTime.now().toIso8601String(),
      };

      if (_chamadoId.isNotEmpty && !_chamadoId.startsWith('c-')) {
        await client.from('chamados').update(updateData).eq('id', _chamadoId);
      } else {
        await client.from('chamados').update(updateData).eq('numero_ats', _numeroAts);
      }

      // E.1 Somente após upload do novo PDF e UPDATE no banco, remove versão anterior do PDF
      // (e remove assinatura anterior apenas quando uma nova assinatura foi enviada)
      if (pdfUrl != null) {
        try {
          final oldPaths = <String>{};
          String? extractPath(String? url) {
            if (url == null || url.trim().isEmpty || !url.contains('/orcamentos/')) {
              return null;
            }
            var p = url.split('/orcamentos/').last.split('?').first;
            try {
              p = Uri.decodeFull(p);
            } catch (_) {}
            p = p.replaceFirst(RegExp(r'^/+'), '').trim();
            return p.isEmpty ? null : p;
          }

          final prevRelPath = extractPath(_relatorioPdfUrlAnterior);
          if (prevRelPath != null && prevRelPath != pdfPath) {
            oldPaths.add(prevRelPath);
          }

          const legacyRawPrefix = 'relatorios_ats/ats_';
          final legacyFinal = '$legacyRawPrefix${cleanAts}_final.pdf';
          if (legacyFinal != pdfPath) {
            oldPaths.add(legacyFinal);
          }
          if (novaVersao > 1) {
            final prevVerPath = 'relatorios_ats/ats_${cleanAts}_v${novaVersao - 1}.pdf';
            if (prevVerPath != pdfPath) {
              oldPaths.add(prevVerPath);
            }
          }

          if (usandoAssinaturaNova &&
              assinaturaUrl != null &&
              assinaturaUrl != _assinaturaUrlAnterior) {
            final prevSigPath = extractPath(_assinaturaUrlAnterior);
            if (prevSigPath != null &&
                prevSigPath.startsWith('assinaturas/ats_') &&
                prevSigPath != sigPath) {
              oldPaths.add(prevSigPath);
            }
          }

          if (oldPaths.isNotEmpty) {
            await client.storage.from('orcamentos').remove(oldPaths.toList());
          }
        } catch (delErr) {
          if (kDebugMode) {
            debugPrint('[AtsForm] Aviso ao remover versão anterior no Storage: $delErr');
          }
        }
      }

      // F. INSERT na tabela log_horas_custos (substituindo registro anterior para evitar duplicidade)
      try {
        if (_chamadoId.isNotEmpty && !_chamadoId.startsWith('c-')) {
          await client.from('log_horas_custos').delete().eq('id_chamado', _chamadoId);
          await client.from('log_horas_custos').insert({
            'id_chamado': _chamadoId,
            'data': '${dataAtendimento.year.toString().padLeft(4, '0')}-${dataAtendimento.month.toString().padLeft(2, '0')}-${dataAtendimento.day.toString().padLeft(2, '0')}',
            'hora_inicio': horaInicioStr,
            'hora_fim': horaFimStr,
            'km_rodado': kmRodado,
            'pedagio': pedagio,
            'refeicao': refeicao,
            'hospedagem': _hospedagemAnterior,
            'outros_custos': _outrosCustosAnterior,
            if (_observacoesLogAnterior != null) 'observacoes': _observacoesLogAnterior,
          });

          // Gravação dos múltiplos dias em ats_dias_trabalho
          await client.from('ats_dias_trabalho').delete().eq('chamado_id', _chamadoId);
          if (_diasTrabalho.isNotEmpty) {
            final diasRows = _diasTrabalho.map((d) => {
              'chamado_id': _chamadoId,
              'data': '${d.data.year.toString().padLeft(4, '0')}-${d.data.month.toString().padLeft(2, '0')}-${d.data.day.toString().padLeft(2, '0')}',
              'hora_inicio': d.horaInicio,
              'hora_fim': d.horaFim ?? '17:00',
              'hora_almoco': d.horaAlmoco,
              'hora_viagem': d.horaViagem,
              'numero_tecnicos': d.numeroTecnicos,
              'nomes_tecnicos': d.nomesTecnicos.trim().isNotEmpty ? d.nomesTecnicos.trim() : 'Técnico Responsável',
              'tecnicos_ids': d.tecnicosIds,
              'horas_liquidas_minutos': d.horasLiquidasMinutos,
            }).toList();
            await client.from('ats_dias_trabalho').insert(diasRows);
          }
        }
      } catch (logErr, stackTrace) {
        if (kDebugMode) {
          debugPrint('[AtsForm] Erro ao gravar log de horas/dias de trabalho no Supabase: $logErr\n$stackTrace');
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Aviso: Horas e dias registrados no dispositivo. Sincronização em nuvem pendente de rede.'),
              backgroundColor: Colors.orange,
            ),
          );
        }
      }

      // G. Marca sincronizado localmente e sincroniza automaticamente as planilhas da ATS
      await OfflineStorageService.instance.marcarSincronizado(_chamadoId);
      await PlanilhaReembolsoService.instance.sincronizarPlanilhaDaAts(_chamadoId);

      // H. Atualiza estado em memória (preservando defeitoRelatado e salvando servicoExecutado + relatório versionado)
      await ChamadosService.instance.finalizarChamado(
        numeroAts: _numeroAts,
        chamadoId: _chamadoId,
        assinaturaUrl: assinaturaUrl ?? '',
        responsavelNome: _responsavelNomeCtrl.text.trim(),
        defeitoRelatado: _defeitoRelatado,
        servicoExecutado: _servicoExecutadoCtrl.text.trim(),
        relatorioPdfUrl: pdfUrl,
        relatorioVersao: novaVersao,
        relatorioGerenteEnviado: _relatorioGerenteEnviadoAtual,
        relatorioGerenteData: _relatorioGerenteDataAtual,
        custoTotalGerado: _custoTotalGeradoAtual,
        relatorioCustosJson: _relatorioCustosJsonAtual,
        razaoSocial: _razaoSocial,
        endereco: _endereco,
        modeloMaquina: _modeloMaquina,
        emailCliente: emailDigitado.isNotEmpty ? emailDigitado : null,
        telefone: whatsappDigitado.isNotEmpty ? whatsappDigitado : null,
      );

      // I. Envio automático do relatório em PDF para o e-mail do cliente cadastrado
      //    (apenas quando o técnico finaliza/refaz o relatório, nunca no envio de KM p/ Gerente)
      String emailSuffix = '';
      bool emailAvisoLaranja = false;
      if (!widget.isEnvioGerente) {
        final emailClienteAtual = emailDigitado.isNotEmpty
            ? emailDigitado
            : (_emailValido(_emailCliente).isNotEmpty
                ? _emailValido(_emailCliente)
                : _emailValido(widget.chamado?.emailCliente));

        if (pdfUrl == null || _chamadoId.isEmpty || _chamadoId.startsWith('c-')) {
          emailSuffix = ' (E-mail não enviado: relatório sem link PDF na nuvem)';
          emailAvisoLaranja = true;
        } else if (emailClienteAtual.isEmpty) {
          emailSuffix = ' (E-mail não enviado: cliente sem e-mail cadastrado)';
          emailAvisoLaranja = true;
        } else {
          try {
            final emailRes = await client.functions.invoke(
              'send-ats-pdf',
              body: {
                'chamado_id': _chamadoId,
                'pdf_url': pdfUrl,
                'origem': 'tecnico',
              },
            );
            final data = emailRes.data;
            final sent = emailRes.status == 200 && data is Map && data['emailSent'] == true;
            if (sent) {
              final destino = data['emailDestino']?.toString().trim();
              emailSuffix =
                  ' E-mail enviado automaticamente para ${(destino != null && destino.isNotEmpty) ? destino : emailClienteAtual}!';
            } else {
              final msgErro = (data is Map && data['error'] != null)
                  ? data['error'].toString()
                  : 'Falha ao enviar e-mail.';
              emailSuffix = ' (E-mail não enviado: $msgErro)';
              emailAvisoLaranja = true;
            }
          } on FunctionException catch (fnErr, stackTrace) {
            if (kDebugMode) {
              debugPrint('[AtsForm] Erro Edge Function send-ats-pdf: $fnErr\n$stackTrace');
            }
            final details = fnErr.details;
            final msgErro = (details is Map && details['error'] != null)
                ? details['error'].toString()
                : (fnErr.reasonPhrase ?? 'erro no servidor de e-mail');
            emailSuffix = ' (E-mail não enviado: $msgErro)';
            emailAvisoLaranja = true;
          } catch (emailErr, stackTrace) {
            if (kDebugMode) {
              debugPrint('[AtsForm] Erro ao disparar e-mail automático: $emailErr\n$stackTrace');
            }
            emailSuffix = ' (E-mail não enviado: falha de conexão)';
            emailAvisoLaranja = true;
          }
        }
      }

      if (!mounted) return;
      Navigator.pop(context); // Fecha diálogo de carregamento
      setState(() {
        _versaoRelatorioAtual = novaVersao;
        if (pdfUrl != null) _relatorioPdfUrlAnterior = pdfUrl;
        if (assinaturaUrl != null) _assinaturaUrlAnterior = assinaturaUrl;
        _isSubmitting = false;
      });

      final String baseMsg = widget.isEnvioGerente
          ? 'KM e despesas atualizados em Finalizado v$novaVersao! Relatório p/ Gerente enviado com sucesso.'
          : (novaVersao > 1
              ? 'ATS Nº $_numeroAts atualizada para Finalizado v$novaVersao (versão anterior removida)!'
              : 'ATS Nº $_numeroAts salva como Finalizado v$novaVersao!');

      final destinosWhats = <({String chave, String titulo, String numero, Uri uri})>[];
      final responsavel = _responsavelNomeCtrl.text.trim();
      final msgWhats =
          'Olá${responsavel.isNotEmpty ? " $responsavel" : ""}! Segue o Relatório de Atendimento Técnico (ATS Nº $_numeroAts - V$novaVersao) da $_razaoSocial em PDF:\n$pdfUrl';

      void adicionarDestinoWhats(String chave, String titulo, String bruto) {
        final digits = bruto.replaceAll(RegExp(r'\D'), '');
        if (digits.length >= 10) {
          final ddi = digits.startsWith('55') ? digits : '55$digits';
          destinosWhats.add((
            chave: chave,
            titulo: titulo,
            numero: bruto.trim(),
            uri: Uri.parse('https://api.whatsapp.com/send?phone=$ddi&text=${Uri.encodeComponent(msgWhats)}'),
          ));
        }
      }

      adicionarDestinoWhats('cliente', 'Cliente', whatsappDigitado);
      adicionarDestinoWhats('contato2', '2º Contato', whatsappContato2Digitado);
      adicionarDestinoWhats('tecnico', 'Técnico', whatsappTecnicoDigitado);

      if (!widget.isEnvioGerente && pdfUrl != null && destinosWhats.isNotEmpty) {
        final whatsGeralUri = Uri.parse(
          'https://api.whatsapp.com/send?text=${Uri.encodeComponent(msgWhats)}',
        );
        final selecionados = <String>{};
        final enviados = <String>{};

        Future<void> abrirWhatsAppComFallback(Uri uri) async {
          try {
            final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
            if (!ok) {
              await launchUrl(uri, mode: LaunchMode.platformDefault);
            }
          } catch (_) {
            try {
              await launchUrl(uri, mode: LaunchMode.platformDefault);
            } catch (_) {}
          }
        }

        await showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (dlgCtx) => StatefulBuilder(
            builder: (_, setDlgState) {
              final alvosSelecionados = destinosWhats
                  .where((d) => selecionados.contains(d.chave))
                  .toList();
              final pendentes = alvosSelecionados
                  .where((d) => !enviados.contains(d.chave))
                  .toList();
              final proximo = pendentes.isNotEmpty
                  ? pendentes.first
                  : (alvosSelecionados.isNotEmpty ? alvosSelecionados.first : null);
              final todosEnviados = alvosSelecionados.isNotEmpty && pendentes.isEmpty;

              return AlertDialog(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                title: Row(
                  children: [
                    const Icon(Icons.check_circle_rounded, color: Color(0xFF10B981), size: 26),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Relatório Finalizado v$novaVersao',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                content: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '$baseMsg$emailSuffix',
                        style: const TextStyle(fontSize: 13, height: 1.4, color: Color(0xFF334155)),
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Marque os contatos desejados e depois clique em Enviar WhatsApp:',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF1E293B)),
                      ),
                      const SizedBox(height: 8),
                      for (final d in destinosWhats) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          decoration: BoxDecoration(
                            color: selecionados.contains(d.chave)
                                ? const Color(0xFFF0FDF4)
                                : const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: selecionados.contains(d.chave)
                                  ? const Color(0xFF22C55E)
                                  : const Color(0xFFCBD5E1),
                            ),
                          ),
                          child: CheckboxListTile(
                            value: selecionados.contains(d.chave),
                            onChanged: (checked) {
                              setDlgState(() {
                                if (checked == true) {
                                  selecionados.add(d.chave);
                                } else {
                                  selecionados.remove(d.chave);
                                }
                              });
                            },
                            activeColor: const Color(0xFF16A34A),
                            dense: true,
                            controlAffinity: ListTileControlAffinity.leading,
                            title: Text(
                              '${d.titulo} (${d.numero})${enviados.contains(d.chave) ? ' ✓' : ''}',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF0F172A),
                              ),
                            ),
                            secondary: TextButton(
                              onPressed: () async {
                                setDlgState(() => enviados.add(d.chave));
                                await abrirWhatsAppComFallback(d.uri);
                              },
                              style: TextButton.styleFrom(
                                foregroundColor: const Color(0xFF0A369D),
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              child: Text(
                                enviados.contains(d.chave) ? 'Reabrir' : 'Abrir',
                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 6),
                      ElevatedButton.icon(
                        onPressed: proximo == null
                            ? null
                            : () async {
                                final alvo = proximo;
                                setDlgState(() => enviados.add(alvo.chave));
                                await abrirWhatsAppComFallback(alvo.uri);
                              },
                        icon: Icon(todosEnviados ? Icons.check_circle : Icons.chat, size: 17),
                        label: Text(
                          proximo == null
                              ? 'Selecione ao menos 1 contato acima'
                              : (todosEnviados
                                  ? 'Todos selecionados abertos ✓ (Reenviar ${proximo.titulo})'
                                  : (alvosSelecionados.length > 1
                                      ? 'Enviar WhatsApp (${alvosSelecionados.length - pendentes.length + 1}/${alvosSelecionados.length}: ${proximo.titulo})'
                                      : 'Enviar WhatsApp p/ ${proximo.titulo}')),
                          overflow: TextOverflow.ellipsis,
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: todosEnviados
                              ? const Color(0xFF15803D)
                              : const Color(0xFF25D366),
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: const Color(0xFFCBD5E1),
                          disabledForegroundColor: const Color(0xFF64748B),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        ),
                      ),
                      if (alvosSelecionados.length > 1) ...[
                        const SizedBox(height: 4),
                        const Text(
                          'O navegador abre 1 conversa por clique: envie a 1ª e volte aqui para clicar na próxima.',
                          style: TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                        ),
                      ],
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: () async {
                          setDlgState(() => enviados.add('geral'));
                          await abrirWhatsAppComFallback(whatsGeralUri);
                        },
                        icon: const Icon(Icons.share_outlined, size: 17),
                        label: Text(
                          enviados.contains('geral')
                              ? 'Escolher no WhatsApp (Vários Contatos) ✓'
                              : 'Escolher no WhatsApp (Vários Contatos)',
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFF0A369D),
                          side: const BorderSide(color: Color(0xFF93C5FD)),
                          alignment: Alignment.centerLeft,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  ElevatedButton(
                    onPressed: () => Navigator.pop(dlgCtx),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0A369D),
                      foregroundColor: Colors.white,
                    ),
                    child: const Text('Concluir'),
                  ),
                ],
              );
            },
          ),
        );
        if (!mounted) return;
        Navigator.pop(context, true);
        return;
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$baseMsg$emailSuffix'),
          backgroundColor: emailAvisoLaranja ? Colors.orange.shade800 : const Color(0xFF10B981),
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: emailAvisoLaranja ? 6 : 4),
        ),
      );

      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        Navigator.pop(context); // Fecha diálogo
        setState(() => _isSubmitting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Sem conexão com a nuvem no momento. Registro mantido localmente.'),
            backgroundColor: Colors.orange,
          ),
        );
        Navigator.pop(context, true);
      }
    }
  }

  // ============================================================================
  // INTERFACE PRINCIPAL (5 SEÇÕES ESTRUTURADAS)
  // ============================================================================
  @override
  Widget build(BuildContext context) {
    final dateFormat = DateFormat('dd/MM/yyyy');

    final bodyWidget = SafeArea(
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.isEmbedded) ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.assignment_outlined, color: Color(0xFF0A369D), size: 20),
                          const SizedBox(width: 8),
                          Text(
                            'Relatório O.S. $_numeroAts',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Color(0xFF0F172A)),
                          ),
                        ],
                      ),
                      Row(
                        children: [
                          IconButton(
                            icon: _isSyncing
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(color: Color(0xFF0A369D), strokeWidth: 2),
                                  )
                                : const Icon(Icons.sync, size: 20, color: Color(0xFF0A369D)),
                            tooltip: 'Sincronizar',
                            onPressed: _isSyncing ? null : () => _sincronizarDadosComSupabase(manual: true),
                          ),
                          ElevatedButton.icon(
                            onPressed: (_isSubmitting || _isSavingDraft) ? null : () => _salvarRascunho(silencioso: false),
                            icon: _isSavingDraft
                                ? const SizedBox(
                                    width: 12,
                                    height: 12,
                                    child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                                  )
                                : const Icon(Icons.save_outlined, size: 14),
                            label: const Text('Salvar Rascunho', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF0A369D),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              elevation: 0,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
              // -------------------------------------------------------------
              // BANNER DE MODO RELATÓRIO P/ GERENTE (ATUALIZAÇÃO DE KM)
              // -------------------------------------------------------------
              if (widget.isEnvioGerente) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF7ED),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFFDBA74), width: 1.5),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.directions_car_filled_outlined, color: Color(0xFFEA580C), size: 22),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Relatório p/ Gerente — Finalizado v${_versaoRelatorioAtual > 0 ? _versaoRelatorioAtual : 1}: Atualize o KM rodado e despesas gerais do atendimento abaixo e toque em "Atualizar e Enviar p/ Gerente". O status mudará para Verde na tabela do gerente.',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF9A3412),
                            fontWeight: FontWeight.w600,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // -------------------------------------------------------------
              // BANNER DE REVISÃO (REFAZER RELATÓRIO)
              // -------------------------------------------------------------
              if (widget.isRevisao) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFFBEB),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFFCD34D)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.edit_note_rounded, color: Color(0xFFD97706), size: 22),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Modo Revisão — Finalizado v$_proximaVersaoRelatorio: Ajuste os dados do relatório. A assinatura anterior do cliente é mantida automaticamente (você pode coletar uma nova assinatura apenas se desejar). Ao finalizar, a versão Finalizado v$_proximaVersaoRelatorio substituirá o Finalizado v${_versaoRelatorioAtual > 0 ? _versaoRelatorioAtual : 1}.',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF92400E),
                            fontWeight: FontWeight.w600,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // -------------------------------------------------------------
              // SEÇÃO 1: HEADER (DADOS DE LEITURA DO CLIENTE / ATS)
              // -------------------------------------------------------------
              _buildCardHeader(),
                const SizedBox(height: 12),

                // -------------------------------------------------------------
                // SEÇÃO 1.1: TIPO DE ATENDIMENTO
                // -------------------------------------------------------------
                _buildCardTipoAtendimento(),
                const SizedBox(height: 16),

                // -------------------------------------------------------------
                // SEÇÃO 2: DIAS TRABALHADOS E HORAS (MÚLTIPLOS DIAS INTERCALADOS)
                // -------------------------------------------------------------
                _buildSecaoDiasTrabalhados(dateFormat),
                const SizedBox(height: 16),

                // -------------------------------------------------------------
                // SEÇÃO 2.1: DESPESAS GERAIS DE DESLOCAMENTO
                // -------------------------------------------------------------
                _buildCardDespesasGerais(),
                const SizedBox(height: 16),

                // -------------------------------------------------------------
                // SEÇÃO 3: SERVIÇO EXECUTADO (CAMPO EXPANSÍVEL)
                // -------------------------------------------------------------
                _buildCardServicoExecutado(),
                const SizedBox(height: 16),

                // -------------------------------------------------------------
                // SEÇÃO 4: ASSINATURA (WIDGET SIGNATURE NO ECRÃ)
                // -------------------------------------------------------------
                _buildCardAssinatura(),
                const SizedBox(height: 24),

                // BOTÃO DE FINALIZAÇÃO / ENVIO P/ GERENTE
                ElevatedButton.icon(
                  onPressed: _isSubmitting ? null : _finalizarAtendimento,
                  icon: _isSubmitting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                        )
                      : Icon(
                          widget.isEnvioGerente ? Icons.send_rounded : Icons.check_circle_outline,
                          size: 20,
                        ),
                  label: Text(
                    widget.isEnvioGerente
                        ? (_isSubmitting
                            ? 'Atualizando e Enviando...'
                            : 'Atualizar e Enviar p/ Gerente (Finalizado v${_versaoRelatorioAtual > 0 ? _versaoRelatorioAtual : 1})')
                        : (widget.isRevisao
                            ? (_isSubmitting ? 'Processando Revisão...' : 'Assinar e Finalizar (v$_proximaVersaoRelatorio)')
                            : (_isSubmitting ? 'Processando Atendimento...' : 'Finalizar Atendimento ATS (v$_proximaVersaoRelatorio)')),
                    style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF10B981),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    elevation: 3,
                  ),
                ),
                const SizedBox(height: 12),

                // BOTÃO SALVAR RASCUNHO (SINCRONIZAÇÃO PC / CELULAR)
                OutlinedButton.icon(
                  onPressed: (_isSubmitting || _isSavingDraft) ? null : () => _salvarRascunho(silencioso: false),
                  icon: _isSavingDraft
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(color: Color(0xFF0A369D), strokeWidth: 2),
                        )
                      : const Icon(Icons.cloud_upload_outlined, size: 20),
                  label: Text(
                    _isSavingDraft ? 'Salvando Rascunho na Nuvem...' : 'Salvar Rascunho (Sincronizar PC / Celular)',
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF0A369D),
                    side: const BorderSide(color: Color(0xFF0A369D), width: 1.5),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
                const SizedBox(height: 8),
                const Center(
                  child: Text(
                    'Dica: Salve o rascunho no PC para preencher o memorial e horas. No celular, basta abrir o chamado para colher a assinatura com o cliente.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 11, color: Color(0xFF64748B), fontStyle: FontStyle.italic),
                  ),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      );

    if (widget.isEmbedded) {
      return Scaffold(
        backgroundColor: const Color(0xFFF8FAFC),
        body: bodyWidget,
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: Text(
          'Atendimento ATS Nº $_numeroAts',
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
        ),
        backgroundColor: const Color(0xFF0A369D),
        foregroundColor: Colors.white,
        elevation: 0,
        actions: [
          IconButton(
            icon: _isSyncing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                  )
                : const Icon(Icons.sync, size: 22),
            tooltip: 'Sincronizar com Nuvem (Recarregar do PC)',
            onPressed: _isSyncing ? null : () => _sincronizarDadosComSupabase(manual: true),
          ),
          TextButton.icon(
            onPressed: (_isSubmitting || _isSavingDraft) ? null : () => _salvarRascunho(silencioso: false),
            icon: _isSavingDraft
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                  )
                : const Icon(Icons.cloud_upload_outlined, size: 18, color: Colors.white),
            label: const Text(
              'Salvar Rascunho',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: bodyWidget,
    );
  }

  // ----------------------------------------------------------------------------
  // WIDGETS DE CADA SEÇÃO
  // ----------------------------------------------------------------------------

  /// SEÇÃO 1: Header (dados de leitura do cliente/ATS)
  Widget _buildCardHeader() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(color: Colors.black.withOpacity(0.03), blurRadius: 8, offset: const Offset(0, 2)),
        ],
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  const Icon(Icons.assignment_outlined, color: Color(0xFF0A369D), size: 22),
                  const SizedBox(width: 8),
                  Text(
                    'ATS-$_numeroAts',
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFF0A369D)),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFEFF6FF),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: const Color(0xFFBFDBFE)),
                ),
                child: const Text(
                  'Em Atendimento',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Color(0xFF1D4ED8)),
                ),
              ),
            ],
          ),
          const Divider(height: 20, color: Color(0xFFF1F5F9)),
          _buildEditableInfoRow(
            label: 'Cliente / Razão Social:',
            controller: _razaoSocialCtrl,
            hint: 'Nome ou Razão Social',
            isBold: true,
          ),
          const SizedBox(height: 6),
          _buildEditableInfoRow(
            label: 'E-mail do Cliente:',
            controller: _emailClienteCtrl,
            hint: 'Não informado',
            keyboardType: TextInputType.emailAddress,
          ),
          const SizedBox(height: 6),
          _buildEditableInfoRow(
            label: 'Local / Endereço:',
            controller: _enderecoCtrl,
            hint: 'Não informado',
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const SizedBox(
                width: 140,
                child: Text(
                  'Máquina / Fabricante:',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF64748B)),
                ),
              ),
              Expanded(
                flex: 3,
                child: _buildCompactTextField(
                  controller: _modeloMaquinaCtrl,
                  hint: 'Modelo da máquina',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: _buildCompactTextField(
                  controller: _fabricanteCtrl,
                  hint: 'Fabricante',
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _buildEditableInfoRow(
            label: 'Nº de Série:',
            controller: _numeroSerieCtrl,
            hint: 'Não informado',
          ),
          const SizedBox(height: 6),
          _buildEditableInfoRow(
            label: 'Defeito Informado:',
            controller: _defeitoRelatadoCtrl,
            hint: 'Descreva o defeito',
            valueColor: const Color(0xFFDC2626),
            maxLines: 2,
          ),
        ],
      ),
    );
  }

  Widget _buildCompactTextField({
    required TextEditingController controller,
    required String hint,
    bool isBold = false,
    Color? valueColor,
    TextInputType keyboardType = TextInputType.text,
    int maxLines = 1,
  }) {
    return TextFormField(
      controller: controller,
      keyboardType: keyboardType,
      maxLines: maxLines,
      onChanged: (_) => _syncCabecalhoFromControllers(),
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: isBold ? FontWeight.bold : FontWeight.w500,
        color: valueColor ?? const Color(0xFF1E293B),
      ),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(fontSize: 12, color: Color(0xFF94A3B8), fontWeight: FontWeight.normal),
        isDense: true,
        filled: true,
        fillColor: const Color(0xFFF8FAFC),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(6),
          borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(6),
          borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(6),
          borderSide: const BorderSide(color: Color(0xFF0A369D), width: 1.2),
        ),
      ),
    );
  }

  Widget _buildEditableInfoRow({
    required String label,
    required TextEditingController controller,
    required String hint,
    bool isBold = false,
    Color? valueColor,
    TextInputType keyboardType = TextInputType.text,
    int maxLines = 1,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 140,
          child: Text(
            label,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF64748B)),
          ),
        ),
        Expanded(
          child: _buildCompactTextField(
            controller: controller,
            hint: hint,
            isBold: isBold,
            valueColor: valueColor,
            keyboardType: keyboardType,
            maxLines: maxLines,
          ),
        ),
      ],
    );
  }

  /// SEÇÃO 1.1: Seletor Visual de Tipo de Atendimento (Garantia vs Manutenção)
  Widget _buildCardTipoAtendimento() {
    const tipos = ['SERV. ENG.', 'MANUTENÇÃO', 'INSTALAÇÃO', 'GARANTIA'];

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(color: Colors.black.withOpacity(0.03), blurRadius: 8, offset: const Offset(0, 2)),
        ],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.verified_outlined, color: Color(0xFF0A369D), size: 18),
              const SizedBox(width: 8),
              const Text(
                'TIPO DE ATENDIMENTO',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Color(0xFF0A369D)),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: _tipoAtendimento == 'GARANTIA' ? const Color(0xFFFEF2F2) : const Color(0xFFEFF6FF),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: _tipoAtendimento == 'GARANTIA' ? const Color(0xFFFECACA) : const Color(0xFFBFDBFE),
                  ),
                ),
                child: Text(
                  _tipoAtendimento,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.bold,
                    color: _tipoAtendimento == 'GARANTIA' ? const Color(0xFFDC2626) : const Color(0xFF1D4ED8),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: tipos.map((tipo) {
              final isSelected = _tipoAtendimento == tipo;
              return InkWell(
                onTap: () {
                  setState(() {
                    _tipoAtendimento = tipo;
                  });
                },
                borderRadius: BorderRadius.circular(8),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: isSelected ? const Color(0xFF0A369D) : const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: isSelected ? const Color(0xFF0A369D) : const Color(0xFFCBD5E1),
                      width: isSelected ? 1.5 : 1,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isSelected ? Icons.check_circle : Icons.radio_button_unchecked,
                        size: 16,
                        color: isSelected ? Colors.white : const Color(0xFF64748B),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        tipo,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                          color: isSelected ? Colors.white : const Color(0xFF334155),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  // ============================================================================
  // GESTÃO DINÂMICA DE DIAS DE TRABALHO (CARROSSEL HORIZONTAL)
  // ============================================================================

  void _adicionarDiaTrabalho() {
    setState(() {
      DateTime proximaData = DateTime.now();
      String nomesAnteriores = widget.chamado?.tecnicoNome ?? 'Técnico Responsável';

      if (_diasTrabalho.isNotEmpty) {
        final ultimo = _diasTrabalho.last;
        proximaData = ultimo.data.add(const Duration(days: 1));
        nomesAnteriores = ultimo.nomesTecnicos;
      }

      _diasTrabalho.add(
        DiaTrabalho(
          chamadoId: _chamadoId,
          data: proximaData,
          horaInicio: '08:00',
          horaFim: '17:00',
          horaAlmoco: '01:00',
          horaViagem: '00:00',
          numeroTecnicos: 1,
          nomesTecnicos: nomesAnteriores,
        ),
      );
      _diaAtualIndex = _diasTrabalho.length - 1;
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_diasPageController.hasClients) {
        _diasPageController.animateToPage(
          _diasTrabalho.length - 1,
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _removerDiaTrabalho(int index) {
    if (_diasTrabalho.length <= 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('O atendimento deve conter pelo menos 1 dia de trabalho registrado.'),
          backgroundColor: Color(0xFFD97706),
        ),
      );
      return;
    }
    setState(() {
      _diasTrabalho.removeAt(index);
      if (_diaAtualIndex >= _diasTrabalho.length) {
        _diaAtualIndex = _diasTrabalho.length - 1;
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_diasPageController.hasClients && _diaAtualIndex < _diasTrabalho.length) {
        _diasPageController.jumpToPage(_diaAtualIndex);
      }
    });
  }

  Future<void> _selecionarHorarioParaDia({
    required int index,
    required String label,
    required String horarioAtual,
    required Function(String) onAtualizado,
  }) async {
    final partes = horarioAtual.split(':');
    final h = partes.isNotEmpty ? (int.tryParse(partes[0]) ?? 8) : 8;
    final m = partes.length > 1 ? (int.tryParse(partes[1]) ?? 0) : 0;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: h, minute: m),
      builder: (context, child) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
          child: child!,
        );
      },
    );
    if (picked != null) {
      final formatado = '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
      setState(() {
        onAtualizado(formatado);
      });
    }
  }

  /// SEÇÃO 2: Dias de Atendimento e Horas (Carrossel Horizontal Mobile-First)
  Widget _buildSecaoDiasTrabalhados(DateFormat dateFormat) {
    int totalMinutosLiquidos = 0;
    for (var d in _diasTrabalho) {
      totalMinutosLiquidos += d.horasLiquidasMinutos;
    }
    final totalFormatado = DiaTrabalho.formatarMinutos(totalMinutosLiquidos);
    final displayIndex = _diaAtualIndex >= _diasTrabalho.length ? _diasTrabalho.length : (_diaAtualIndex + 1);

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(color: Colors.black.withOpacity(0.03), blurRadius: 8, offset: const Offset(0, 2)),
        ],
      ),
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Cabeçalho da Seção com Título, Indicador de Paginação e Botão de Adicionar
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    const Icon(Icons.calendar_month_outlined, color: Color(0xFF0A369D), size: 20),
                    const SizedBox(width: 6),
                    const Text(
                      'Dias de Atendimento',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Color(0xFF1E293B)),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEFF6FF),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFFBFDBFE)),
                      ),
                      child: Text(
                        _diaAtualIndex >= _diasTrabalho.length
                            ? '+ Novo Dia'
                            : 'Dia $displayIndex de ${_diasTrabalho.length}',
                        style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Color(0xFF1D4ED8)),
                      ),
                    ),
                  ],
                ),
                TextButton.icon(
                  onPressed: _adicionarDiaTrabalho,
                  icon: const Icon(Icons.add_circle, size: 16, color: Color(0xFF0A369D)),
                  label: const Text(
                    '+ Adicionar',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF0A369D)),
                  ),
                  style: TextButton.styleFrom(
                    backgroundColor: const Color(0xFFEFF6FF),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),

          // Carrossel Horizontal com rolagem lateral dos dias
          SizedBox(
            height: 310,
            child: PageView.builder(
              controller: _diasPageController,
              physics: const BouncingScrollPhysics(),
              itemCount: _diasTrabalho.length + 1,
              onPageChanged: (idx) {
                setState(() {
                  _diaAtualIndex = idx;
                });
              },
              itemBuilder: (context, idx) {
                if (idx == _diasTrabalho.length) {
                  return _buildCardAdicionarOutroDia();
                }
                final DiaTrabalho dia = _diasTrabalho[idx];
                return _buildCardDiaCarrossel(dia, idx);
              },
            ),
          ),
          const SizedBox(height: 10),

          // Controles de Navegação (Setas Esquerda/Direita + Indicador de Paginação)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                onPressed: _diaAtualIndex > 0 && _diasPageController.hasClients
                    ? () {
                        _diasPageController.previousPage(
                          duration: const Duration(milliseconds: 280),
                          curve: Curves.easeOutCubic,
                        );
                      }
                    : null,
                tooltip: 'Dia anterior',
                icon: const Icon(Icons.arrow_back_rounded, size: 20),
                style: IconButton.styleFrom(
                  backgroundColor: _diaAtualIndex > 0
                      ? const Color(0xFFEFF6FF)
                      : const Color(0xFFF1F5F9),
                  foregroundColor: const Color(0xFF0A369D),
                  disabledForegroundColor: const Color(0xFFCBD5E1),
                  minimumSize: const Size(38, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  side: BorderSide(
                    color: _diaAtualIndex > 0
                        ? const Color(0xFFBFDBFE)
                        : const Color(0xFFE2E8F0),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: List.generate(_diasTrabalho.length + 1, (dotIdx) {
                  final isSelected = dotIdx == _diaAtualIndex;
                  final isAddCard = dotIdx == _diasTrabalho.length;
                  return GestureDetector(
                    onTap: () {
                      if (_diasPageController.hasClients) {
                        _diasPageController.animateToPage(
                          dotIdx,
                          duration: const Duration(milliseconds: 280),
                          curve: Curves.easeOutCubic,
                        );
                      }
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 250),
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      height: 6,
                      width: isSelected ? 20 : 6,
                      decoration: BoxDecoration(
                        color: isSelected
                            ? (isAddCard ? const Color(0xFF10B981) : const Color(0xFF0A369D))
                            : const Color(0xFFCBD5E1),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  );
                }),
              ),
              const SizedBox(width: 12),
              IconButton(
                onPressed: _diaAtualIndex < _diasTrabalho.length && _diasPageController.hasClients
                    ? () {
                        _diasPageController.nextPage(
                          duration: const Duration(milliseconds: 280),
                          curve: Curves.easeOutCubic,
                        );
                      }
                    : null,
                tooltip: 'Próximo dia',
                icon: const Icon(Icons.arrow_forward_rounded, size: 20),
                style: IconButton.styleFrom(
                  backgroundColor: _diaAtualIndex < _diasTrabalho.length
                      ? const Color(0xFFEFF6FF)
                      : const Color(0xFFF1F5F9),
                  foregroundColor: const Color(0xFF0A369D),
                  disabledForegroundColor: const Color(0xFFCBD5E1),
                  minimumSize: const Size(38, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  side: BorderSide(
                    color: _diaAtualIndex < _diasTrabalho.length
                        ? const Color(0xFFBFDBFE)
                        : const Color(0xFFE2E8F0),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Barra de Resumo das Horas Totais
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.swipe_outlined, size: 15, color: Color(0xFF64748B)),
                      const SizedBox(width: 5),
                      Text(
                        'Use as setas ou deslize (${_diasTrabalho.length} dia${_diasTrabalho.length > 1 ? "s" : ""})',
                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Color(0xFF475569)),
                      ),
                    ],
                  ),
                  Text(
                    'Total Líquido: $totalFormatado',
                    style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: Color(0xFF0A369D)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Card individual compacto para o dia trabalhado no carrossel
  Widget _buildCardDiaCarrossel(DiaTrabalho dia, int idx) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.02),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Linha de Cabeçalho do Card (Dia, Horas Líquidas, Lixeira)
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xFF0A369D),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  'Dia ${idx + 1}',
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xFFECFDF5),
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: const Color(0xFFA7F3D0)),
                ),
                child: Text(
                  'Líquido: ${dia.horasLiquidasFormatadas}',
                  style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Color(0xFF065F46)),
                ),
              ),
              if (dia.horasViagemMinutos > 0) ...[
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEFF6FF),
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: const Color(0xFFBFDBFE)),
                  ),
                  child: Text(
                    'Viagem: ${dia.horasViagemFormatadas}',
                    style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: Color(0xFF1D4ED8)),
                  ),
                ),
              ],
              const Spacer(),
              if (_diasTrabalho.length > 1)
                IconButton(
                  icon: const Icon(Icons.delete_outline, color: Color(0xFFDC2626), size: 19),
                  tooltip: 'Remover este dia',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: () => _removerDiaTrabalho(idx),
                ),
            ],
          ),
          const SizedBox(height: 8),

          // Seletor de Data
          InkWell(
            onTap: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: dia.data,
                firstDate: DateTime(2025),
                lastDate: DateTime(2030),
              );
              if (picked != null) {
                setState(() {
                  _diasTrabalho[idx] = dia.copyWith(data: picked);
                });
              }
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: const Color(0xFFCBD5E1)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.calendar_today, size: 14, color: Color(0xFF0A369D)),
                      const SizedBox(width: 6),
                      Text(
                        'Data: ${dia.dataFormatada}',
                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: Color(0xFF1E293B)),
                      ),
                    ],
                  ),
                  const Text(
                    'Alterar',
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: Color(0xFF0A369D)),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),

          // Grade 2x2 com Seletores de Horário
          Row(
            children: [
              Expanded(
                child: _buildTimePickerTile(
                  label: 'Início Expediente',
                  timeText: dia.horaInicio,
                  icon: Icons.play_arrow_outlined,
                  onTap: () => _selecionarHorarioParaDia(
                    index: idx,
                    label: 'Hora Início',
                    horarioAtual: dia.horaInicio,
                    onAtualizado: (val) => _diasTrabalho[idx] = dia.copyWith(horaInicio: val),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _buildTimePickerTile(
                  label: 'Fim Expediente',
                  timeText: dia.horaFim ?? '17:00',
                  icon: Icons.stop_outlined,
                  onTap: () => _selecionarHorarioParaDia(
                    index: idx,
                    label: 'Hora Fim',
                    horarioAtual: dia.horaFim ?? '17:00',
                    onAtualizado: (val) => _diasTrabalho[idx] = dia.copyWith(horaFim: val),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: _buildTimePickerTile(
                  label: 'Tempo Almoço',
                  timeText: dia.horaAlmoco,
                  icon: Icons.restaurant_outlined,
                  onTap: () => _selecionarHorarioParaDia(
                    index: idx,
                    label: 'Tempo de Almoço',
                    horarioAtual: dia.horaAlmoco,
                    onAtualizado: (val) => _diasTrabalho[idx] = dia.copyWith(horaAlmoco: val),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _buildTimePickerTile(
                  label: 'Tempo Deslocamento',
                  timeText: dia.horaViagem,
                  icon: Icons.directions_car_outlined,
                  onTap: () => _selecionarHorarioParaDia(
                    index: idx,
                    label: 'Tempo de Deslocamento',
                    horarioAtual: dia.horaViagem,
                    onAtualizado: (val) => _diasTrabalho[idx] = dia.copyWith(horaViagem: val),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),

          // Equipe Técnica Alocada
          Row(
            children: [
              SizedBox(
                width: 78,
                child: TextFormField(
                  key: ValueKey('num_tec_${idx}_${dia.numeroTecnicos}'),
                  initialValue: dia.numeroTecnicos.toString(),
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'Nº Técn.',
                    labelStyle: const TextStyle(fontSize: 10),
                    filled: true,
                    fillColor: Colors.white,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                    isDense: true,
                  ),
                  style: const TextStyle(fontSize: 12),
                  onChanged: (val) {
                    final parsed = int.tryParse(val) ?? 1;
                    _diasTrabalho[idx] = dia.copyWith(numeroTecnicos: parsed > 0 ? parsed : 1);
                  },
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: TextFormField(
                  key: ValueKey('nomes_tec_${idx}_${dia.nomesTecnicos}'),
                  initialValue: dia.nomesTecnicos,
                  decoration: InputDecoration(
                    labelText: 'Técnicos Alocados',
                    labelStyle: const TextStyle(fontSize: 10),
                    hintText: 'Ex: Ricardo / Santin',
                    hintStyle: const TextStyle(fontSize: 10, color: Color(0xFF94A3B8)),
                    filled: true,
                    fillColor: Colors.white,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    isDense: true,
                  ),
                  style: const TextStyle(fontSize: 11),
                  onChanged: (val) {
                    _diasTrabalho[idx] = dia.copyWith(nomesTecnicos: val);
                  },
                ),
              ),
              const SizedBox(width: 4),
              InkWell(
                onTap: () => _abrirSeletorEquipeParaDia(idx, dia),
                borderRadius: BorderRadius.circular(6),
                child: Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEFF6FF),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: const Color(0xFFBFDBFE)),
                  ),
                  child: const Icon(Icons.group_add_outlined, size: 18, color: Color(0xFF0A369D)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Card no final do carrossel para inclusão rápida de mais um dia
  Widget _buildCardAdicionarOutroDia() {
    return InkWell(
      onTap: _adicionarDiaTrabalho,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0xFFF0FDF4),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFF86EFAC), width: 1.5),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: const BoxDecoration(
                color: Color(0xFFDCFCE7),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.add, size: 30, color: Color(0xFF15803D)),
            ),
            const SizedBox(height: 12),
            Text(
              '+ Adicionar Dia ${_diasTrabalho.length + 1}',
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Color(0xFF15803D)),
            ),
            const SizedBox(height: 6),
            const Text(
              'Toque aqui para registrar mais um dia de atendimento',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: Color(0xFF475569)),
            ),
          ],
        ),
      ),
    );
  }

  /// Modal interativo para seleção de técnicos cadastrados para o dia específico
  Future<void> _abrirSeletorEquipeParaDia(int idx, DiaTrabalho dia) async {
    if (_listaTecnicosDisponiveis.isEmpty) {
      await _carregarTecnicosDisponiveis();
    }

    final List<String> selecionadosIds = List.from(dia.tecnicosIds);
    final List<String> nomesAtuais = dia.nomesTecnicos
        .split(RegExp(r'[/,;+]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    // Se não tinha IDs mas tinha nomes, tenta correlacionar com a base
    if (selecionadosIds.isEmpty && nomesAtuais.isNotEmpty) {
      for (final tec in _listaTecnicosDisponiveis) {
        final nomeTec = tec['nome']?.toString().toLowerCase() ?? '';
        final idTec = tec['id']?.toString() ?? '';
        if (nomesAtuais.any((n) => nomeTec.contains(n.toLowerCase()) || n.toLowerCase().contains(nomeTec))) {
          if (!selecionadosIds.contains(idTec) && idTec.isNotEmpty) {
            selecionadosIds.add(idTec);
          }
        }
      }
    }

    if (!mounted) return;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (bottomContext, setModalState) {
            return SafeArea(
              child: Container(
                padding: const EdgeInsets.all(16),
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.75,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.group, color: Color(0xFF0A369D), size: 22),
                            const SizedBox(width: 8),
                            Text(
                              'Equipe do Dia ${idx + 1}',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF0A369D),
                              ),
                            ),
                          ],
                        ),
                        IconButton(
                          icon: const Icon(Icons.close, size: 20),
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                    const Text(
                      'Marque os técnicos que prestaram atendimento neste dia específico para o fechamento individual de horas.',
                      style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                    ),
                    const Divider(height: 20),
                    if (_listaTecnicosDisponiveis.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 24),
                        child: Center(
                          child: Text(
                            'Nenhum técnico cadastrado na base ou dispositivo offline.',
                            style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
                          ),
                        ),
                      )
                    else
                      Expanded(
                        child: ListView.separated(
                          itemCount: _listaTecnicosDisponiveis.length,
                          separatorBuilder: (_, __) => const Divider(height: 1, color: Color(0xFFF1F5F9)),
                          itemBuilder: (context, tecIdx) {
                            final tec = _listaTecnicosDisponiveis[tecIdx];
                            final id = tec['id']?.toString() ?? '';
                            final nome = tec['nome']?.toString() ?? 'Sem Nome';
                            final email = tec['email']?.toString() ?? '';
                            final perfil = tec['perfil']?.toString() ?? 'Técnico';
                            final isChecked = selecionadosIds.contains(id);

                            return CheckboxListTile(
                              value: isChecked,
                              activeColor: const Color(0xFF0A369D),
                              dense: true,
                              title: Text(
                                nome,
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                              ),
                              subtitle: Text(
                                '$perfil • $email',
                                style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                              ),
                              onChanged: (val) {
                                setModalState(() {
                                  if (val == true) {
                                    if (!selecionadosIds.contains(id)) selecionadosIds.add(id);
                                  } else {
                                    selecionadosIds.remove(id);
                                  }
                                });
                              },
                            );
                          },
                        ),
                      ),
                    const SizedBox(height: 12),
                    ElevatedButton(
                      onPressed: () {
                        final nomesSelecionados = <String>[];
                        for (final id in selecionadosIds) {
                          final match = _listaTecnicosDisponiveis.firstWhere(
                            (t) => t['id']?.toString() == id,
                            orElse: () => {'nome': ''},
                          );
                          final n = match['nome']?.toString() ?? '';
                          if (n.isNotEmpty) nomesSelecionados.add(n);
                        }

                        final strNomes = nomesSelecionados.isNotEmpty
                            ? nomesSelecionados.join(' / ')
                            : dia.nomesTecnicos;
                        final qtdTec = selecionadosIds.isNotEmpty
                            ? selecionadosIds.length
                            : (dia.numeroTecnicos > 0 ? dia.numeroTecnicos : 1);

                        setState(() {
                          _diasTrabalho[idx] = dia.copyWith(
                            tecnicosIds: selecionadosIds,
                            numeroTecnicos: qtdTec,
                            nomesTecnicos: strNomes,
                          );
                        });

                        Navigator.pop(ctx);
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0A369D),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      child: Text(
                        'Confirmar Equipe (${selecionadosIds.length} selecionado${selecionadosIds.length == 1 ? "" : "s"})',
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// SEÇÃO 2.1: Despesas Gerais do Atendimento (KM, Pedágio, Refeição)
  Widget _buildCardDespesasGerais() {
    final destacarKm = widget.isEnvioGerente;
    return Container(
      key: _despesasGeraisKey,
      decoration: BoxDecoration(
        color: destacarKm ? const Color(0xFFFFFBF5) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: destacarKm ? const Color(0xFFEA580C) : const Color(0xFFE2E8F0),
          width: destacarKm ? 2.0 : 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: destacarKm
                ? const Color(0xFFEA580C).withOpacity(0.12)
                : Colors.black.withOpacity(0.03),
            blurRadius: destacarKm ? 12 : 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.directions_car_outlined,
                color: destacarKm ? const Color(0xFFEA580C) : const Color(0xFF0A369D),
                size: 20,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Despesas Gerais do Atendimento',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Color(0xFF1E293B)),
                ),
              ),
              if (destacarKm)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFEDD5),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: const Color(0xFFFDBA74)),
                  ),
                  child: const Text(
                    'Atualize o KM aqui',
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Color(0xFFC2410C)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  controller: _kmRodadoCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Km Rodado',
                    suffixText: 'km',
                    filled: true,
                    fillColor: const Color(0xFFF8FAFC),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextFormField(
                  controller: _pedagioCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Pedágio (R\$)',
                    prefixText: 'R\$ ',
                    filled: true,
                    fillColor: const Color(0xFFF8FAFC),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextFormField(
                  controller: _refeicaoCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Refeição (R\$)',
                    prefixText: 'R\$ ',
                    filled: true,
                    fillColor: const Color(0xFFF8FAFC),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTimePickerTile({
    required String label,
    required String timeText,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFFCBD5E1)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(fontSize: 10, color: Color(0xFF64748B), fontWeight: FontWeight.w500)),
            const SizedBox(height: 2),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  timeText,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Color(0xFF1E293B)),
                ),
                Icon(icon, size: 15, color: const Color(0xFF0A369D)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// SEÇÃO 3: Serviço Executado (campo expansível)
  Widget _buildCardServicoExecutado() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(color: Colors.black.withOpacity(0.03), blurRadius: 8, offset: const Offset(0, 2)),
        ],
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.build_circle_outlined, color: Color(0xFF0A369D), size: 20),
              SizedBox(width: 8),
              Text(
                'Serviço Executado (Memorial Técnico)',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Color(0xFF1E293B)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextFormField(
            controller: _servicoExecutadoCtrl,
            maxLines: 5,
            decoration: InputDecoration(
              hintText: 'Descreva os procedimentos executados, testes de carga, peças ajustadas ou substituídas e observações relevantes...',
              hintStyle: const TextStyle(fontSize: 13, color: Color(0xFF94A3B8)),
              filled: true,
              fillColor: const Color(0xFFF8FAFC),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              contentPadding: const EdgeInsets.all(12),
            ),
          ),
        ],
      ),
    );
  }

  /// SEÇÃO 4: Assinatura (área com widget Signature no ecrã)
  Widget _buildCardAssinatura() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(color: Colors.black.withOpacity(0.03), blurRadius: 8, offset: const Offset(0, 2)),
        ],
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Row(
                children: [
                  Icon(Icons.draw_outlined, color: Color(0xFF0A369D), size: 20),
                  SizedBox(width: 8),
                  Text(
                    'Assinatura do Cliente',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Color(0xFF1E293B)),
                  ),
                ],
              ),
              if (_manterAssinaturaExistente && _assinaturaSalvaBytes != null)
                TextButton.icon(
                  onPressed: () {
                    setState(() {
                      _manterAssinaturaExistente = false;
                      _signatureController.clear();
                    });
                  },
                  icon: const Icon(Icons.edit_outlined, size: 16, color: Color(0xFF0A369D)),
                  label: const Text(
                    'Coletar Nova Assinatura',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: Color(0xFF0A369D)),
                  ),
                )
              else
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_assinaturaSalvaBytes != null)
                      TextButton.icon(
                        onPressed: () {
                          _signatureController.clear();
                          setState(() => _manterAssinaturaExistente = true);
                        },
                        icon: const Icon(Icons.verified_outlined, size: 16, color: Color(0xFF15803D)),
                        label: const Text(
                          'Manter Anterior',
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: Color(0xFF15803D)),
                        ),
                      ),
                    TextButton.icon(
                      onPressed: () {
                        _signatureController.clear();
                        setState(() {});
                      },
                      icon: const Icon(Icons.cleaning_services_outlined, size: 16, color: Color(0xFF64748B)),
                      label: const Text('Limpar', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 8),

          if (_manterAssinaturaExistente && _assinaturaSalvaBytes != null) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFF0FDF4),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFF86EFAC), width: 1.5),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.verified_user_rounded, size: 16, color: Color(0xFF15803D)),
                      SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Assinatura do cliente mantida da versão anterior',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF15803D),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Container(
                    height: 115,
                    width: double.infinity,
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: const Color(0xFFCBD5E1)),
                    ),
                    child: Image.memory(
                      _assinaturaSalvaBytes!,
                      fit: BoxFit.contain,
                    ),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () {
                      setState(() {
                        _manterAssinaturaExistente = false;
                        _signatureController.clear();
                      });
                    },
                    icon: const Icon(Icons.draw_outlined, size: 16),
                    label: const Text('Coletar Nova Assinatura'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF0A369D),
                      side: const BorderSide(color: Color(0xFF93C5FD)),
                      backgroundColor: Colors.white,
                      textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),
          ] else ...[
            // Widget Signature oficial do pacote 'signature'
            Container(
              height: 160,
              width: double.infinity,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFCBD5E1), width: 1.5),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Stack(
                  children: [
                    Signature(
                      controller: _signatureController,
                      height: 160,
                      backgroundColor: Colors.white,
                    ),
                    if (_signatureController.isEmpty)
                      const Center(
                        child: Text(
                          'Toque e assine neste campo',
                          style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 14),

          // Nome Legível
          TextFormField(
            controller: _responsavelNomeCtrl,
            decoration: InputDecoration(
              labelText: 'Nome Legível de Quem Está Assinando o Relatório *',
              hintText: 'Digite o nome de quem está assinando agora',
              filled: true,
              fillColor: const Color(0xFFF8FAFC),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            ),
            validator: (v) => (v == null || v.trim().isEmpty) ? 'Informe o nome do responsável' : null,
          ),

          const SizedBox(height: 22),
          const Divider(color: Color(0xFFE2E8F0)),
          const SizedBox(height: 14),

          // Assinatura do Técnico
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Row(
                children: [
                  Icon(Icons.engineering_outlined, color: Color(0xFF0A369D), size: 20),
                  SizedBox(width: 8),
                  Text(
                    'Assinatura do Técnico *',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Color(0xFF1E293B)),
                  ),
                ],
              ),
              TextButton.icon(
                onPressed: () {
                  _tecnicoSignatureController.clear();
                  setState(() {});
                },
                icon: const Icon(Icons.cleaning_services_outlined, size: 16, color: Color(0xFF64748B)),
                label: const Text('Limpar', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            height: 160,
            width: double.infinity,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFCBD5E1), width: 1.5),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Stack(
                children: [
                  Signature(
                    controller: _tecnicoSignatureController,
                    height: 160,
                    backgroundColor: Colors.white,
                  ),
                  if (_tecnicoSignatureController.isEmpty)
                    const Center(
                      child: Text(
                        'Toque e assine neste campo (Técnico)',
                        style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          TextFormField(
            controller: _tecnicoAssinaturaNomeCtrl,
            decoration: InputDecoration(
              labelText: 'Nome Legível do Técnico *',
              hintText: 'Digite o nome completo do técnico responsável',
              filled: true,
              fillColor: const Color(0xFFF8FAFC),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            ),
            validator: (v) => (v == null || v.trim().isEmpty) ? 'Informe o nome do técnico' : null,
          ),
          const SizedBox(height: 12),

          // E-mail para envio do PDF do relatório final
          TextFormField(
            controller: _emailRelatorioCtrl,
            keyboardType: TextInputType.emailAddress,
            decoration: InputDecoration(
              labelText: 'E-mail para Receber o PDF do Relatório',
              hintText: 'Ex: cliente@empresa.com.br',
              prefixIcon: const Icon(Icons.email_outlined, size: 19, color: Color(0xFF0A369D)),
              filled: true,
              fillColor: const Color(0xFFF8FAFC),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            ),
            validator: (v) {
              final val = (v ?? '').trim();
              if (val.isNotEmpty && (!val.contains('@') || !val.contains('.'))) {
                return 'Informe um e-mail válido';
              }
              return null;
            },
          ),
          const SizedBox(height: 12),

          // WhatsApp do Cliente (Principal)
          TextFormField(
            controller: _whatsappRelatorioCtrl,
            keyboardType: TextInputType.phone,
            decoration: InputDecoration(
              labelText: 'WhatsApp do Cliente (para receber o PDF)',
              hintText: 'Ex: (47) 99999-0000',
              prefixIcon: const Icon(Icons.chat_outlined, size: 19, color: Color(0xFF16A34A)),
              filled: true,
              fillColor: const Color(0xFFF8FAFC),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            ),
          ),
          const SizedBox(height: 12),

          // WhatsApp Adicional (2º Contato)
          TextFormField(
            controller: _whatsappContato2Ctrl,
            keyboardType: TextInputType.phone,
            decoration: InputDecoration(
              labelText: 'WhatsApp Adicional (2º Contato - Opcional)',
              hintText: 'Ex: (47) 98888-0000',
              prefixIcon: const Icon(Icons.group_add_outlined, size: 19, color: Color(0xFF16A34A)),
              filled: true,
              fillColor: const Color(0xFFF8FAFC),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            ),
          ),
          const SizedBox(height: 12),

          // WhatsApp do Técnico (Cópia do Relatório)
          TextFormField(
            controller: _whatsappTecnicoCtrl,
            keyboardType: TextInputType.phone,
            decoration: InputDecoration(
              labelText: 'WhatsApp do Técnico (para receber cópia - Opcional)',
              hintText: 'Ex: (47) 97777-0000',
              prefixIcon: const Icon(Icons.engineering_outlined, size: 19, color: Color(0xFF0A369D)),
              filled: true,
              fillColor: const Color(0xFFF8FAFC),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            ),
          ),
        ],
      ),
    );
  }
}
