import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Utilitário para resolver URLs assinadas de arquivos armazenados no bucket
/// privado `relatorios-privados`, mantendo compatibilidade retroativa com URLs
/// públicas legadas do bucket `orcamentos`.
class StorageUrlHelper {
  static const String privateBucket = 'relatorios-privados';
  static const String publicBucket = 'orcamentos';
  static const String privatePrefix = 'storage://relatorios-privados/';

  static bool isPrivateStorageRef(String? rawUrl) {
    if (rawUrl == null) return false;
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return false;
    return trimmed.startsWith(privatePrefix) ||
        trimmed.contains('/$privateBucket/');
  }

  static String? extractPrivatePath(String? rawUrl) {
    if (rawUrl == null) return null;
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty || trimmed.contains('storage.local')) return null;

    String path;
    if (trimmed.startsWith(privatePrefix)) {
      path = trimmed.substring(privatePrefix.length);
    } else if (trimmed.contains('/$privateBucket/')) {
      path = trimmed.split('/$privateBucket/').last;
    } else {
      return null;
    }

    path = path.split('?').first;
    try {
      path = Uri.decodeFull(path);
    } catch (_) {}
    path = path.replaceFirst(RegExp(r'^/+'), '').trim();
    return path.isEmpty ? null : path;
  }

  /// Resolve uma referência do bucket privado para Signed URL de curta duração
  /// (padrão 10 minutos). URLs legadas são devolvidas inalteradas.
  static Future<String?> resolverUrlAssinada(
    String? rawUrl, {
    int expiresInSeconds = 600,
  }) async {
    if (rawUrl == null) return null;
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return null;

    if (!isPrivateStorageRef(trimmed)) {
      return trimmed;
    }

    final path = extractPrivatePath(trimmed);
    if (path == null) return null;

    try {
      final signedUrl = await Supabase.instance.client.storage
          .from(privateBucket)
          .createSignedUrl(path, expiresInSeconds);
      return signedUrl;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[StorageUrlHelper] Falha ao gerar Signed URL: $e');
      }
      return null;
    }
  }
}
