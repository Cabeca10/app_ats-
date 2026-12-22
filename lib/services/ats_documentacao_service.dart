import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/ats_documentacao.dart';
import 'auth_security_service.dart';
import 'offline_storage_service.dart';
import 'storage_url_helper.dart';

/// Serviço responsável pelo gerenciamento, cache e sincronização das anotações e fotos de campo
class AtsDocumentacaoService {
  static final AtsDocumentacaoService instance = AtsDocumentacaoService._internal();
  AtsDocumentacaoService._internal();

  static const int maxUploadSizeBytes = 10 * 1024 * 1024; // 10 MB

  static String? _detectarMimePorMagicBytes(Uint8List bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return 'image/png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 && // R
        bytes[1] == 0x49 && // I
        bytes[2] == 0x46 && // F
        bytes[3] == 0x46 && // F
        bytes[8] == 0x57 && // W
        bytes[9] == 0x45 && // E
        bytes[10] == 0x42 && // B
        bytes[11] == 0x50) { // P
      return 'image/webp';
    }
    return null;
  }

  /// Remove metadados EXIF/GPS/texto de JPEG e PNG antes do envio (ATS-04).
  static Uint8List _removerMetadadosExif(Uint8List bytes, String contentType) {
    try {
      if (contentType == 'image/jpeg') {
        return _stripJpegMetadata(bytes);
      }
      if (contentType == 'image/png') {
        return _stripPngMetadata(bytes);
      }
    } catch (_) {
      // Se falhar o parser, retorna os bytes originais validados
    }
    return bytes;
  }

  static Uint8List _stripJpegMetadata(Uint8List bytes) {
    if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) {
      return bytes;
    }
    final out = BytesBuilder(copy: false);
    out.add(const [0xFF, 0xD8]);
    int i = 2;
    while (i + 1 < bytes.length) {
      if (bytes[i] != 0xFF) {
        out.add(bytes.sublist(i));
        break;
      }
      final marker = bytes[i + 1];
      if (marker == 0xDA) {
        // Start of Scan: copia todo o stream comprimido restante até EOI
        out.add(bytes.sublist(i));
        break;
      }
      if (marker == 0xD9) {
        out.add(const [0xFF, 0xD9]);
        break;
      }
      if (marker == 0x00 || (marker >= 0xD0 && marker <= 0xD7) || marker == 0x01) {
        out.add([0xFF, marker]);
        i += 2;
        continue;
      }
      if (i + 3 >= bytes.length) break;
      final segLen = (bytes[i + 2] << 8) | bytes[i + 3];
      if (segLen < 2 || i + 2 + segLen > bytes.length) {
        out.add(bytes.sublist(i));
        break;
      }
      // Remove APP1 (EXIF/XMP), APP2..APP15 e COM (0xFE)
      final isMetadataMarker =
          (marker >= 0xE1 && marker <= 0xEF) || marker == 0xFE;
      if (!isMetadataMarker) {
        out.add(bytes.sublist(i, i + 2 + segLen));
      }
      i += 2 + segLen;
    }
    return out.toBytes();
  }

  static Uint8List _stripPngMetadata(Uint8List bytes) {
    if (bytes.length < 8) return bytes;
    final out = BytesBuilder(copy: false);
    out.add(bytes.sublist(0, 8));
    int i = 8;
    while (i + 12 <= bytes.length) {
      final length = (bytes[i] << 24) |
          (bytes[i + 1] << 16) |
          (bytes[i + 2] << 8) |
          bytes[i + 3];
      if (length < 0 || i + 12 + length > bytes.length) {
        out.add(bytes.sublist(i));
        break;
      }
      final type = String.fromCharCodes(bytes.sublist(i + 4, i + 8));
      const blockedChunks = {'eXIf', 'tEXt', 'zTXt', 'iTXt'};
      if (!blockedChunks.contains(type)) {
        out.add(bytes.sublist(i, i + 12 + length));
      }
      i += 12 + length;
    }
    return out.toBytes();
  }

  /// Faz upload direto dos bytes da foto para o Supabase Storage (compatível com Web e Mobile)
  Future<String?> uploadFotoBytes({
    required String chamadoId,
    required Uint8List bytes,
    required String fileName,
  }) async {
    final trimmedName = fileName.trim();
    final lowerName = trimmedName.toLowerCase();
    if (lowerName.endsWith('.svg') ||
        lowerName.endsWith('.html') ||
        lowerName.endsWith('.htm')) {
      throw Exception('Tipo de arquivo bloqueado por diretrizes de segurança.');
    }

    if (bytes.isEmpty || bytes.length > maxUploadSizeBytes) {
      throw Exception('A imagem deve ter no máximo 10 MB.');
    }

    final contentType = _detectarMimePorMagicBytes(bytes);
    if (contentType == null) {
      throw Exception('Formato de imagem inválido. Utilize apenas PNG, JPEG ou WebP.');
    }

    final cleanBytes = _removerMetadadosExif(bytes, contentType);
    final ext = contentType == 'image/png'
        ? 'png'
        : contentType == 'image/webp'
            ? 'webp'
            : 'jpg';

    var safeName = trimmedName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    if (safeName.isEmpty) {
      safeName = 'foto.$ext';
    }
    final uniqueUuid = const Uuid().v4();
    final remotePath = 'documentacoes/$chamadoId/${uniqueUuid}_$safeName';

    final client = Supabase.instance.client;
    try {
      await client.storage.from(StorageUrlHelper.privateBucket).uploadBinary(
            remotePath,
            cleanBytes,
            fileOptions: FileOptions(contentType: contentType, upsert: false),
          );
      return '${StorageUrlHelper.privatePrefix}$remotePath';
    } catch (e) {
      await AuthSecurityService.tratarErroSessao(e);
      rethrow;
    }
  }

  /// Remove uma foto da documentação do Storage (best-effort)
  Future<void> removerFotoStorage(String url) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty || trimmed.contains('storage.local')) {
      return;
    }
    try {
      final privPath = StorageUrlHelper.extractPrivatePath(trimmed);
      if (privPath != null) {
        await Supabase.instance.client.storage
            .from(StorageUrlHelper.privateBucket)
            .remove([privPath]);
        return;
      }

      if (!trimmed.contains('/orcamentos/')) return;
      var path = trimmed.split('/orcamentos/').last.split('?').first;
      try {
        path = Uri.decodeFull(path);
      } catch (_) {}
      path = path.replaceFirst(RegExp(r'^/+'), '').trim();
      if (path.isNotEmpty) {
        await Supabase.instance.client.storage.from('orcamentos').remove([path]);
      }
    } catch (e) {
      await AuthSecurityService.tratarErroSessao(e);
      if (kDebugMode) {
        debugPrint('[AtsDocumentacaoService] Aviso ao remover foto do Storage: $e');
      }
    }
  }

  /// Carrega a documentação do chamado (traz do Hive local imediatamente e atualiza via Supabase caso online)
  Future<AtsDocumentacao> obterDocumentacao(String chamadoId) async {
    // 1. Tenta recuperar do cache local offline
    AtsDocumentacao? localDoc = OfflineStorageService.instance.obterDocumentacaoLocal(chamadoId);
    localDoc ??= AtsDocumentacao(chamadoId: chamadoId);

    // 2. Se online, busca dados atualizados no Supabase
    try {
      final res = await Supabase.instance.client
          .from('ats_documentacoes')
          .select()
          .eq('chamado_id', chamadoId)
          .maybeSingle();

      if (res != null) {
        final remoteDoc = AtsDocumentacao.fromMap(Map<String, dynamic>.from(res));
        final mergedItens = List<FotoDocumentacaoItem>.from(remoteDoc.itensFotos);

        if (localDoc.pendingSync) {
          for (final localItem in localDoc.itensFotos) {
            final temPendenciaLocal = localItem.fotos.any(
              (f) => f.url.trim().isEmpty && f.localPath.trim().isNotEmpty,
            );
            if (temPendenciaLocal && !mergedItens.any((r) => r.id == localItem.id)) {
              mergedItens.add(localItem);
            }
          }
        }

        final combinedUrls = mergedItens
            .expand((e) => e.urlsValidas)
            .toList();

        final atualizado = remoteDoc.copyWith(
          itensFotos: mergedItens,
          fotosUrls: combinedUrls.isNotEmpty ? combinedUrls : remoteDoc.fotosUrls,
          localFotosPaths: mergedItens
              .expand((e) => e.fotos.map((f) => f.localPath))
              .where((p) => p.trim().isNotEmpty)
              .toList(),
          pendingSync: false,
        );
        await OfflineStorageService.instance.salvarDocumentacaoLocal(atualizado);
        return atualizado;
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[AtsDocumentacaoService] Falha ao consultar Supabase (usando cache local): $e');
      }
    }

    return localDoc;
  }

  /// Lista todas as documentações registradas (para visão de Registro de Chamados do Gerente)
  Future<Map<String, AtsDocumentacao>> listarTodasDocumentacoes() async {
    try {
      final res = await Supabase.instance.client
          .from('ats_documentacoes')
          .select('id, chamado_id, anotacoes_campo, fotos_urls, itens_fotos, created_at, updated_at');

      final mapa = <String, AtsDocumentacao>{};
      for (final row in (res as List)) {
        final doc = AtsDocumentacao.fromMap(Map<String, dynamic>.from(row as Map));
        if (doc.chamadoId.isNotEmpty) {
          mapa[doc.chamadoId] = doc;
        }
      }
      return mapa;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[AtsDocumentacaoService] Erro ao listar todas as documentações: $e');
      }
      return {};
    }
  }

  /// Salva as anotações e itens fotográficos localmente no Hive e sincroniza com o Supabase quando disponível
  Future<AtsDocumentacao> salvarDocumentacao({
    required String chamadoId,
    required String anotacoes,
    required List<FotoDocumentacaoItem> itensFotos,
  }) async {
    final existenteLocal = OfflineStorageService.instance.obterDocumentacaoLocal(chamadoId);
    final itensAtualizados = List<FotoDocumentacaoItem>.from(itensFotos);
    bool remotoSucesso = false;

    List<String> extrairUrls() => itensAtualizados
        .expand((e) => e.urlsValidas)
        .toList();

    List<String> extrairLocalPaths() => itensAtualizados
        .expand((e) => e.fotos.map((f) => f.localPath.trim()))
        .where((p) => p.isNotEmpty)
        .toList();

    // 1. Salva estado inicial localmente como pendente
    var doc = AtsDocumentacao(
      id: existenteLocal?.id,
      chamadoId: chamadoId,
      anotacoesCampo: anotacoes,
      fotosUrls: extrairUrls(),
      localFotosPaths: extrairLocalPaths(),
      itensFotos: itensAtualizados,
      createdAt: existenteLocal?.createdAt,
      updatedAt: DateTime.now(),
      pendingSync: true,
    );
    await OfflineStorageService.instance.salvarDocumentacaoLocal(doc);

    // 2. Tenta enviar fotos pendentes (Mobile/Desktop) e sincronizar com o banco remoto
    try {
      final client = Supabase.instance.client;

      if (!kIsWeb) {
        for (int i = 0; i < itensAtualizados.length; i++) {
          final item = itensAtualizados[i];
          final fotosAtualizadas = List<FotoMidiaItem>.from(item.fotos);
          bool alterouFoto = false;

          for (int j = 0; j < fotosAtualizadas.length; j++) {
            final foto = fotosAtualizadas[j];
            if (foto.url.trim().isEmpty && foto.localPath.trim().isNotEmpty) {
              final file = File(foto.localPath);
              if (await file.exists()) {
                final fileName = foto.localPath.split(Platform.pathSeparator).last;
                if (fileName.toLowerCase().endsWith('.svg')) {
                  continue;
                }
                try {
                  final bytes = await file.readAsBytes();
                  final publicUrl = await uploadFotoBytes(
                    chamadoId: chamadoId,
                    bytes: bytes,
                    fileName: fileName,
                  );
                  if (publicUrl != null && publicUrl.isNotEmpty) {
                    fotosAtualizadas[j] = foto.copyWith(url: publicUrl);
                    alterouFoto = true;
                  }
                } catch (upErr) {
                  if (kDebugMode) {
                    debugPrint('[AtsDocumentacaoService] Erro ao subir foto $fileName: $upErr');
                  }
                }
              }
            }
          }

          if (alterouFoto) {
            itensAtualizados[i] = item.copyWith(fotos: fotosAtualizadas);
          }
        }
      }

      doc = doc.copyWith(
        fotosUrls: extrairUrls(),
        localFotosPaths: extrairLocalPaths(),
        itensFotos: itensAtualizados,
        updatedAt: DateTime.now(),
      );

      await client.from('ats_documentacoes').upsert(
            doc.toDatabaseMap(),
            onConflict: 'chamado_id',
          );

      remotoSucesso = true;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[AtsDocumentacaoService] Erro ao sincronizar documentação com Supabase: $e');
      }
    }

    // 3. Atualiza estado final com status de sincronização
    doc = doc.copyWith(pendingSync: !remotoSucesso);
    await OfflineStorageService.instance.salvarDocumentacaoLocal(doc);

    return doc;
  }
}
