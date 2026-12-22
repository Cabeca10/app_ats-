import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:printing/printing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'atendimento_screen.dart';
import '../../models/chamado.dart';
import '../../models/dia_trabalho.dart';
import '../../models/log_horas_custos.dart';
import '../../models/relatorio_custos_gerente.dart';
import '../../services/ats_pdf_service.dart';
import '../../services/chamados_service.dart';
import '../../services/offline_storage_service.dart';
import '../../services/orientation_service.dart';
import '../../services/orcamento_pdf_service.dart';
import '../../services/pwa_helper.dart';
import '../../utils/url_helper.dart';
import '../../widgets/custo_tecnico_auxiliar_dialog.dart';
import '../../widgets/planilha_reembolso_widget.dart';
import 'package:uuid/uuid.dart';

const Color _emerald = Color(0xFF10B981);
const Color _emeraldDark = Color(0xFF065F46);

class Ticket {
  final String id;
  final String? chamadoId;
  final String? numeroAts;
  final String companyName;
  final String machineModel;
  final String scheduledTime;
  final String priority; // 'Alta', 'Média', 'Baixa'
  final String status; // 'Pendente', 'Em Andamento', 'Concluído'
  final String address;
  final String? defeitoRelatado;
  final String? orcamentoPdfUrl;
  final String? relatorioPdfUrl;
  final int relatorioVersao;
  final bool relatorioGerenteEnviado;
  final double custoTotalGerado;

  Ticket({
    required this.id,
    this.chamadoId,
    this.numeroAts,
    required this.companyName,
    required this.machineModel,
    required this.scheduledTime,
    required this.priority,
    required this.status,
    required this.address,
    this.defeitoRelatado,
    this.orcamentoPdfUrl,
    this.relatorioPdfUrl,
    this.relatorioVersao = 0,
    this.relatorioGerenteEnviado = false,
    this.custoTotalGerado = 0.0,
  });
}

class TecnicoDashboard extends StatefulWidget {
  final VoidCallback? onLogout;
  const TecnicoDashboard({super.key, this.onLogout});

  @override
  State<TecnicoDashboard> createState() => _TecnicoDashboardState();
}

class _TecnicoDashboardState extends State<TecnicoDashboard> {
  int _currentIndex = 0;
  bool _isOnline = true;
  String _tecnicoNomeLogado = 'Técnico';
  late final StreamSubscription<List<ConnectivityResult>> _connectivitySub;

  List<Ticket> _tickets = [];

  @override
  void initState() {
    super.initState();
    _carregarPerfilTecnicoLogado();
    ChamadosService.instance.inicializarESincronizar();
    ChamadosService.instance.realtimeTickNotifier.addListener(_onRealtimeAtualizacao);
    _carregarChamadosDoTecnico();
    _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
      final isOffline = results.contains(ConnectivityResult.none) || results.isEmpty;
      if (mounted) {
        setState(() {
          _isOnline = !isOffline;
        });
        if (!isOffline) {
          _carregarChamadosDoTecnico();
        }
      }
    });
  }

  Future<void> _carregarPerfilTecnicoLogado() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    final metaNome = user.userMetadata?['nome']?.toString().trim();
    if (metaNome != null && metaNome.isNotEmpty && mounted) {
      setState(() => _tecnicoNomeLogado = metaNome);
    }

    try {
      final row = await Supabase.instance.client
          .from('usuarios')
          .select('nome')
          .eq('id', user.id)
          .maybeSingle();
      final dbNome = row?['nome']?.toString().trim();
      if (dbNome != null && dbNome.isNotEmpty && mounted) {
        setState(() => _tecnicoNomeLogado = dbNome);
      } else if ((metaNome == null || metaNome.isEmpty) && user.email != null && mounted) {
        setState(() => _tecnicoNomeLogado = user.email!.split('@').first);
      }
    } catch (_) {
      if ((metaNome == null || metaNome.isEmpty) && user.email != null && mounted) {
        setState(() => _tecnicoNomeLogado = user.email!.split('@').first);
      }
    }
  }

  bool _chamadoPertenceAoTecnico(Chamado c, User? user) {
    if (user == null) return true;
    final uid = user.id;
    if (c.tecnicoId == uid || c.tecnico2Id == uid) return true;

    final semIds = (c.tecnicoId == null || c.tecnicoId!.isEmpty) &&
        (c.tecnico2Id == null || c.tecnico2Id!.isEmpty);
    if (!semIds) return false;

    bool nomeBate(String? nomeCampo) {
      if (nomeCampo == null || nomeCampo.trim().isEmpty) return false;
      final a = nomeCampo.trim().toLowerCase();
      final b = _tecnicoNomeLogado.trim().toLowerCase();
      if (a == b) return true;
      final pa = a.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
      final pb = b.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
      if (pa.length >= 2 && pb.length >= 2) {
        return pa.first == pb.first && pa.last == pb.last;
      }
      return false;
    }

    return nomeBate(c.tecnicoNome) || nomeBate(c.tecnico2Nome);
  }

  void _onRealtimeAtualizacao() {
    if (mounted && _isOnline) {
      _carregarChamadosDoTecnico();
    }
  }

  @override
  void dispose() {
    ChamadosService.instance.realtimeTickNotifier.removeListener(_onRealtimeAtualizacao);
    _connectivitySub.cancel();
    super.dispose();
  }

  /// Consulta enxuta (AppSec) filtrada pelo ID do técnico autenticado com cache no Hive
  Future<void> _carregarChamadosDoTecnico() async {
    final user = Supabase.instance.client.auth.currentUser;

    try {
      final connectivityResult = await Connectivity().checkConnectivity();
      final isOffline = connectivityResult.contains(ConnectivityResult.none) || connectivityResult.isEmpty;

      if (isOffline || user == null) {
        _carregarDoCacheLocal();
        return;
      }

      // AppSec: Pede estritamente as colunas necessárias para o card e filtra pelo ID
      dynamic response;
      try {
        response = await Supabase.instance.client
            .from('chamados')
            .select(Chamado.selectColumnsMinimas)
            .or('tecnico_id.eq.${user.id},tecnico2_id.eq.${user.id}')
            .order('created_at', ascending: false);
      } catch (_) {
        try {
          response = await Supabase.instance.client
              .from('chamados')
              .select(Chamado.selectColumnsMinimas)
              .or('tecnico_id.eq.${user.id},tecnico2_id.eq.${user.id}')
              .order('criado_em', ascending: false);
        } catch (_) {
          try {
            response = await Supabase.instance.client
                .from('chamados')
                .select('*')
                .or('tecnico_id.eq.${user.id},tecnico2_id.eq.${user.id}')
                .order('created_at', ascending: false);
          } catch (_) {
            try {
              response = await Supabase.instance.client
                  .from('chamados')
                  .select('*')
                  .or('tecnico_id.eq.${user.id},tecnico2_id.eq.${user.id}')
                  .order('criado_em', ascending: false);
            } catch (_) {
              // Fallback para apenas tecnico_id caso a coluna tecnico2_id não esteja disponível
              response = await Supabase.instance.client
                  .from('chamados')
                  .select('*')
                  .eq('tecnico_id', user.id)
                  .order('created_at', ascending: false);
            }
          }
        }
      }

      if (response is List && response.isNotEmpty) {
        final list = response.map((row) {
          final rawAts = row['numero_ats']?.toString() ?? '';
          final ticketId = rawAts.toUpperCase().startsWith('ATS-') ? rawAts : 'ATS-$rawAts';
          return Ticket(
            id: ticketId,
            chamadoId: row['id']?.toString(),
            numeroAts: row['numero_ats']?.toString(),
            companyName: row['razao_social']?.toString() ?? 'Cliente',
            machineModel: row['modelo_maquina']?.toString() ?? 'Equipamento',
            scheduledTime: '08:00 - 17:00',
            priority: 'Alta',
            status: _formatarStatus(row['status']?.toString()),
            address: row['endereco']?.toString() ?? 'Conforme O.S.',
            defeitoRelatado: row['defeito_relatado']?.toString(),
            orcamentoPdfUrl: (row['orcamento_pdf_url'] ?? row['pdf_url'])?.toString(),
            relatorioPdfUrl: row['relatorio_pdf_url']?.toString(),
            relatorioVersao: (row['relatorio_versao'] as num?)?.toInt() ?? 0,
            relatorioGerenteEnviado: row['relatorio_gerente_enviado'] == true,
            custoTotalGerado: (row['custo_total_gerado'] as num?)?.toDouble() ?? 0.0,
          );
        }).toList();

        // Salva imediatamente a lista no banco local Hive (Offline-First)
        await OfflineStorageService.instance.salvarChamadosTecnicoCache(
          List<Map<String, dynamic>>.from(response),
        );

        if (mounted) {
          setState(() {
            _tickets = list;
            _isOnline = true;
          });
        }
        return;
      } else {
        await OfflineStorageService.instance.salvarChamadosTecnicoCache([]);
        if (mounted) {
          setState(() {
            _tickets = [];
            _isOnline = true;
          });
        }
        return;
      }
    } catch (e, stackTrace) {
      if (kDebugMode) {
        debugPrint('[TecnicoDashboard] Erro na rede ao carregar chamados, recorrendo ao cache Hive: $e\n$stackTrace');
      }
      _carregarDoCacheLocal();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Falha na comunicação com o servidor. Exibindo dados locais offline.'),
            backgroundColor: Colors.orange,
            duration: Duration(seconds: 4),
          ),
        );
      }
    }
  }

  void _carregarDoCacheLocal() {
    final cached = OfflineStorageService.instance.obterChamadosTecnicoCache();
    if (cached.isNotEmpty) {
      final list = cached.map((row) {
        final rawAts = row['numero_ats']?.toString() ?? '';
        final ticketId = rawAts.toUpperCase().startsWith('ATS-') ? rawAts : 'ATS-$rawAts';
        return Ticket(
          id: ticketId,
          chamadoId: row['id']?.toString(),
          numeroAts: row['numero_ats']?.toString(),
          companyName: row['razao_social']?.toString() ?? 'Cliente',
          machineModel: row['modelo_maquina']?.toString() ?? 'Equipamento',
          scheduledTime: '08:00 - 17:00',
          priority: 'Alta',
          status: _formatarStatus(row['status']?.toString()),
          address: row['endereco']?.toString() ?? 'Conforme O.S.',
          defeitoRelatado: row['defeito_relatado']?.toString(),
          orcamentoPdfUrl: (row['orcamento_pdf_url'] ?? row['pdf_url'])?.toString(),
          relatorioPdfUrl: row['relatorio_pdf_url']?.toString(),
          relatorioVersao: (row['relatorio_versao'] as num?)?.toInt() ?? 0,
          relatorioGerenteEnviado: row['relatorio_gerente_enviado'] == true,
          custoTotalGerado: (row['custo_total_gerado'] as num?)?.toDouble() ?? 0.0,
        );
      }).toList();

      if (mounted) {
        setState(() {
          _tickets = list;
          _isOnline = false;
        });
      }
    } else {
      final localNotifier = ChamadosService.instance.chamadosNotifier.value;
      if (localNotifier.isNotEmpty) {
        final list = localNotifier.map((c) {
          final ticketId = c.numeroAts.toUpperCase().startsWith('ATS-') ? c.numeroAts : 'ATS-${c.numeroAts}';
          return Ticket(
            id: ticketId,
            chamadoId: c.id,
            numeroAts: c.numeroAts,
            companyName: c.razaoSocial,
            machineModel: c.modeloMaquina ?? 'Equipamento',
            scheduledTime: '08:00 - 17:00',
            priority: 'Alta',
            status: _formatarStatus(c.status),
            address: c.endereco ?? 'Conforme O.S.',
            defeitoRelatado: c.defeitoRelatado,
            orcamentoPdfUrl: c.orcamentoPdfUrl,
            relatorioPdfUrl: c.relatorioPdfUrl,
            relatorioVersao: c.relatorioVersao,
            relatorioGerenteEnviado: c.relatorioGerenteEnviado,
            custoTotalGerado: c.custoTotalGerado,
          );
        }).toList();

        if (mounted) {
          setState(() {
            _tickets = list;
          });
        }
      } else {
        if (mounted) {
          setState(() {
            _tickets = [];
          });
        }
      }
    }
  }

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
          'Deseja limpar todos os atendimentos (criados, abertos, em andamento e concluídos) para iniciar uma nova simulação do zero?',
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
      await OfflineStorageService.instance.salvarChamadosTecnicoCache([]);
      if (mounted) {
        setState(() {
          _tickets = [];
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Todos os atendimentos foram limpos. Pronto para nova simulação!'),
            backgroundColor: Color(0xFF10B981),
          ),
        );
      }
    }
  }

  String _formatarStatus(String? raw) {
    if (raw == null) return 'Pendente';
    switch (raw.toLowerCase()) {
      case 'finalizado':
        return 'Concluído';
      case 'em_atendimento':
        return 'Em Andamento';
      case 'atribuido':
      default:
        return 'Pendente';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      endDrawer: _buildNavigationDrawer(),
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        automaticallyImplyLeading: false,
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.grey.shade200),
              ),
              child: Image.asset(
                'assets/images/logo_pmach.png',
                height: 32,
                width: 32,
                fit: BoxFit.contain,
              ),
            ),
            const SizedBox(width: 10),
            const Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'ATS Serviços',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Color(0xFF0C1A30),
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                      height: 1.1,
                    ),
                  ),
                  Text(
                    'Equipamentos e Peças Ltda',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Color(0xFF64748B),
                      fontWeight: FontWeight.w500,
                      fontSize: 10,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          // Connection Status Toggle / Display
          Container(
            margin: const EdgeInsets.only(right: 4),
            child: TextButton.icon(
              onPressed: () {
                setState(() {
                  _isOnline = !_isOnline;
                });
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(_isOnline ? 'Conexão Restaurada: Modo Online' : 'Conexão Perdida: Modo Offline'),
                    backgroundColor: _isOnline ? _emerald : Colors.redAccent,
                    duration: const Duration(seconds: 2),
                  ),
                );
              },
              icon: AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _isOnline ? _emerald : Colors.redAccent,
                  boxShadow: [
                    if (_isOnline)
                      BoxShadow(
                        color: _emerald.withOpacity(0.6),
                        blurRadius: 6,
                        spreadRadius: 2,
                      ),
                  ],
                ),
              ),
              label: Text(
                _isOnline ? 'Online' : 'Offline',
                style: TextStyle(
                  color: _isOnline ? _emeraldDark : Colors.redAccent.shade700,
                  fontWeight: FontWeight.bold,
                  fontSize: 11,
                ),
              ),
              style: TextButton.styleFrom(
                backgroundColor: _isOnline ? _emerald.withOpacity(0.1) : Colors.redAccent.withOpacity(0.1),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.screen_rotation_rounded, color: Color(0xFF0A369D)),
            onPressed: () => OrientationService.instance.toggleOrientation(context),
            tooltip: 'Alternar Modo Paisagem / Retrato',
            visualDensity: VisualDensity.compact,
          ),
          IconButton(
            icon: const Icon(Icons.cleaning_services_outlined, color: Color(0xFF64748B)),
            onPressed: _confirmarLimpezaSimulacao,
            tooltip: 'Limpar Atendimentos (Simulação)',
            visualDensity: VisualDensity.compact,
          ),
          IconButton(
            icon: const Icon(Icons.logout, color: Colors.grey),
            onPressed: () => _showLogoutDialog(context),
            tooltip: 'Sair da Conta',
            visualDensity: VisualDensity.compact,
          ),
          Builder(
            builder: (ctx) => Padding(
              padding: const EdgeInsets.only(left: 4, right: 12, top: 8, bottom: 8),
              child: Tooltip(
                message: 'Abrir Menu',
                child: InkWell(
                  onTap: () => Scaffold.of(ctx).openEndDrawer(),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: const Color(0xFFEFF6FF),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: const Color(0xFF0A369D),
                        width: 2.2,
                      ),
                    ),
                    child: const Icon(
                      Icons.menu_rounded,
                      color: Color(0xFF0A369D),
                      size: 24,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1.0),
          child: Container(
            color: Colors.grey.shade200,
            height: 1.0,
          ),
        ),
      ),
      body: _buildBody(),
    );
  }

  Widget _buildNavigationDrawer() {
    final itens = [
      (icon: Icons.assignment_outlined, activeIcon: Icons.assignment, label: 'Chamados', index: 0),
      (icon: Icons.table_chart_outlined, activeIcon: Icons.table_chart, label: 'Planilhas', index: 1),
      (icon: Icons.menu_book_outlined, activeIcon: Icons.menu_book, label: 'Manuais', index: 2),
      (icon: Icons.person_outline, activeIcon: Icons.person, label: 'Perfil', index: 3),
    ];

    return Drawer(
      backgroundColor: Colors.white,
      child: SafeArea(
        child: Column(
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
              decoration: const BoxDecoration(
                color: Color(0xFF0A369D),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Image.asset(
                      'assets/images/logo_pmach.png',
                      height: 32,
                      width: 32,
                      fit: BoxFit.contain,
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'ATS Serviços',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Menu do Técnico',
                          style: TextStyle(
                            color: Color(0xFFBFDBFE),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                children: itens.map((item) {
                  final selecionado = _currentIndex == item.index;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: ListTile(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      selected: selecionado,
                      selectedTileColor: const Color(0xFFEFF6FF),
                      leading: Icon(
                        selecionado ? item.activeIcon : item.icon,
                        color: selecionado ? const Color(0xFF0A369D) : const Color(0xFF64748B),
                      ),
                      title: Text(
                        item.label,
                        style: TextStyle(
                          fontWeight: selecionado ? FontWeight.bold : FontWeight.w500,
                          color: selecionado ? const Color(0xFF0A369D) : const Color(0xFF1E293B),
                          fontSize: 14,
                        ),
                      ),
                      onTap: () {
                        Navigator.pop(context);
                        setState(() => _currentIndex = item.index);
                      },
                    ),
                  );
                }).toList(),
              ),
            ),
            const Divider(height: 1),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
              leading: const Icon(Icons.logout, color: Color(0xFFDC2626)),
              title: const Text(
                'Sair da Conta',
                style: TextStyle(
                  color: Color(0xFFDC2626),
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
              onTap: () {
                Navigator.pop(context);
                _showLogoutDialog(context);
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    switch (_currentIndex) {
      case 0:
        return _buildChamadosPage();
      case 1:
        return _buildPlanilhasPage();
      case 2:
        return _buildManuaisPage();
      case 3:
        return _buildPerfilPage();
      default:
        return _buildChamadosPage();
    }
  }

  Widget _buildPlanilhasPage() {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) {
      return const Center(
        child: Text('Faça login para acessar suas planilhas de reembolso.'),
      );
    }
    return PlanilhaReembolsoWidget(
      tecnicoId: user.id,
      tecnicoNome: _tecnicoNomeLogado,
      isGerente: false,
    );
  }

  // PAGE 1: CHAMADOS (TICKETS LIST)
  Widget _buildChamadosPage() {
    return RefreshIndicator(
      onRefresh: _carregarChamadosDoTecnico,
      color: const Color(0xFF0A369D),
      child: ValueListenableBuilder<List<Chamado>>(
        valueListenable: ChamadosService.instance.chamadosNotifier,
        builder: (context, chamados, _) {
          final user = Supabase.instance.client.auth.currentUser;
          // Converte os chamados atribuídos a este técnico em tickets
          final chamadosAtribuidos = chamados
              .where((c) =>
                  _chamadoPertenceAoTecnico(c, user) &&
                  (c.status == ChamadoStatus.atribuido ||
                      c.status == ChamadoStatus.emAtendimento ||
                      c.status == ChamadoStatus.finalizado))
              .map((c) => Ticket(
                    id: c.numeroAts.toUpperCase().startsWith('ATS-') ? c.numeroAts : 'ATS-${c.numeroAts}',
                    chamadoId: c.id,
                    numeroAts: c.numeroAts,
                    companyName: c.razaoSocial,
                    machineModel: '${c.fabricante ?? "Pmach"} ${c.modeloMaquina ?? ""}',
                    scheduledTime: 'Prioritário',
                    priority: 'Alta',
                    status: c.status == ChamadoStatus.finalizado
                        ? 'Concluído'
                        : (c.status == ChamadoStatus.emAtendimento ? 'Em Andamento' : 'Pendente'),
                    address: c.endereco ?? 'Joinville / Região',
                    defeitoRelatado: c.defeitoRelatado,
                    orcamentoPdfUrl: c.orcamentoPdfUrl,
                    relatorioPdfUrl: c.relatorioPdfUrl,
                    relatorioVersao: c.relatorioVersao,
                    relatorioGerenteEnviado: c.relatorioGerenteEnviado,
                    custoTotalGerado: c.custoTotalGerado,
                  ))
              .toList();

          // Evita duplicatas pelo ID, priorizando dados mais recentes em chamadosAtribuidos quando presentes
          final ticketIds = <String>{};
          final allTickets = <Ticket>[];

          for (var t in chamadosAtribuidos) {
            if (ticketIds.add(t.id)) allTickets.add(t);
          }
          for (var t in _tickets) {
            if (ticketIds.add(t.id)) allTickets.add(t);
          }

          return ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 16),
            children: [
              // Welcome technician message card
              Container(
                padding: const EdgeInsets.all(20),
                margin: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF0A369D), Color(0xFF1E5BB8)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFF0A369D).withOpacity(0.3),
                      blurRadius: 12,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Olá, $_tecnicoNomeLogado!',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Você possui ${allTickets.length} chamados agendados para hoje.',
                            style: const TextStyle(
                              color: Color(0xFFE2E8F0),
                              fontSize: 13,
                              height: 1.4,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withOpacity(0.2),
                      ),
                      child: const Icon(
                        Icons.construction,
                        color: Colors.white,
                        size: 28,
                      ),
                    ),
                  ],
                ),
              ),

              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 8.0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Chamados de Hoje',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF0C1A30),
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: () => _abrirModalChamadoEmLocal(context),
                      icon: const Icon(Icons.add_location_alt_outlined, size: 16),
                      label: const Text('Novo Chamado em Local'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0A369D),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                  ],
                ),
              ),

              // Banner de Instalação PWA (somente quando acessado pelo navegador, fora do app instalado)
              if (kIsWeb && !isRunningStandalone())
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFF0A369D), Color(0xFF1E3A8A)],
                    ),
                    borderRadius: BorderRadius.circular(8),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF0A369D).withOpacity(0.2),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.install_mobile, color: Colors.white, size: 20),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Instalar Pmach ATS',
                              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                            ),
                            Text(
                              'Adicione à tela inicial para tela cheia e offline',
                              style: TextStyle(color: Color(0xFFBFDBFE), fontSize: 10),
                            ),
                          ],
                        ),
                      ),
                      ElevatedButton(
                        onPressed: () {
                          final disparouPrompt = promptPwaInstallation();
                          if (!disparouPrompt) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'No menu do navegador (⋮), toque em "Instalar aplicativo" ou "Adicionar à tela inicial".',
                                ),
                                duration: Duration(seconds: 3),
                                behavior: SnackBarBehavior.floating,
                              ),
                            );
                          }
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: const Color(0xFF0A369D),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          textStyle: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11),
                        ),
                        child: const Text('Instalar'),
                      ),
                    ],
                  ),
                ),

              // Banner informativo se estiver operando em modo Offline no chão de fábrica
              if (!_isOnline)
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF3C7),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFFFDE68A)),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.wifi_off, size: 18, color: Color(0xFFD97706)),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Modo Offline: Dados locais salvos no dispositivo (Hive) disponíveis para acesso no chão de fábrica.',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Color(0xFF92400E)),
                        ),
                      ),
                    ],
                  ),
                ),

              if (allTickets.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 48, horizontal: 16),
                  child: Center(
                    child: Text(
                      'Nenhum chamado atribuído no momento.',
                      style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
                    ),
                  ),
                )
              else
                ...allTickets.map(
                  (ticket) => Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: _buildTicketCard(ticket),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _abrirAtendimento(
    Ticket ticket, {
    bool isRevisao = false,
    bool isEnvioGerente = false,
    int initialTabIndex = 1,
  }) async {
    Chamado? chamado;
    if (ticket.chamadoId != null && ticket.chamadoId!.isNotEmpty) {
      chamado = ChamadosService.instance.obterChamadoPorId(ticket.chamadoId!);
    }
    if (chamado == null && ticket.numeroAts != null && ticket.numeroAts!.isNotEmpty) {
      chamado = ChamadosService.instance.obterChamadoPorNumeroAts(ticket.numeroAts!);
    }

    final res = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (context) => AtendimentoScreen(
          ticket: ticket,
          chamado: chamado,
          isRevisao: isRevisao,
          isEnvioGerente: isEnvioGerente,
          initialTabIndex: initialTabIndex,
        ),
      ),
    );
    if (res == true && mounted) {
      final atualizado = (ticket.chamadoId != null && ticket.chamadoId!.isNotEmpty
              ? ChamadosService.instance.obterChamadoPorId(ticket.chamadoId!)
              : null) ??
          (ticket.numeroAts != null && ticket.numeroAts!.isNotEmpty
              ? ChamadosService.instance.obterChamadoPorNumeroAts(ticket.numeroAts!)
              : null);
      setState(() {
        final idx = _tickets.indexWhere((t) => t.id == ticket.id);
        if (idx != -1) {
          final old = _tickets[idx];
          _tickets[idx] = Ticket(
            id: old.id,
            chamadoId: old.chamadoId,
            numeroAts: old.numeroAts,
            companyName: old.companyName,
            machineModel: old.machineModel,
            scheduledTime: old.scheduledTime,
            priority: old.priority,
            status: 'Concluído',
            address: old.address,
            defeitoRelatado: atualizado?.defeitoRelatado ?? old.defeitoRelatado,
            orcamentoPdfUrl: atualizado?.orcamentoPdfUrl ?? old.orcamentoPdfUrl,
            relatorioPdfUrl: atualizado?.relatorioPdfUrl ?? old.relatorioPdfUrl,
            relatorioVersao: atualizado?.relatorioVersao ?? old.relatorioVersao,
            relatorioGerenteEnviado: atualizado?.relatorioGerenteEnviado ?? old.relatorioGerenteEnviado,
            custoTotalGerado: atualizado?.custoTotalGerado ?? old.custoTotalGerado,
          );
        }
      });
      await _carregarChamadosDoTecnico();
      await ChamadosService.instance.recarregarChamados();
    }
  }

  Future<void> _confirmarRefazerRelatorio(Ticket ticket) async {
    final chamado = (ticket.chamadoId != null && ticket.chamadoId!.isNotEmpty
            ? ChamadosService.instance.obterChamadoPorId(ticket.chamadoId!)
            : null) ??
        (ticket.numeroAts != null && ticket.numeroAts!.isNotEmpty
            ? ChamadosService.instance.obterChamadoPorNumeroAts(ticket.numeroAts!)
            : null);
    final versaoAtual = ticket.relatorioVersao > 0
        ? ticket.relatorioVersao
        : ((chamado?.relatorioVersao ?? 0) > 0 ? chamado!.relatorioVersao : 1);
    final proximaVersao = versaoAtual + 1;

    final confirmar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: Row(
          children: [
            const Icon(Icons.edit_note_rounded, color: Color(0xFFD97706), size: 26),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Refazer Relatório (v$proximaVersao)?',
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: Text(
          'Você poderá ajustar as informações do relatório técnico e gerar a revisão v$proximaVersao.\n\n'
          'A assinatura do cliente já coletada é mantida automaticamente (você só precisa assinar novamente se desejar alterá-la). Ao concluir, a versão Finalizado v$proximaVersao substituirá a versão anterior (Finalizado v$versaoAtual).',
          style: const TextStyle(fontSize: 13, height: 1.4, color: Color(0xFF334155)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.edit_note_rounded, size: 18),
            label: const Text('Refazer Relatório'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFD97706),
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );

    if (confirmar == true && mounted) {
      await _abrirAtendimento(ticket, isRevisao: true);
    }
  }

  Future<void> _abrirRelatorioGerente(Ticket ticket) async {
    await _abrirAtendimento(
      ticket,
      isEnvioGerente: true,
      initialTabIndex: 1,
    );
  }

  Widget _buildTicketCard(Ticket ticket) {
    Color priorityColor;
    switch (ticket.priority) {
      case 'Alta':
        priorityColor = Colors.redAccent;
        break;
      case 'Média':
        priorityColor = Colors.orangeAccent;
        break;
      case 'Baixa':
        priorityColor = Colors.blueAccent;
        break;
      default:
        priorityColor = Colors.grey;
    }

    Color statusColor;
    switch (ticket.status) {
      case 'Pendente':
        statusColor = Colors.grey.shade600;
        break;
      case 'Em Andamento':
        statusColor = const Color(0xFF0A369D);
        break;
      case 'Concluído':
        statusColor = _emerald;
        break;
      default:
        statusColor = Colors.grey;
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.shade200),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.02),
            blurRadius: 8,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => ticket.status == 'Concluído'
                ? _abrirPdfRelatorioFinal(ticket)
                : _abrirAtendimento(ticket),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Left priority color bar strip
                  Container(
                    width: 6,
                    decoration: BoxDecoration(
                      color: priorityColor,
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(16),
                        bottomLeft: Radius.circular(16),
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),

                  // Content body of the card
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16.0, horizontal: 8.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Header row: ID and Priority
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                ticket.id,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.grey.shade500,
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: priorityColor.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  ticket.priority,
                                  style: TextStyle(
                                    color: priorityColor,
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),

                          // Client details
                          Text(
                            ticket.companyName,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF0C1A30),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            ticket.machineModel,
                            style: TextStyle(
                              fontSize: 13,
                              color: Colors.grey.shade600,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          if (ticket.defeitoRelatado != null) ...[
                            const SizedBox(height: 6),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF8FAFC),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: Colors.grey.shade200),
                              ),
                              child: Text(
                                'Defeito: ${ticket.defeitoRelatado}',
                                style: const TextStyle(fontSize: 12, color: Color(0xFF334155)),
                              ),
                            ),
                          ],
                          const Divider(height: 20, thickness: 0.5),

                          // Technical meta details: Hour and Location
                          Row(
                            children: [
                              Icon(Icons.access_time_filled, size: 14, color: Colors.grey.shade400),
                              const SizedBox(width: 6),
                              Text(
                                ticket.scheduledTime,
                                style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: Row(
                                  children: [
                                    Icon(Icons.location_on, size: 14, color: Colors.grey.shade400),
                                    const SizedBox(width: 4),
                                    Expanded(
                                      child: Text(
                                        ticket.address,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: Colors.grey.shade600,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),

                          // Footer actions
                          Builder(
                            builder: (context) {
                              final versao = ticket.relatorioVersao > 0 ? ticket.relatorioVersao : 1;
                              return Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  // Status Badge
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: statusColor.withOpacity(0.1),
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          width: 6,
                                          height: 6,
                                          decoration: BoxDecoration(shape: BoxShape.circle, color: statusColor),
                                        ),
                                        const SizedBox(width: 6),
                                        Text(
                                          ticket.status,
                                          style: TextStyle(
                                            color: statusColor,
                                            fontSize: 11,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),

                                  // Action Buttons (responsivo em Wrap)
                                  Expanded(
                                    child: Wrap(
                                      spacing: 8,
                                      runSpacing: 8,
                                      alignment: WrapAlignment.end,
                                      crossAxisAlignment: WrapCrossAlignment.center,
                                      children: [
                                        OutlinedButton.icon(
                                          onPressed: () => _abrirAtendimento(
                                            ticket,
                                            isRevisao: ticket.status == 'Concluído',
                                            initialTabIndex: 0,
                                          ),
                                          icon: const Icon(Icons.menu_book_rounded, size: 15),
                                          label: Text(ticket.status == 'Concluído' ? 'Ver Documentação' : 'Documentar'),
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor: const Color(0xFF4338CA),
                                            backgroundColor: const Color(0xFFEEF2FF),
                                            side: const BorderSide(color: Color(0xFFC7D2FE)),
                                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                            textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                                          ),
                                        ),
                                        if (ticket.defeitoRelatado != null || ticket.orcamentoPdfUrl != null)
                                          OutlinedButton.icon(
                                            onPressed: () => _abrirPdfOrcamento(ticket),
                                            icon: const Icon(Icons.picture_as_pdf, size: 14),
                                            label: const Text('Orçamento'),
                                            style: OutlinedButton.styleFrom(
                                              foregroundColor: const Color(0xFF0A369D),
                                              side: const BorderSide(color: Color(0xFFBFDBFE)),
                                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                              textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                                            ),
                                          ),
                                        if (ticket.status != 'Concluído')
                                          ElevatedButton.icon(
                                            onPressed: () => _abrirAtendimento(ticket),
                                            icon: const Icon(Icons.handyman_outlined, size: 16),
                                            label: const Text('RELATÓRIO'),
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor: const Color(0xFF0A369D),
                                              foregroundColor: Colors.white,
                                              elevation: 0,
                                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                            ),
                                          )
                                        else ...[
                                          OutlinedButton.icon(
                                            onPressed: () => _abrirPdfRelatorioFinal(ticket),
                                            icon: const Icon(Icons.picture_as_pdf_rounded, size: 15),
                                            label: Text('Finalizado v$versao'),
                                            style: OutlinedButton.styleFrom(
                                              foregroundColor: ticket.relatorioGerenteEnviado
                                                  ? _emeraldDark
                                                  : const Color(0xFFC2410C),
                                              backgroundColor: ticket.relatorioGerenteEnviado
                                                  ? const Color(0xFFF0FDF4)
                                                  : const Color(0xFFFFF7ED),
                                              side: BorderSide(
                                                color: ticket.relatorioGerenteEnviado
                                                    ? const Color(0xFF86EFAC)
                                                    : const Color(0xFFFDBA74),
                                              ),
                                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                              textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                                            ),
                                          ),
                                          OutlinedButton.icon(
                                            onPressed: () => _confirmarRefazerRelatorio(ticket),
                                            icon: const Icon(Icons.edit_note_rounded, size: 16),
                                            label: const Text('Refazer Relatório'),
                                            style: OutlinedButton.styleFrom(
                                              foregroundColor: const Color(0xFFD97706),
                                              backgroundColor: const Color(0xFFFFFBEB),
                                              side: const BorderSide(color: Color(0xFFFCD34D)),
                                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                              textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                                            ),
                                          ),
                                          if (ticket.relatorioGerenteEnviado)
                                            OutlinedButton.icon(
                                              onPressed: () => _abrirRelatorioGerente(ticket),
                                              icon: const Icon(Icons.check_circle_outline, size: 15),
                                              label: const Text('Relatório p/ Gerente ✓'),
                                              style: OutlinedButton.styleFrom(
                                                foregroundColor: const Color(0xFF059669),
                                                backgroundColor: const Color(0xFFECFDF5),
                                                side: const BorderSide(color: Color(0xFF6EE7B7)),
                                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                                textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                                              ),
                                            )
                                          else
                                            ElevatedButton.icon(
                                              onPressed: () => _abrirRelatorioGerente(ticket),
                                              icon: const Icon(Icons.calculate_outlined, size: 15),
                                              label: const Text('Relatório p/ Gerente'),
                                              style: ElevatedButton.styleFrom(
                                                backgroundColor: const Color(0xFFEA580C),
                                                foregroundColor: Colors.white,
                                                elevation: 0,
                                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                                textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                                              ),
                                            ),
                                          OutlinedButton.icon(
                                            onPressed: () async {
                                              final uid = Supabase.instance.client.auth.currentUser?.id ?? '';
                                              if (uid.isEmpty) return;
                                              final cObj = ChamadosService.instance.chamadosNotifier.value
                                                  .where((c) => c.id == (ticket.chamadoId ?? ticket.id))
                                                  .firstOrNull;
                                              if (cObj == null) return;
                                              await showDialog<bool>(
                                                context: context,
                                                barrierDismissible: false,
                                                builder: (_) => CustoTecnicoAuxiliarDialog(
                                                  chamado: cObj,
                                                  tecnicoId: uid,
                                                  tecnicoNome: _tecnicoNomeLogado,
                                                ),
                                              );
                                            },
                                            icon: const Icon(Icons.receipt_long_outlined, size: 15),
                                            label: const Text('Meus Gastos (Equipe)'),
                                            style: OutlinedButton.styleFrom(
                                              foregroundColor: const Color(0xFF0A369D),
                                              backgroundColor: const Color(0xFFEFF6FF),
                                              side: const BorderSide(color: Color(0xFF93C5FD)),
                                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                              textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // PAGE 2: MANUAIS (SERVICE MANUALS)
  Widget _buildManuaisPage() {
    final List<Map<String, String>> manuals = [];

    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Manuais de Serviço',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Color(0xFF0C1A30)),
          ),
          const SizedBox(height: 4),
          Text(
            'Acesse documentações técnicas e esquemas.',
            style: TextStyle(color: Colors.grey.shade600, fontSize: 13),
          ),
          const SizedBox(height: 16),
          // Search Field
          TextField(
            decoration: InputDecoration(
              hintText: "Buscar manuais ou esquemas...",
              prefixIcon: const Icon(Icons.search, color: Colors.grey),
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: Colors.grey.shade200),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: Colors.grey.shade100),
              ),
            ),
          ),
          const SizedBox(height: 24),
          // Lista de Manuais com Empty State Limpo (Sem dados mockados)
          Expanded(
            child: manuals.isEmpty
                ? Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(horizontal: 28.0, vertical: 12.0),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(22),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF1F5F9),
                              shape: BoxShape.circle,
                              border: Border.all(color: const Color(0xFFE2E8F0)),
                            ),
                            child: const Icon(
                              Icons.menu_book_outlined,
                              size: 48,
                              color: Color(0xFF94A3B8),
                            ),
                          ),
                          const SizedBox(height: 16),
                          const Text(
                            'Nenhum manual cadastrado',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF1E293B),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Documentos técnicos, diagramas e manuais de fabricantes serão disponibilizados aqui de acordo com as máquinas atribuídas aos seus atendimentos.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              color: Colors.grey.shade600,
                              height: 1.4,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    itemCount: manuals.length,
                    itemBuilder: (context, index) {
                      final manual = manuals[index];
                      return Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.grey.shade200),
                        ),
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          leading: Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Colors.red.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(Icons.picture_as_pdf, color: Colors.redAccent),
                          ),
                          title: Text(
                            manual["title"]!,
                            style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF0C1A30)),
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const SizedBox(height: 4),
                              Text(manual["desc"]!, style: const TextStyle(fontSize: 12)),
                              const SizedBox(height: 2),
                              Text(manual["size"]!, style: TextStyle(fontSize: 11, color: Colors.grey.shade500, fontWeight: FontWeight.w600)),
                            ],
                          ),
                          trailing: const Icon(Icons.download_for_offline, color: Color(0xFF0A369D)),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  // PAGE 3: PERFIL (PROFILE & SETTINGS)
  Widget _buildPerfilPage() {
    final user = Supabase.instance.client.auth.currentUser;
    final email = user?.email ?? "Não conectado";
    final nome = _tecnicoNomeLogado != 'Técnico'
        ? _tecnicoNomeLogado
        : (user?.userMetadata?['nome']?.toString() ??
            (user?.email != null ? user!.email!.split('@').first : 'Técnico Operacional'));

    // Estatísticas reais calculadas a partir da lista real de atendimentos
    final totalChamados = _tickets.length;
    final chamadosConcluidos = _tickets.where((t) => t.status == 'Concluído').length;
    final taxaConclusaoStr = totalChamados > 0
        ? '${((chamadosConcluidos / totalChamados) * 100).toStringAsFixed(0)}%'
        : '0%';

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24.0),
      child: Column(
        children: [
          // Profile Pic Avatar Glow
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.white,
              border: Border.all(color: const Color(0xFF0A369D), width: 2),
            ),
            child: const CircleAvatar(
              radius: 48,
              backgroundColor: Color(0xFFEFF6FF),
              child: Icon(Icons.engineering, size: 52, color: Color(0xFF0A369D)),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            nome,
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Color(0xFF0C1A30)),
          ),
          const SizedBox(height: 4),
          Text(
            email,
            style: TextStyle(color: Colors.grey.shade600, fontSize: 14),
          ),
          const SizedBox(height: 24),

          // Painel de Estatísticas Reais da Simulação / Atendimento
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.grey.shade200),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                Column(
                  children: [
                    const Text('Chamados do Mês', style: TextStyle(fontSize: 11, color: Colors.grey)),
                    const SizedBox(height: 4),
                    Text(
                      '$totalChamados',
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Color(0xFF0A369D)),
                    ),
                  ],
                ),
                const SizedBox(
                  height: 32,
                  child: VerticalDivider(width: 20, thickness: 1),
                ),
                Column(
                  children: [
                    const Text('Taxa Conclusão', style: TextStyle(fontSize: 11, color: Colors.grey)),
                    const SizedBox(height: 4),
                    Text(
                      taxaConclusaoStr,
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: _emerald),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),

          // Actions List
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.grey.shade200),
            ),
            child: Column(
              children: [
                _buildProfileItem(
                  Icons.settings_outlined,
                  'Configurações de Sincronização',
                  onTap: () {
                    showDialog(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Status de Sincronização'),
                        content: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  _isOnline ? Icons.cloud_done : Icons.cloud_off,
                                  color: _isOnline ? _emerald : Colors.redAccent,
                                ),
                                const SizedBox(width: 8),
                                Text(_isOnline ? 'Online (Supabase Conectado)' : 'Modo Offline (Hive Ativo)'),
                              ],
                            ),
                            const SizedBox(height: 12),
                            const Text(
                              'Todos os atendimentos, relatórios e documentações preenchidos offline são armazenados localmente e sincronizados de forma atômica.',
                              style: TextStyle(fontSize: 13, color: Colors.black87),
                            ),
                          ],
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('OK'),
                          ),
                        ],
                      ),
                    );
                  },
                ),
                const Divider(height: 1, thickness: 0.5),
                _buildProfileItem(
                  Icons.storage_outlined,
                  'Banco de Dados Local (Cache)',
                  onTap: _confirmarLimpezaSimulacao,
                ),
                const Divider(height: 1, thickness: 0.5),
                _buildProfileItem(
                  Icons.help_outline,
                  'Suporte Técnico e Ajuda',
                  onTap: () {
                    showDialog(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Suporte Técnico ATS'),
                        content: const Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Pmach Equipamentos e Peças Ltda',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            SizedBox(height: 8),
                            Text('Central de Atendimento: (47) 3456-7890'),
                            SizedBox(height: 4),
                            Text('Plantão Técnico: suporte@pmach.com.br'),
                          ],
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('Fechar'),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 32),

          // Alterar senha própria
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () => _abrirModalAlterarPropriaSenha(context),
              icon: const Icon(Icons.lock_reset_rounded),
              label: const Text('Alterar Minha Senha'),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFF0A369D),
                side: const BorderSide(color: Color(0xFF93C5FD)),
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
          const SizedBox(height: 12),

          // Sign out button
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: () => _showLogoutDialog(context),
              icon: const Icon(Icons.logout),
              label: const Text('Sair da Conta'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent.shade100.withOpacity(0.1),
                foregroundColor: Colors.redAccent,
                elevation: 0,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: const BorderSide(color: Colors.redAccent, width: 0.5),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _abrirModalAlterarPropriaSenha(BuildContext context) async {
    final formKey = GlobalKey<FormState>();
    final novaSenhaCtrl = TextEditingController();
    final confirmarCtrl = TextEditingController();
    bool obscure1 = true;
    bool obscure2 = true;
    bool salvando = false;
    final emailAtual = Supabase.instance.client.auth.currentUser?.email ?? '';

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: const Row(
            children: [
              Icon(Icons.lock_reset_rounded, color: Color(0xFF0A369D)),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Alterar Minha Senha',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          content: Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (emailAtual.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      'Conta: $emailAtual',
                      style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                    ),
                  ),
                TextFormField(
                  controller: novaSenhaCtrl,
                  obscureText: obscure1,
                  decoration: InputDecoration(
                    labelText: 'Nova Senha (mín. 10 caracteres)',
                    prefixIcon: const Icon(Icons.lock_outline),
                    suffixIcon: IconButton(
                      icon: Icon(obscure1 ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                      onPressed: () => setModalState(() => obscure1 = !obscure1),
                    ),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                    isDense: true,
                  ),
                  validator: (v) {
                    if (v == null || v.trim().length < 10) {
                      return 'A senha deve ter pelo menos 10 caracteres';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: confirmarCtrl,
                  obscureText: obscure2,
                  decoration: InputDecoration(
                    labelText: 'Confirmar Nova Senha',
                    prefixIcon: const Icon(Icons.lock_outline),
                    suffixIcon: IconButton(
                      icon: Icon(obscure2 ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                      onPressed: () => setModalState(() => obscure2 = !obscure2),
                    ),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                    isDense: true,
                  ),
                  validator: (v) {
                    if ((v ?? '').trim() != novaSenhaCtrl.text.trim()) {
                      return 'As senhas não coincidem';
                    }
                    return null;
                  },
                ),
                if (emailAtual.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  TextButton.icon(
                    onPressed: salvando
                        ? null
                        : () async {
                            setModalState(() => salvando = true);
                            try {
                              await Supabase.instance.client.auth.resetPasswordForEmail(
                                emailAtual,
                                redirectTo: kAppBaseUrl,
                              );
                            } catch (_) {}
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ScaffoldMessenger.of(this.context).showSnackBar(
                                SnackBar(
                                  content: Text('Link de redefinição enviado para $emailAtual.'),
                                  backgroundColor: const Color(0xFF0A369D),
                                ),
                              );
                            }
                          },
                    icon: const Icon(Icons.email_outlined, size: 16),
                    label: const Text('Prefiro receber link no meu e-mail'),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: salvando ? null : () => Navigator.pop(ctx),
              child: const Text('Cancelar'),
            ),
            ElevatedButton(
              onPressed: salvando
                  ? null
                  : () async {
                      if (!formKey.currentState!.validate()) return;
                      setModalState(() => salvando = true);
                      try {
                        await Supabase.instance.client.auth.updateUser(
                          UserAttributes(password: novaSenhaCtrl.text.trim()),
                        );
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          ScaffoldMessenger.of(this.context).showSnackBar(
                            const SnackBar(
                              content: Text('Sua senha foi atualizada com sucesso!'),
                              backgroundColor: Color(0xFF10B981),
                            ),
                          );
                        }
                      } catch (e) {
                        setModalState(() => salvando = false);
                        if (mounted) {
                          ScaffoldMessenger.of(this.context).showSnackBar(
                            SnackBar(
                              content: Text('Não foi possível alterar a senha. Tente novamente.'),
                              backgroundColor: Colors.redAccent,
                            ),
                          );
                        }
                      }
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF0A369D),
                foregroundColor: Colors.white,
              ),
              child: Text(salvando ? 'Salvando...' : 'Salvar Nova Senha'),
            ),
          ],
        ),
      ),
    );
    novaSenhaCtrl.dispose();
    confirmarCtrl.dispose();
  }

  void _showLogoutDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sair'),
        content: const Text('Deseja realmente sair da sua conta?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(context);
              if (widget.onLogout != null) {
                widget.onLogout!();
              }
              await Supabase.instance.client.auth.signOut();
            },
            child: const Text(
              'Sair',
              style: TextStyle(color: Colors.redAccent),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProfileItem(IconData icon, String title, {VoidCallback? onTap}) {
    return ListTile(
      leading: Icon(icon, color: Colors.grey.shade600),
      title: Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
      trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: Colors.grey),
      onTap: onTap,
    );
  }

  Future<void> _abrirPdfOrcamento(Ticket ticket) async {
    final chamadoMemoria = ChamadosService.instance.obterChamadoPorId(ticket.chamadoId ?? '') ??
        ChamadosService.instance.obterChamadoPorNumeroAts(ticket.numeroAts ?? '');

    final pdfUrl = (ticket.orcamentoPdfUrl != null && ticket.orcamentoPdfUrl!.trim().isNotEmpty)
        ? ticket.orcamentoPdfUrl!.trim()
        : chamadoMemoria?.orcamentoPdfUrl?.trim();

    if (pdfUrl != null && pdfUrl.startsWith('http') && !pdfUrl.contains('storage.local')) {
      try {
        final uri = Uri.parse(pdfUrl);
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
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[TecnicoDashboard] Erro ao abrir URL do orçamento, tentando fallback: $e');
        }
      }
    }

    Uint8List? pdfBytes;
    if (pdfUrl != null && pdfUrl.contains('/orcamentos/')) {
      try {
        final path = pdfUrl.split('/orcamentos/').last.split('?').first;
        final downloaded = await Supabase.instance.client.storage.from('orcamentos').download(path);
        if (downloaded.isNotEmpty) {
          pdfBytes = downloaded;
        }
      } catch (_) {}
    }

    final chamado = chamadoMemoria ??
        Chamado(
          id: ticket.chamadoId ?? ticket.id,
          numeroAts: ticket.numeroAts ?? ticket.id.replaceAll('ATS-', ''),
          razaoSocial: ticket.companyName,
          modeloMaquina: ticket.machineModel,
          defeitoRelatado: ticket.defeitoRelatado,
          endereco: ticket.address,
          tokenUrl: const Uuid().v4(),
          status: ticket.status == 'Concluído' ? ChamadoStatus.finalizado : ChamadoStatus.atribuido,
          termosAceitos: true,
          responsavelAceiteNome: 'Cliente Aprovador',
          responsavelAceiteCargo: 'Responsável',
          aceiteData: DateTime.now(),
        );

    pdfBytes ??= await OrcamentoPdfService.generatePdf(
      chamado: chamado,
      signatureBytes: await _obterAssinaturaBytes(chamado.assinaturaUrl),
      responsavelNome: chamado.responsavelAceiteNome ?? 'Cliente',
      responsavelCargo: chamado.responsavelAceiteCargo ?? 'Responsável',
    );

    await Printing.layoutPdf(
      onLayout: (_) => pdfBytes!,
      name: 'Orcamento_${ticket.id}.pdf',
    );
  }

  Future<void> _abrirPdfRelatorioFinal(Ticket ticket) async {
    try {
      final chamadoMemoria = ChamadosService.instance.obterChamadoPorId(ticket.chamadoId ?? '') ??
          ChamadosService.instance.obterChamadoPorNumeroAts(ticket.numeroAts ?? '');

      final versao = ticket.relatorioVersao > 0
          ? ticket.relatorioVersao
          : ((chamadoMemoria?.relatorioVersao ?? 0) > 0 ? chamadoMemoria!.relatorioVersao : 1);

      final relatorioUrl = (ticket.relatorioPdfUrl != null && ticket.relatorioPdfUrl!.trim().isNotEmpty)
          ? ticket.relatorioPdfUrl!.trim()
          : chamadoMemoria?.relatorioPdfUrl?.trim();

      if (relatorioUrl != null &&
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
        } catch (e) {
          if (kDebugMode) {
            debugPrint('[TecnicoDashboard] Erro ao abrir URL do relatório final, tentando fallback: $e');
          }
        }
      }

      Uint8List? pdfBytes;
      if (relatorioUrl != null && relatorioUrl.contains('/orcamentos/')) {
        try {
          final path = relatorioUrl.split('/orcamentos/').last.split('?').first;
          final downloaded = await Supabase.instance.client.storage.from('orcamentos').download(path);
          if (downloaded.isNotEmpty) {
            pdfBytes = downloaded;
          }
        } catch (_) {}
      }

      if (pdfBytes == null) {
        final chamado = chamadoMemoria ??
            Chamado(
              id: ticket.chamadoId ?? ticket.id,
              numeroAts: ticket.numeroAts ?? ticket.id.replaceAll('ATS-', ''),
              razaoSocial: ticket.companyName,
              modeloMaquina: ticket.machineModel,
              defeitoRelatado: ticket.defeitoRelatado,
              endereco: ticket.address,
              tokenUrl: const Uuid().v4(),
              status: ChamadoStatus.finalizado,
              relatorioVersao: versao,
            );

        List<DiaTrabalho> dias = chamado.diasTrabalho;
        if (dias.isEmpty && chamado.id.isNotEmpty) {
          try {
            final diasRes = await Supabase.instance.client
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
        if (chamado.id.isNotEmpty && !chamado.id.startsWith('c-')) {
          try {
            final logRes = await Supabase.instance.client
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
              : 'Atendimento técnico concluído.',
          assinaturaBytes: await _obterAssinaturaBytes(chamado.assinaturaUrl),
          responsavelNome: chamado.responsavelAceiteNome ?? 'Cliente Responsável',
          videoUrl: chamado.videoUrl,
          versao: versao,
          custosGerente: custosParaPdf,
        );
      }

      await Printing.layoutPdf(
        onLayout: (_) => pdfBytes!,
        name: 'Relatorio_${ticket.id}_v$versao.pdf',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Não foi possível abrir o relatório finalizado. Tente novamente.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  Future<Uint8List> _obterAssinaturaBytes(String? assinaturaUrl) async {
    if (assinaturaUrl != null && assinaturaUrl.isNotEmpty && !assinaturaUrl.contains('storage.local')) {
      try {
        String path = assinaturaUrl;
        if (path.contains('/orcamentos/')) {
          path = path.split('/orcamentos/').last.split('?').first;
        }
        final downloaded = await Supabase.instance.client.storage.from('orcamentos').download(path);
        if (downloaded.isNotEmpty) return downloaded;
      } catch (_) {}
    }
    return Uint8List.fromList([
      137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1,
      0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137, 0, 0, 0, 11, 73, 68, 65, 84,
      120, 1, 99, 96, 0, 0, 0, 2, 0, 1, 244, 113, 100, 166, 0, 0, 0, 0, 73, 69,
      78, 68, 174, 66, 96, 130
    ]);
  }

  Future<void> _abrirModalChamadoEmLocal(BuildContext context) async {
    final formKey = GlobalKey<FormState>();
    final razaoCtrl = TextEditingController();
    final contatoCtrl = TextEditingController();
    final telefoneCtrl = TextEditingController();
    final emailCtrl = TextEditingController();
    final cidadeCtrl = TextEditingController();
    final enderecoCtrl = TextEditingController();
    final fabricanteCtrl = TextEditingController();
    final modeloCtrl = TextEditingController();
    final serieCtrl = TextEditingController();
    final defeitoCtrl = TextEditingController();
    String tipoAtendimento = 'MANUTENÇÃO';
    bool salvando = false;

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              title: const Row(
                children: [
                  Icon(Icons.add_location_alt_outlined, color: Color(0xFF0A369D)),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Novo Chamado em Local',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: 480,
                child: Form(
                  key: formKey,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFFEFF6FF),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: const Color(0xFFBFDBFE)),
                          ),
                          child: const Text(
                            'O chamado será aberto diretamente em atendimento para você e aparecerá imediatamente no painel do Gerente.',
                            style: TextStyle(fontSize: 11, color: Color(0xFF1E3A8A)),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: razaoCtrl,
                          autofocus: true,
                          decoration: const InputDecoration(
                            labelText: 'Cliente / Razão Social *',
                            hintText: 'Ex: Metalúrgica Haas',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          validator: (v) =>
                              (v == null || v.trim().isEmpty) ? 'Informe o nome do cliente' : null,
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                controller: contatoCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Contato no Local',
                                  border: OutlineInputBorder(),
                                  isDense: true,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextFormField(
                                controller: telefoneCtrl,
                                keyboardType: TextInputType.phone,
                                decoration: const InputDecoration(
                                  labelText: 'Telefone / WhatsApp',
                                  border: OutlineInputBorder(),
                                  isDense: true,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        TextFormField(
                          controller: emailCtrl,
                          keyboardType: TextInputType.emailAddress,
                          decoration: const InputDecoration(
                            labelText: 'E-mail do Cliente',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                controller: cidadeCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Cidade',
                                  border: OutlineInputBorder(),
                                  isDense: true,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: DropdownButtonFormField<String>(
                                value: tipoAtendimento,
                                decoration: const InputDecoration(
                                  labelText: 'Tipo de Atendimento',
                                  border: OutlineInputBorder(),
                                  isDense: true,
                                ),
                                items: const [
                                  DropdownMenuItem(value: 'MANUTENÇÃO', child: Text('MANUTENÇÃO')),
                                  DropdownMenuItem(value: 'SERV. ENG.', child: Text('SERV. ENG.')),
                                  DropdownMenuItem(value: 'INSTALAÇÃO', child: Text('INSTALAÇÃO')),
                                  DropdownMenuItem(value: 'GARANTIA', child: Text('GARANTIA')),
                                ],
                                onChanged: (v) {
                                  if (v != null) setDialogState(() => tipoAtendimento = v);
                                },
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        TextFormField(
                          controller: enderecoCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Endereço',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                controller: fabricanteCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Fabricante',
                                  border: OutlineInputBorder(),
                                  isDense: true,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextFormField(
                                controller: modeloCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Máquina / Modelo',
                                  border: OutlineInputBorder(),
                                  isDense: true,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        TextFormField(
                          controller: serieCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Nº de Série',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextFormField(
                          controller: defeitoCtrl,
                          maxLines: 2,
                          decoration: const InputDecoration(
                            labelText: 'Defeito / Serviço Solicitado',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: salvando ? null : () => Navigator.pop(dialogCtx),
                  child: const Text('Cancelar'),
                ),
                ElevatedButton.icon(
                  onPressed: salvando
                      ? null
                      : () async {
                          if (!(formKey.currentState?.validate() ?? false)) return;
                          setDialogState(() => salvando = true);
                          try {
                            final novo = await ChamadosService.instance.criarChamadoEmLocal(
                              razaoSocial: razaoCtrl.text.trim(),
                              contato: contatoCtrl.text.trim(),
                              telefone: telefoneCtrl.text.trim(),
                              emailCliente: emailCtrl.text.trim(),
                              cidade: cidadeCtrl.text.trim(),
                              endereco: enderecoCtrl.text.trim(),
                              fabricante: fabricanteCtrl.text.trim(),
                              modeloMaquina: modeloCtrl.text.trim(),
                              numeroSerie: serieCtrl.text.trim(),
                              defeitoRelatado: defeitoCtrl.text.trim(),
                              tipoAtendimento: tipoAtendimento,
                            );
                            if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                            await _carregarChamadosDoTecnico();
                            if (!mounted) return;
                            ScaffoldMessenger.of(this.context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  'Chamado ${novo.numeroAts} aberto em local! Já visível para o Gerente.',
                                ),
                                backgroundColor: const Color(0xFF10B981),
                                behavior: SnackBarBehavior.floating,
                              ),
                            );
                          } catch (e) {
                            if (ctx.mounted) {
                              setDialogState(() => salvando = false);
                            }
                            if (mounted) {
                              ScaffoldMessenger.of(this.context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Não foi possível abrir o chamado em local. Verifique sua conexão e tente novamente.',
                                  ),
                                  backgroundColor: Color(0xFFDC2626),
                                  behavior: SnackBarBehavior.floating,
                                ),
                              );
                            }
                          }
                        },
                  icon: salvando
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.check_circle_outline, size: 16),
                  label: Text(salvando ? 'Abrindo...' : 'Abrir Chamado'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF0A369D),
                    foregroundColor: Colors.white,
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}



