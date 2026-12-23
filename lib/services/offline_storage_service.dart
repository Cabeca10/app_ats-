import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../models/ats_documentacao.dart';

/// Serviço de armazenamento local offline-first utilizando Hive.
/// Garante que todos os dados de atendimentos e logs técnicos
/// sejam persistidos localmente antes de qualquer tentativa de envio de rede.
class OfflineStorageService {
  static final OfflineStorageService instance = OfflineStorageService._internal();
  OfflineStorageService._internal();

  static const String _boxPrefix = 'ats_offline_data';
  static const String _loginPrefsBoxName = 'ats_login_prefs';
  static const String _lastEmailKey = 'last_login_email';
  static const String _rememberEmailKey = 'remember_login_email';
  static const String _selectedRoleKey = 'auth_selected_role';
  static const Set<String> _sensitiveKeys = {
    'token_url',
    'custo_total_gerado',
    'relatorio_custos_json',
    'taxa_horaria_comercial',
    'taxa_horaria_extra',
    'taxa_horaria_especial',
    'taxa_km',
    'valor_estimado_total',
    'email_cliente',
    'cliente_email',
  };

  Box? _box;
  String? _currentUserId;
  bool _hiveInitialized = false;

  String get boxName {
    final uid = _currentUserId;
    if (uid == null || uid.isEmpty) return _boxPrefix;
    final safeUid = uid.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return '${_boxPrefix}_$safeUid';
  }

  /// Retorna a caixa segura caso esteja aberta ou nula caso contrário
  Box? get boxOrNull => (_box != null && _box!.isOpen) ? _box : null;

  /// Inicializa o Hive e opcionalmente ativa a caixa segregada por user_id (PWA-01)
  Future<void> init({String? userId}) async {
    try {
      if (!_hiveInitialized) {
        await Hive.initFlutter();
        _hiveInitialized = true;
      }
      if (userId != null && userId.trim().isNotEmpty) {
        await ativarUsuario(userId);
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao inicializar Hive: $e');
      }
    }
  }

  /// Segrega o armazenamento local por user_id, limpando dados de outro usuário ao trocar de conta
  Future<void> ativarUsuario(String userId) async {
    final normalizedId = userId.trim();
    if (normalizedId.isEmpty) return;
    try {
      if (!_hiveInitialized) {
        await Hive.initFlutter().timeout(const Duration(seconds: 2));
        _hiveInitialized = true;
      }
      if (_currentUserId != null && _currentUserId != normalizedId) {
        await limparTudo().timeout(const Duration(seconds: 2), onTimeout: () {});
      }
      // Remove caixa legada não segregada caso exista no navegador/dispositivo
      if (await Hive.boxExists(_boxPrefix).timeout(const Duration(seconds: 1), onTimeout: () => false)) {
        await Hive.deleteBoxFromDisk(_boxPrefix).timeout(const Duration(seconds: 1), onTimeout: () {});
      }
      _currentUserId = normalizedId;
      if (_box == null || !_box!.isOpen || _box!.name != boxName) {
        _box = await Hive.openBox(boxName).timeout(const Duration(seconds: 2));
      }
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Box segregado ativo: $boxName');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao ativar box do usuário: $e');
      }
    }
  }

  static Map<String, dynamic> _sanitizarDadosChamado(Map<String, dynamic> dados) {
    final copy = Map<String, dynamic>.from(dados);
    for (final key in _sensitiveKeys) {
      copy.remove(key);
    }
    return copy;
  }

  Box get box {
    if (_box == null || !_box!.isOpen) {
      throw StateError('OfflineStorageService não inicializado. Chame init() previamente.');
    }
    return _box!;
  }

  /// Limpa e remove do disco todos os dados armazenados localmente no Hive (PWA-01)
  Future<void> limparTudo() async {
    try {
      final activeName = _box?.name ?? boxName;
      if (_box != null && _box!.isOpen) {
        await _box!.clear();
        await _box!.close();
      }
      _box = null;
      if (_hiveInitialized && await Hive.boxExists(activeName)) {
        await Hive.deleteBoxFromDisk(activeName);
      }
      if (_hiveInitialized && await Hive.boxExists(_boxPrefix)) {
        await Hive.deleteBoxFromDisk(_boxPrefix);
      }
      _currentUserId = null;
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Cache local limpo e removido com sucesso.');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao limpar cache Hive: $e');
      }
    }
  }

  /// Remove completamente os dados em cache local do Hive ao encerrar sessão
  Future<void> limparCacheAoSair() async {
    await limparTudo();
  }

  /// Obtém a preferência local de preenchimento rápido do último e-mail (nunca armazena senha)
  Future<({String? email, bool lembrar})> obterPreferenciaLogin() async {
    try {
      if (!_hiveInitialized) {
        await Hive.initFlutter();
        _hiveInitialized = true;
      }
      final prefsBox = await Hive.openBox(_loginPrefsBoxName).timeout(const Duration(seconds: 2));
      final lembrar = prefsBox.get(_rememberEmailKey, defaultValue: true) == true;
      final rawEmail = prefsBox.get(_lastEmailKey)?.toString().trim();
      return (
        email: (lembrar && rawEmail != null && rawEmail.isNotEmpty) ? rawEmail : null,
        lembrar: lembrar,
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao ler preferência de login: $e');
      }
      return (email: null, lembrar: true);
    }
  }

  /// Salva ou remove apenas o último e-mail usado no login conforme preferência do usuário
  Future<void> salvarPreferenciaLogin({
    required String email,
    required bool lembrar,
  }) async {
    try {
      if (!_hiveInitialized) {
        await Hive.initFlutter();
        _hiveInitialized = true;
      }
      final prefsBox = await Hive.openBox(_loginPrefsBoxName).timeout(const Duration(seconds: 2));
      await prefsBox.put(_rememberEmailKey, lembrar);
      if (lembrar && email.trim().isNotEmpty) {
        await prefsBox.put(_lastEmailKey, email.trim());
      } else {
        await prefsBox.delete(_lastEmailKey);
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao salvar preferência de login: $e');
      }
    }
  }

  /// Salva ou atualiza um atendimento localmente com a flag de sincronização (sem campos sensíveis)
  Future<void> salvarAtendimentoLocal({
    required String id,
    required Map<String, dynamic> dados,
    bool pendingSync = true,
  }) async {
    try {
      if (_currentUserId == null || _currentUserId!.isEmpty) return;
      final safeBox = boxOrNull ?? await Hive.openBox(boxName);
      _box ??= safeBox;
      final payload = _sanitizarDadosChamado(dados);
      payload['id'] = id;
      payload['pending_sync'] = pendingSync;
      payload['local_saved_at'] = DateTime.now().toIso8601String();

      await safeBox.put(id, payload);
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Atendimento $id salvo localmente. pending_sync: $pendingSync');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao salvar atendimento local: $e');
      }
    }
  }

  /// Recupera um atendimento armazenado localmente
  Map<String, dynamic>? obterAtendimento(String id) {
    try {
      final safeBox = boxOrNull;
      if (safeBox == null) return null;
      final data = safeBox.get(id);
      if (data != null && data is Map) {
        return Map<String, dynamic>.from(data);
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao obter atendimento $id: $e');
      }
    }
    return null;
  }

  /// Retorna todos os atendimentos marcados com pending_sync = true
  List<Map<String, dynamic>> obterPendentes() {
    final pendentes = <Map<String, dynamic>>[];
    try {
      final safeBox = boxOrNull;
      if (safeBox == null) return pendentes;
      for (var key in safeBox.keys) {
        final item = safeBox.get(key);
        if (item is Map && item['pending_sync'] == true) {
          pendentes.add(Map<String, dynamic>.from(item));
        }
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao obter pendentes: $e');
      }
    }
    return pendentes;
  }

  /// Marca um atendimento como sincronizado no Supabase
  Future<void> marcarSincronizado(String id) async {
    try {
      final safeBox = boxOrNull;
      if (safeBox == null) return;
      final item = obterAtendimento(id);
      if (item != null) {
        item['pending_sync'] = false;
        item['synced_at'] = DateTime.now().toIso8601String();
        await safeBox.put(id, item);
        if (kDebugMode) {
          debugPrint('[OfflineStorage] Atendimento $id marcado como sincronizado.');
        }
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao marcar sincronizado: $e');
      }
    }
  }

  /// Remove registro do armazenamento local
  Future<void> remover(String id) async {
    try {
      final safeBox = boxOrNull;
      if (safeBox != null) {
        await safeBox.delete(id);
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao remover $id: $e');
      }
    }
  }

  /// Remove completamente um chamado, suas documentações e referências do cache local do técnico
  Future<void> removerChamadoCompletamente(
    String chamadoId, {
    String? numeroAts,
  }) async {
    try {
      final safeBox = boxOrNull;
      if (safeBox == null) return;

      await safeBox.delete(chamadoId);
      await safeBox.delete('doc_$chamadoId');

      String? rawAts;
      String? cleanAts;
      if (numeroAts != null && numeroAts.trim().isNotEmpty) {
        rawAts = numeroAts.trim();
        cleanAts = rawAts.replaceAll('ATS-', '').trim();
        await safeBox.delete(rawAts);
        await safeBox.delete(cleanAts);
        await safeBox.delete('ATS-$cleanAts');
      }

      final cached = safeBox.get('cached_tecnico_chamados');
      if (cached is List) {
        final filtrada = cached.where((item) {
          if (item is! Map) return true;
          final idItem = item['id']?.toString();
          if (idItem == chamadoId) return false;
          if (cleanAts != null && cleanAts.isNotEmpty) {
            final atsItem = item['numero_ats']?.toString().trim();
            if (atsItem != null &&
                (atsItem == rawAts ||
                    atsItem == cleanAts ||
                    atsItem.replaceAll('ATS-', '').trim() == cleanAts)) {
              return false;
            }
          }
          return true;
        }).toList();
        await safeBox.put('cached_tecnico_chamados', filtrada);
      }

      if (kDebugMode) {
        debugPrint('[OfflineStorage] Chamado $chamadoId removido completamente do cache Hive.');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao remover chamado completamente ($chamadoId): $e');
      }
    }
  }

  /// Salva a lista de chamados atribuídos ao técnico em cache local (minimizando PII/financeiro)
  Future<void> salvarChamadosTecnicoCache(List<Map<String, dynamic>> chamados) async {
    try {
      if (_currentUserId == null || _currentUserId!.isEmpty) return;
      final safeBox = boxOrNull ?? await Hive.openBox(boxName);
      _box ??= safeBox;
      final minimizados = chamados.map(_sanitizarDadosChamado).toList();
      await safeBox.put('cached_tecnico_chamados', minimizados);
      if (kDebugMode) {
        debugPrint('[OfflineStorage] ${chamados.length} chamados do técnico salvos no cache local do Hive.');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao salvar chamados do técnico: $e');
      }
    }
  }

  /// Recupera a lista em cache local dos chamados do técnico (para uso offline no chão de fábrica)
  List<Map<String, dynamic>> obterChamadosTecnicoCache() {
    try {
      final safeBox = boxOrNull;
      if (safeBox == null) return [];
      final cached = safeBox.get('cached_tecnico_chamados');
      if (cached != null && cached is List) {
        return cached.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao obter cache de chamados do técnico: $e');
      }
    }
    return [];
  }

  /// Salva as anotações e fotos de documentação do chamado localmente no Hive
  Future<void> salvarDocumentacaoLocal(AtsDocumentacao doc) async {
    try {
      final safeBox = boxOrNull ?? await Hive.openBox(boxName);
      await safeBox.put('doc_${doc.chamadoId}', doc.toMap());
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Documentação do chamado ${doc.chamadoId} salva localmente.');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao salvar documentação local: $e');
      }
    }
  }

  /// Recupera as anotações e fotos de documentação do chamado do cache local do Hive
  AtsDocumentacao? obterDocumentacaoLocal(String chamadoId) {
    try {
      final safeBox = boxOrNull;
      if (safeBox == null) return null;
      final data = safeBox.get('doc_$chamadoId');
      if (data != null && data is Map) {
        return AtsDocumentacao.fromMap(Map<String, dynamic>.from(data));
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao obter documentação local: $e');
      }
    }
    return null;
  }

  /// Salva lista mínima de técnicos no cache do Hive (sem contatos PII em Web/PWA)
  Future<void> salvarTecnicosCache(List<Map<String, dynamic>> tecnicos) async {
    try {
      if (_currentUserId == null || _currentUserId!.isEmpty) return;
      final safeBox = boxOrNull ?? await Hive.openBox(boxName);
      _box ??= safeBox;
      final minimizados = tecnicos.map((t) {
        final m = Map<String, dynamic>.from(t);
        if (kIsWeb) {
          m.remove('email');
          m.remove('telefone');
        }
        return m;
      }).toList();
      await safeBox.put('cached_equipe_tecnicos', minimizados);
      if (kDebugMode) {
        debugPrint('[OfflineStorage] ${tecnicos.length} técnicos salvos no cache local.');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao salvar técnicos em cache: $e');
      }
    }
  }

  /// Recupera a lista de técnicos do cache local do Hive
  List<Map<String, dynamic>> obterTecnicosCache() {
    try {
      final safeBox = boxOrNull;
      if (safeBox == null) return [];
      final cached = safeBox.get('cached_equipe_tecnicos');
      if (cached != null && cached is List) {
        return cached.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao obter técnicos do cache: $e');
      }
    }
    return [];
  }

  /// Persiste o perfil selecionado ('Gerente' ou 'Técnico') para sobreviver a F5 na Web
  Future<void> salvarPerfilSelecionado(String role) async {
    try {
      final safeBox = boxOrNull ?? await Hive.openBox(boxName);
      _box ??= safeBox;
      await safeBox.put(_selectedRoleKey, role);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao salvar perfil selecionado: $e');
      }
    }
  }

  /// Recupera o último perfil selecionado ('Gerente' ou 'Técnico'), se existir
  String? obterPerfilSelecionado() {
    try {
      final safeBox = boxOrNull;
      if (safeBox == null) return null;
      return safeBox.get(_selectedRoleKey)?.toString();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineStorage] Erro ao obter perfil selecionado: $e');
      }
    }
    return null;
  }
}
