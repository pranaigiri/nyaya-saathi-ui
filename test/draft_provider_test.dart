import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nyaya_saathi/core/services/document_processor_service.dart';
import 'package:nyaya_saathi/core/services/local_document_store.dart';
import 'package:nyaya_saathi/data/repositories/application_repository.dart';
import 'package:nyaya_saathi/data/repositories/local_apply_repository.dart';
import 'package:nyaya_saathi/models/draft_application_model.dart';
import 'package:nyaya_saathi/models/supporting_document.dart';
import 'package:nyaya_saathi/providers/draft_provider.dart';

class _ThrowIfUploadedRepository extends ApplicationRepository {
  bool uploadCalled = false;

  @override
  Future<String> uploadSupportingDocument({
    required String draftUuid,
    required SupportingDocument document,
    required Uint8List bytes,
    void Function(double progress)? onProgress,
  }) async {
    uploadCalled = true;
    throw Exception('Step 4 must not upload to cloud storage');
  }
}

class _InMemoryLocalDocumentStore implements LocalDocumentStore {
  final Map<String, Uint8List> files = {};

  @override
  Future<String> saveFile({
    required String draftUuid,
    required String documentId,
    required String fileName,
    required Uint8List bytes,
  }) async {
    final path = 'memory://$draftUuid/${documentId}_$fileName';
    files[path] = bytes;
    return path;
  }

  @override
  Future<Uint8List?> readFile(String localFilePath) async {
    return files[localFilePath];
  }

  @override
  Future<void> deleteFile(String localFilePath) async {
    files.remove(localFilePath);
  }

  @override
  Future<void> clearDraftFiles(String draftUuid) async {
    files.removeWhere((key, _) => key.startsWith('memory://$draftUuid/'));
  }
}

Uint8List _sampleValidJpeg() {
  final image = img.Image(width: 200, height: 150);
  img.fill(image, color: img.ColorRgb8(50, 100, 150));
  return Uint8List.fromList(img.encodeJpg(image, quality: 90));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Nyaya Saathi Business Logic Tests', () {
    test('Local apply repository returns categories and case types', () async {
      final repo = LocalApplyRepository();
      final categories = await repo.getLegalAidCategories();
      final caseTypes = await repo.getCaseTypes();

      expect(categories, isNotEmpty);
      expect(caseTypes, isNotEmpty);
    });

    test('Draft Application model serialization', () {
      final draft = DraftApplicationModel(
        draftUuid: 'test-uuid-123',
        fullName: 'Passang Lhamu',
        villageTown: 'Namchi',
        districtId: '7c7faa9f-4cbb-450d-9046-15ef51430cd9',
        districtName: 'Namchi',
        phone: '9876543210',
      );

      final json = draft.toJson();
      final restored = DraftApplicationModel.fromJson(json);

      expect(restored.draftUuid, equals('test-uuid-123'));
      expect(restored.fullName, equals('Passang Lhamu'));
      expect(
        restored.districtId,
        equals('7c7faa9f-4cbb-450d-9046-15ef51430cd9'),
      );
    });

    test('attachDocument rejects invalid magic bytes and leaves draft clean', () async {
      SharedPreferences.setMockInitialValues({});
      final store = _InMemoryLocalDocumentStore();
      final repo = _ThrowIfUploadedRepository();
      final provider = DraftProvider(appRepo: repo, documentStore: store);
      await provider.startNewDraft();

      await expectLater(
        () => provider.attachDocument('ID_PROOF', 'id.jpg', [1, 2, 3]),
        throwsA(isA<DocumentValidationException>()),
      );

      expect(repo.uploadCalled, isFalse);
      expect(provider.draft!.supportingDocuments, isEmpty);
      expect(store.files, isEmpty);
    });

    test('attachDocument compresses locally without cloud upload and persists across reload', () async {
      SharedPreferences.setMockInitialValues({});
      final store = _InMemoryLocalDocumentStore();
      final repo = _ThrowIfUploadedRepository();
      final provider = DraftProvider(appRepo: repo, documentStore: store);
      await provider.startNewDraft();

      await provider.attachDocument('ID_PROOF', 'aadhaar.png', _sampleValidJpeg());

      expect(repo.uploadCalled, isFalse);
      expect(provider.draft!.supportingDocuments, hasLength(1));
      final doc = provider.draft!.supportingDocuments.first;
      expect(doc.documentCode, equals('ID_PROOF'));
      expect(doc.mimeType, equals('image/jpeg'));
      expect(doc.fileName, equals('aadhaar.jpg'));
      expect(store.files.containsKey(doc.localFilePath), isTrue);

      // Simulate app restart by loading draft into a fresh DraftProvider
      final reloaded = DraftProvider(appRepo: repo, documentStore: store);
      await reloaded.loadDraft();
      expect(reloaded.draft, isNotNull);
      expect(reloaded.draft!.supportingDocuments, hasLength(1));
      expect(reloaded.draft!.supportingDocuments.first.localFilePath, equals(doc.localFilePath));
    });

    test('removeDocument and clearDraft delete local cached files', () async {
      SharedPreferences.setMockInitialValues({});
      final store = _InMemoryLocalDocumentStore();
      final provider = DraftProvider(
        appRepo: _ThrowIfUploadedRepository(),
        documentStore: store,
      );
      await provider.startNewDraft();

      await provider.attachDocument('ID_PROOF', 'id.jpg', _sampleValidJpeg());
      await provider.attachDocument('INCOME_CERT', 'income.jpg', _sampleValidJpeg());
      expect(store.files, hasLength(2));

      await provider.removeDocument('ID_PROOF');
      expect(provider.draft!.supportingDocuments, hasLength(1));
      expect(store.files, hasLength(1));

      await provider.clearDraft();
      expect(provider.draft, isNull);
      expect(store.files, isEmpty);
    });

    test('attachDocument appends multiple files under same documentCode and OTHER', () async {
      SharedPreferences.setMockInitialValues({});
      final store = _InMemoryLocalDocumentStore();
      final provider = DraftProvider(
        appRepo: _ThrowIfUploadedRepository(),
        documentStore: store,
      );
      await provider.startNewDraft();

      await provider.attachDocument('ID_PROOF', 'front.jpg', _sampleValidJpeg());
      await provider.attachDocument('ID_PROOF', 'back.jpg', _sampleValidJpeg());
      await provider.attachDocument(DraftProvider.otherDocumentCode, 'extra.jpg', _sampleValidJpeg());

      expect(provider.supportingDocumentCount, equals(3));
      expect(provider.documentsForCode('ID_PROOF'), hasLength(2));
      expect(provider.documentsForCode(DraftProvider.otherDocumentCode), hasLength(1));
      expect(store.files, hasLength(3));
    });

    test('enforces 5-file cap and frees slot when removing individual document by id', () async {
      SharedPreferences.setMockInitialValues({});
      final store = _InMemoryLocalDocumentStore();
      final provider = DraftProvider(
        appRepo: _ThrowIfUploadedRepository(),
        documentStore: store,
      );
      await provider.startNewDraft();

      for (var i = 0; i < DraftProvider.maxSupportingDocuments; i++) {
        await provider.attachDocument('ID_PROOF', 'page_$i.jpg', _sampleValidJpeg());
      }

      expect(provider.supportingDocumentCount, equals(5));
      expect(provider.isDocumentCapReached, isTrue);

      await expectLater(
        () => provider.attachDocument(DraftProvider.otherDocumentCode, 'sixth.jpg', _sampleValidJpeg()),
        throwsA(isA<DocumentLimitException>()),
      );
      expect(provider.supportingDocumentCount, equals(5));
      expect(store.files, hasLength(5));

      final secondDoc = provider.documentsForCode('ID_PROOF')[1];
      await provider.removeDocumentById(secondDoc.id);

      expect(provider.supportingDocumentCount, equals(4));
      expect(provider.isDocumentCapReached, isFalse);
      expect(store.files, hasLength(4));
      expect(store.files.containsKey(secondDoc.localFilePath), isFalse);

      await provider.attachDocument(DraftProvider.otherDocumentCode, 'sixth.jpg', _sampleValidJpeg());
      expect(provider.supportingDocumentCount, equals(5));
      expect(store.files, hasLength(5));
    });

    test('replaceDocument swaps individual file even when 5-file cap is reached', () async {
      SharedPreferences.setMockInitialValues({});
      final store = _InMemoryLocalDocumentStore();
      final provider = DraftProvider(
        appRepo: _ThrowIfUploadedRepository(),
        documentStore: store,
      );
      await provider.startNewDraft();

      for (var i = 0; i < DraftProvider.maxSupportingDocuments; i++) {
        await provider.attachDocument('ID_PROOF', 'page_$i.jpg', _sampleValidJpeg());
      }

      final target = provider.documentsForCode('ID_PROOF')[2];
      await provider.replaceDocument(target.id, 'replacement.png', _sampleValidJpeg());

      expect(provider.supportingDocumentCount, equals(5));
      expect(store.files, hasLength(5));
      expect(store.files.containsKey(target.localFilePath), isFalse);
      final updated = provider.documentsForCode('ID_PROOF')[2];
      expect(updated.documentCode, equals('ID_PROOF'));
      expect(updated.fileName, equals('replacement.jpg'));
      expect(store.files.containsKey(updated.localFilePath), isTrue);
    });

    test('attachDocument caches valid PDF with application/pdf metadata across reload', () async {
      SharedPreferences.setMockInitialValues({});
      final store = _InMemoryLocalDocumentStore();
      final repo = _ThrowIfUploadedRepository();
      final provider = DraftProvider(appRepo: repo, documentStore: store);
      await provider.startNewDraft();

      final pdfBytes = Uint8List.fromList('%PDF-1.5\n%valid pdf content\n%%EOF'.codeUnits);
      await provider.attachDocument('INCOME_CERT', 'income_cert.pdf', pdfBytes);

      expect(repo.uploadCalled, isFalse);
      expect(provider.draft!.supportingDocuments, hasLength(1));
      final attached = provider.draft!.supportingDocuments.first;
      expect(attached.fileName, equals('income_cert.pdf'));
      expect(attached.mimeType, equals('application/pdf'));
      expect(attached.fileSizeInBytes, equals(pdfBytes.length));
      expect(store.files[attached.localFilePath], equals(pdfBytes));

      final reloaded = DraftProvider(appRepo: repo, documentStore: store);
      await reloaded.loadDraft();
      expect(reloaded.draft!.supportingDocuments, hasLength(1));
      final restored = reloaded.draft!.supportingDocuments.first;
      expect(restored.fileName, equals('income_cert.pdf'));
      expect(restored.mimeType, equals('application/pdf'));
      expect(restored.fileSizeInBytes, equals(pdfBytes.length));
    });
  });
}
