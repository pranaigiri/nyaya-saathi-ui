import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path_provider/path_provider.dart';
import 'dart:typed_data';

/// Abstract store for locally cached Supporting Document files in a draft.
abstract class LocalDocumentStore {
  Future<String> saveFile({
    required String draftUuid,
    required String documentId,
    required String fileName,
    required Uint8List bytes,
  });

  Future<Uint8List?> readFile(String localFilePath);

  Future<void> deleteFile(String localFilePath);

  Future<void> clearDraftFiles(String draftUuid);
}

/// Persists draft Supporting Documents under `<appDocuments>/draft_documents/<draftUuid>/`
/// on native platforms, with an in-memory fallback on Web.
class FileLocalDocumentStore implements LocalDocumentStore {
  final Map<String, Uint8List> _webFallback = {};
  final Future<Directory> Function() _directoryProvider;

  FileLocalDocumentStore({Future<Directory> Function()? directoryProvider})
      : _directoryProvider = directoryProvider ?? getApplicationDocumentsDirectory;

  static String _sanitizeFileName(String name) {
    final cleaned = name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return cleaned.isEmpty ? 'document.jpg' : cleaned;
  }

  Future<Directory> _draftDir(String draftUuid) async {
    final root = await _directoryProvider();
    final safeUuid = draftUuid.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final dir = Directory('${root.path}/draft_documents/$safeUuid');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  @override
  Future<String> saveFile({
    required String draftUuid,
    required String documentId,
    required String fileName,
    required Uint8List bytes,
  }) async {
    final safeName = _sanitizeFileName(fileName);
    if (kIsWeb) {
      final key = 'web://$draftUuid/${documentId}_$safeName';
      _webFallback[key] = bytes;
      return key;
    }

    final dir = await _draftDir(draftUuid);
    final file = File('${dir.path}/${documentId}_$safeName');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  @override
  Future<Uint8List?> readFile(String localFilePath) async {
    if (localFilePath.isEmpty) return null;
    if (kIsWeb) {
      return _webFallback[localFilePath];
    }

    final file = File(localFilePath);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  @override
  Future<void> deleteFile(String localFilePath) async {
    if (localFilePath.isEmpty) return;
    if (kIsWeb) {
      _webFallback.remove(localFilePath);
      return;
    }

    try {
      final file = File(localFilePath);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Ignore in test environments without file platform channels.
    }
  }

  @override
  Future<void> clearDraftFiles(String draftUuid) async {
    if (kIsWeb) {
      _webFallback.removeWhere((key, _) => key.startsWith('web://$draftUuid/'));
      return;
    }

    try {
      final dir = await _draftDir(draftUuid);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {
      // Ignore in test environments without path_provider registered.
    }
  }
}
