import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nyaya_saathi/core/services/local_document_store.dart';
import 'package:nyaya_saathi/data/repositories/application_repository.dart';
import 'package:nyaya_saathi/models/draft_application_model.dart';
import 'package:nyaya_saathi/models/legal_aid_application.dart';
import 'package:nyaya_saathi/models/supporting_document.dart';
import 'package:nyaya_saathi/providers/draft_provider.dart';

class _ContractApplicationRepository extends ApplicationRepository {
  Map<String, dynamic>? lastRpcApplication;
  List<Map<String, dynamic>>? lastRpcDocuments;
  Map<String, dynamic>? lastEdgeBody;

  @override
  Future<Map<String, dynamic>> invokeSubmitRpc({
    required Map<String, dynamic> application,
    required List<Map<String, dynamic>> documents,
  }) async {
    lastRpcApplication = application;
    lastRpcDocuments = documents;
    return {
      'id': 'app-uuid-123',
      'tracking_number': 'SLSA-2026-0001',
      'applicant_phone_number': application['applicant_phone_number'],
      'applicant_full_name': application['applicant_full_name'],
      'category_id': application['category_id'],
      'applicant_district_id': application['applicant_district_id'],
      'status': 'SUBMITTED',
      'created_at': '2026-12-02T10:00:00Z',
      'updated_at': '2026-12-02T10:00:00Z',
    };
  }

  @override
  Future<dynamic> invokeSubmitEdgeFunction({
    required Map<String, dynamic> body,
  }) async {
    lastEdgeBody = body;
    return {'tracking_number': 'SLSA-2026-0002'};
  }

  @override
  Future<LegalAidApplication?> trackApplication({
    required String trackingNumber,
    String? phoneNumber,
    String? deviceId,
  }) async {
    return null;
  }
}

class _InMemoryStore implements LocalDocumentStore {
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
  Future<Uint8List?> readFile(String localFilePath) async => files[localFilePath];

  @override
  Future<void> deleteFile(String localFilePath) async {
    files.remove(localFilePath);
  }

  @override
  Future<void> clearDraftFiles(String draftUuid) async {
    files.removeWhere((k, _) => k.startsWith('memory://$draftUuid/'));
  }
}

class _FlakyUploadRepository extends _ContractApplicationRepository {
  final Set<String> failDocumentIds = {};
  final List<String> uploadedDocumentIds = [];
  bool submitCalled = false;

  @override
  Future<String> uploadSupportingDocument({
    required String draftUuid,
    required SupportingDocument document,
    required Uint8List bytes,
    void Function(double progress)? onProgress,
  }) async {
    onProgress?.call(0.3);
    if (failDocumentIds.contains(document.id)) {
      throw Exception('Network timeout');
    }
    uploadedDocumentIds.add(document.id);
    onProgress?.call(1.0);
    return ApplicationRepository.buildStoragePath(
      draftUuid: draftUuid,
      document: document,
    );
  }

  @override
  Future<LegalAidApplication> submitApplication(
    DraftApplicationModel draft, {
    String? applicantId,
    String? deviceId,
    int? clientElapsedMs,
    bool forceGuest = false,
  }) {
    submitCalled = true;
    return super.submitApplication(
      draft,
      applicantId: applicantId,
      deviceId: deviceId,
      clientElapsedMs: clientElapsedMs,
      forceGuest: applicantId == null || forceGuest,
    );
  }
}

Uint8List _validJpegBytes() {
  final image = img.Image(width: 120, height: 90);
  img.fill(image, color: img.ColorRgb8(40, 80, 120));
  return Uint8List.fromList(img.encodeJpg(image, quality: 85));
}

DraftApplicationModel _sampleDraftWithUploadedDocs() {
  return DraftApplicationModel(
    draftUuid: '550e8400-e29b-41d4-a716-446655440000',
    categoryId: 'cat-1',
    fullName: 'Tenzing Bhutia',
    gender: 'Male',
    districtId: 'dist-1',
    districtName: 'Gangtok',
    phone: '9876543210',
    caseTypeId: 'case-1',
    caseDetails: 'Need legal aid for land dispute',
    supportingDocuments: const [
      SupportingDocument(
        id: '123e4567-e89b-12d3-a456-426614174000',
        documentCode: 'ID_PROOF',
        fileName: 'voter_id.jpg',
        mimeType: 'image/jpeg',
        fileSizeInBytes: 51200,
        localFilePath: '/tmp/voter_id.jpg',
        remoteStoragePath:
            'draft-uploads/550e8400-e29b-41d4-a716-446655440000/123e4567-e89b-12d3-a456-426614174000.jpg',
      ),
      SupportingDocument(
        id: '987fcdeb-51a2-43d7-9876-543210fedcba',
        documentCode: 'OTHER',
        fileName: 'notice.pdf',
        mimeType: 'application/pdf',
        fileSizeInBytes: 245760,
        localFilePath: '/tmp/notice.pdf',
        remoteStoragePath:
            'draft-uploads/550e8400-e29b-41d4-a716-446655440000/987fcdeb-51a2-43d7-9876-543210fedcba.pdf',
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SupportingDocument upload metadata & repository contract', () {
    test('builds unpredictable draft UUID storage paths with real extensions and document UUIDs', () {
      const draftUuid = '550e8400-e29b-41d4-a716-446655440000';
      const jpgDoc = SupportingDocument(
        id: '123e4567-e89b-12d3-a456-426614174000',
        documentCode: 'ID_PROOF',
        fileName: 'aadhaar.jpg',
        mimeType: 'image/jpeg',
        fileSizeInBytes: 42150,
        localFilePath: '/tmp/aadhaar.jpg',
      );
      const pdfDoc = SupportingDocument(
        id: '987fcdeb-51a2-43d7-9876-543210fedcba',
        documentCode: 'INCOME_CERT',
        fileName: 'income_cert.pdf',
        mimeType: 'application/pdf',
        fileSizeInBytes: 128000,
        localFilePath: '/tmp/income_cert.pdf',
      );

      expect(jpgDoc.isUploaded, isFalse);
      expect(
        ApplicationRepository.buildStoragePath(draftUuid: draftUuid, document: jpgDoc),
        equals('draft-uploads/$draftUuid/123e4567-e89b-12d3-a456-426614174000.jpg'),
      );
      expect(
        ApplicationRepository.buildStoragePath(draftUuid: draftUuid, document: pdfDoc),
        equals('draft-uploads/$draftUuid/987fcdeb-51a2-43d7-9876-543210fedcba.pdf'),
      );

      final uploaded = jpgDoc.copyWith(
        remoteStoragePath: 'draft-uploads/$draftUuid/123e4567-e89b-12d3-a456-426614174000.jpg',
      );
      expect(uploaded.isUploaded, isTrue);
    });

    test('authenticated submit sends atomic RPC payload with accurate document metadata', () async {
      final repo = _ContractApplicationRepository();
      final draft = _sampleDraftWithUploadedDocs();

      final app = await repo.submitApplication(
        draft,
        applicantId: 'user-uuid-999',
        clientElapsedMs: 25000,
      );

      expect(app.trackingNumber, equals('SLSA-2026-0001'));
      expect(repo.lastEdgeBody, isNull);
      expect(repo.lastRpcApplication?['applicant_id'], equals('user-uuid-999'));
      expect(repo.lastRpcDocuments, hasLength(2));
      expect(repo.lastRpcDocuments![0], equals({
        'document_code': 'ID_PROOF',
        'file_url':
            'draft-uploads/550e8400-e29b-41d4-a716-446655440000/123e4567-e89b-12d3-a456-426614174000.jpg',
        'file_name': 'voter_id.jpg',
        'file_size_in_bytes': 51200,
      }));
      expect(repo.lastRpcDocuments![1], equals({
        'document_code': 'OTHER',
        'file_url':
            'draft-uploads/550e8400-e29b-41d4-a716-446655440000/987fcdeb-51a2-43d7-9876-543210fedcba.pdf',
        'file_name': 'notice.pdf',
        'file_size_in_bytes': 245760,
      }));
    });

    test('guest submit sends documents array to submit-application Edge Function', () async {
      final repo = _ContractApplicationRepository();
      final draft = _sampleDraftWithUploadedDocs();

      final app = await repo.submitApplication(
        draft,
        forceGuest: true,
        deviceId: 'device-123',
        clientElapsedMs: 25000,
      );

      expect(app.trackingNumber, equals('SLSA-2026-0002'));
      expect(repo.lastRpcApplication, isNull);
      expect(repo.lastEdgeBody?['mode'], equals('FULL'));
      expect(repo.lastEdgeBody?['documents'], equals(repo.buildDocumentPayloads(draft)));
    });
  });

  group('DraftProvider atomic upload, partial-failure retry & cleanup', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('uploads pending files with progress, submits atomically, and cleans up local draft', () async {
      final store = _InMemoryStore();
      final repo = _FlakyUploadRepository();
      final provider = DraftProvider(appRepo: repo, documentStore: store);
      await provider.startNewDraft();
      await provider.updateApplicantDetails(
        fullName: 'Karma Dorjee',
        gender: 'Male',
        villageTown: 'Gangtok',
        districtId: 'dist-1',
        districtName: 'Gangtok',
        email: '',
        phone: '9876543210',
      );
      await provider.attachDocument('ID_PROOF', 'id.jpg', _validJpegBytes());
      await provider.attachDocument(
        'OTHER',
        'notice.pdf',
        Uint8List.fromList('%PDF-1.4\n%test\n%%EOF'.codeUnits),
      );
      expect(store.files, hasLength(2));

      final progressEvents = <String, List<double>>{};
      provider.addListener(() {
        for (final entry in provider.uploadStates.entries) {
          progressEvents.putIfAbsent(entry.key, () => []).add(entry.value.progress);
        }
      });

      final trackingNo = await provider.submitFinalApplication(
        loggedInCitizenId: 'user-1',
        clientElapsedMs: 25000,
      );

      expect(trackingNo, equals('SLSA-2026-0001'));
      expect(repo.uploadedDocumentIds, hasLength(2));
      expect(repo.submitCalled, isTrue);
      expect(repo.lastRpcDocuments, hasLength(2));
      expect(provider.draft, isNull);
      expect(store.files, isEmpty);
      expect(progressEvents.values.every((list) => list.contains(1.0)), isTrue);
    });

    test('preserves draft data and already-uploaded files on partial failure and supports inline retry', () async {
      final store = _InMemoryStore();
      final repo = _FlakyUploadRepository();
      final provider = DraftProvider(appRepo: repo, documentStore: store);
      await provider.startNewDraft();
      await provider.updateApplicantDetails(
        fullName: 'Pema Sherpa',
        gender: 'Female',
        villageTown: 'Namchi',
        districtId: 'dist-2',
        districtName: 'Namchi',
        email: '',
        phone: '9876543211',
      );
      await provider.attachDocument('ID_PROOF', 'first.jpg', _validJpegBytes());
      await provider.attachDocument('INCOME_CERT', 'second.jpg', _validJpegBytes());

      final firstDoc = provider.draft!.supportingDocuments[0];
      final secondDoc = provider.draft!.supportingDocuments[1];
      repo.failDocumentIds.add(secondDoc.id);

      await expectLater(
        () => provider.submitFinalApplication(clientElapsedMs: 25000),
        throwsA(isA<DocumentUploadException>()),
      );

      expect(repo.submitCalled, isFalse);
      expect(provider.draft, isNotNull);
      expect(provider.draft!.fullName, equals('Pema Sherpa'));
      expect(store.files, hasLength(2));
      expect(provider.draft!.supportingDocuments[0].isUploaded, isTrue);
      expect(provider.draft!.supportingDocuments[1].isUploaded, isFalse);
      expect(
        provider.uploadStateFor(firstDoc.id).status,
        equals(DocumentUploadStatus.uploaded),
      );
      expect(
        provider.uploadStateFor(secondDoc.id).status,
        equals(DocumentUploadStatus.failed),
      );
      expect(provider.hasFailedUploads, isTrue);

      // Fix network and retry only the failed document inline
      repo.failDocumentIds.remove(secondDoc.id);
      repo.uploadedDocumentIds.clear();

      final retriedOk = await provider.retryDocumentUpload(secondDoc.id);
      expect(retriedOk, isTrue);
      expect(repo.uploadedDocumentIds, equals([secondDoc.id]));
      expect(provider.draft!.supportingDocuments[1].isUploaded, isTrue);
      expect(provider.hasFailedUploads, isFalse);

      // Final submit skips already-uploaded files and completes cleanly
      repo.uploadedDocumentIds.clear();
      final trackingNo = await provider.submitFinalApplication(clientElapsedMs: 25000);
      expect(trackingNo, equals('SLSA-2026-0002'));
      expect(repo.uploadedDocumentIds, isEmpty);
      expect(repo.submitCalled, isTrue);
      expect(provider.draft, isNull);
      expect(store.files, isEmpty);
    });
  });
}
