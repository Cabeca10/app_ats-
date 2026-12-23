import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'chamados_service.dart';
import 'offline_storage_service.dart';
import 'tecnicos_service.dart';

/// Serviço central de segurança de sessão e Remote Wipe (ATS-01).
/// Garante limpeza imediata do cache local Hive e encerramento da sessão ao
/// detectar HTTP 401/403, sessão revogada ou usuário desativado no servidor.
class AuthSecurityService {
  static bool _wipeInProgress = false;
  static VoidCallback? _onRoleReset;

  static void registrarResetRoleCallback(VoidCallback callback) {
    _onRoleReset = callback;
  }

  static bool isSessionRevokedOrForbiddenError(Object error) {
    if (error is AuthException) {
      final status = int.tryParse(error.statusCode ?? '');
      final msg = error.message.toLowerCase();
      if (status == 401 ||
          status == 403 ||
          msg.contains('jwt') ||
          msg.contains('session') ||
          msg.contains('banned') ||
          msg.contains('not authorized')) {
        return true;
      }
    }

    if (error is PostgrestException) {
      final code = (error.code ?? '').toUpperCase();
      final msg = error.message.toLowerCase();
      if (code == 'PGRST301' ||
          code == 'PGRST302' ||
          msg.contains('jwt') ||
          msg.contains('expired') ||
          msg.contains('session_not_found') ||
          msg.contains('user_banned')) {
        return true;
      }
    }

    if (error is StorageException) {
      final status = int.tryParse(error.statusCode ?? '');
      if (status == 401 || status == 403) {
        return true;
      }
    }

    if (error is FunctionException) {
      if (error.status == 401 || error.status == 403) {
        return true;
      }
    }

    final raw = error.toString().toLowerCase();
    return raw.contains('401') && raw.contains('jwt') ||
        raw.contains('session_not_found') ||
        raw.contains('user_banned');
  }

  /// Executa Remote Wipe: limpa estado em memória, apaga todo o cache Hive e
  /// encerra a sessão Supabase, redirecionando o AuthWrapper para o LoginScreen.
  static Future<void> executarRemoteWipe() async {
    if (_wipeInProgress) return;
    _wipeInProgress = true;
    try {
      _onRoleReset?.call();
      ChamadosService.instance.chamadosNotifier.value = [];
      TecnicosService.instance.tecnicosNotifier.value = [];
      await OfflineStorageService.instance
          .limparTudo()
          .timeout(const Duration(seconds: 2), onTimeout: () {});
      try {
        await Supabase.instance.client.auth
            .signOut(scope: SignOutScope.local)
            .timeout(const Duration(seconds: 3));
      } catch (_) {}
    } finally {
      _wipeInProgress = false;
    }
  }

  /// Encerra a sessão imediatamente quando a verificação de perfil no servidor falhar (WEB-08 Fail-Closed).
  static Future<void> executarSignOutPorFalhaDePerfil([Object? error]) async {
    if (kDebugMode && error != null) {
      debugPrint('[AuthSecurityService] Falha na verificação de perfil no servidor. Executando signOut Fail-Closed: $error');
    }
    await executarRemoteWipe();
  }

  /// Verifica se um erro 401/403 indica sessão revogada ou usuário inativado
  /// e aciona o Remote Wipe imediato caso positivo.
  static Future<void> tratarErroSessao(Object error) async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return;
    if (!isSessionRevokedOrForbiddenError(error)) return;

    bool deveWipe = false;
    try {
      final userRes = await client.auth.getUser();
      final uid = userRes.user?.id;
      if (uid == null) {
        deveWipe = true;
      } else {
        final row = await client
            .from('usuarios')
            .select('ativo')
            .eq('id', uid)
            .maybeSingle();
        if (row == null || row['ativo'] == false) {
          deveWipe = true;
        }
      }
    } catch (_) {
      deveWipe = true;
    }

    if (deveWipe) {
      if (kDebugMode) {
        debugPrint('[AuthSecurityService] Sessão revogada/inativa detectada. Executando Remote Wipe.');
      }
      await executarRemoteWipe();
    }
  }
}
