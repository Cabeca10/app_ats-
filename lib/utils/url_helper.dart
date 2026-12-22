import 'package:flutter/foundation.dart';

/// Constante configurável em tempo de compilação ou execução via:
/// `--dart-define=APP_BASE_URL=https://seu-dominio.web.app` ou `--dart-define-from-file=dart_defines.json`
const String kAppBaseUrl = String.fromEnvironment(
  'APP_BASE_URL',
  defaultValue: '',
);

const String _kSupabaseUrlEnv = String.fromEnvironment(
  'SUPABASE_URL',
  defaultValue: '',
);

/// Utilitário centralizado para geração de URLs públicas e validação de links externos (WEB-07)
class UrlHelper {
  /// Retorna a URL base limpa da aplicação web
  static String get baseUrl {
    if (kAppBaseUrl.trim().isNotEmpty) {
      return kAppBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    }

    if (kIsWeb) {
      try {
        final origin = Uri.base.origin;
        if (origin.isNotEmpty && origin != 'null') {
          return origin.replaceAll(RegExp(r'/+$'), '');
        }
      } catch (_) {}
    }

    if (Uri.base.hasAuthority && Uri.base.authority.isNotEmpty) {
      return '${Uri.base.scheme}://${Uri.base.authority}'.replaceAll(RegExp(r'/+$'), '');
    }

    return '';
  }

  /// Constrói a URL pública do orçamento / proposta comercial com o token fornecido
  static String buildOrcamentoUrl(String token) {
    final base = baseUrl;
    if (base.isEmpty) {
      return '#/orcamento?token=$token';
    }
    return '$base/#/orcamento?token=$token';
  }

  /// Valida esquema e host permitido antes de abrir links externos via url_launcher (WEB-07)
  static bool isAllowedExternalUri(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'mailto' || scheme == 'tel' || scheme == 'whatsapp') {
      return uri.toString().trim().isNotEmpty;
    }
    if (scheme != 'https') {
      return false;
    }

    final host = uri.host.toLowerCase();
    if (host.isEmpty) return false;

    final allowedHosts = <String>{
      'pmach-ats.web.app',
      'pmach-ats.firebaseapp.com',
      'wa.me',
      'api.whatsapp.com',
    };

    final supabaseHost = Uri.tryParse(_kSupabaseUrlEnv.trim())?.host.toLowerCase();
    if (supabaseHost != null && supabaseHost.isNotEmpty) {
      allowedHosts.add(supabaseHost);
    }

    final appHost = Uri.tryParse(baseUrl)?.host.toLowerCase();
    if (appHost != null && appHost.isNotEmpty) {
      allowedHosts.add(appHost);
    }

    return allowedHosts.contains(host);
  }
}
