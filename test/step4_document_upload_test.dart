import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nyaya_saathi/core/services/local_document_store.dart';
import 'package:nyaya_saathi/data/repositories/application_repository.dart';
import 'package:nyaya_saathi/data/repositories/apply_repository.dart';
import 'package:nyaya_saathi/data/repositories/local_apply_repository.dart';
import 'package:nyaya_saathi/models/advocate.dart';
import 'package:nyaya_saathi/models/case_type_master.dart';
import 'package:nyaya_saathi/models/document_master.dart';
import 'package:nyaya_saathi/models/legal_aid_category.dart';
import 'package:nyaya_saathi/models/taluka.dart';
import 'package:nyaya_saathi/data/models/district.dart';
import 'package:nyaya_saathi/data/models/gender_option.dart';
import 'package:nyaya_saathi/providers/apply_data_provider.dart';
import 'package:nyaya_saathi/providers/draft_provider.dart';
import 'package:nyaya_saathi/screens/apply_flow/step4_document_upload_screen.dart';

class _FailingUploadApplicationRepository extends ApplicationRepository {
  @override
  Future<String> uploadDocument({
    required String draftUuid,
    required String docCode,
    required String fileName,
    required List<int> bytes,
  }) async {
    throw Exception('Storage unavailable');
  }
}

class _FakeApplyRepositoryWithDoc implements ApplyRepository {
  final _inner = LocalApplyRepository();

  @override
  Future<List<DocumentMaster>> getRequiredDocuments({
    required String categoryId,
    required String caseTypeId,
  }) async {
    return [
      DocumentMaster(
        id: 'doc-1',
        documentCode: 'ID_PROOF',
        documentName: 'Identity Proof',
        description: 'Aadhaar or Voter ID',
        isActive: true,
        isRequired: true,
      ),
    ];
  }

  @override
  Future<List<Advocate>> getAdvocatesForDistrict(String districtId) => _inner.getAdvocatesForDistrict(districtId);
  @override
  Future<List<CaseTypeMaster>> getCaseTypes() => _inner.getCaseTypes();
  @override
  Future<List<District>> getDistricts() => _inner.getDistricts();
  @override
  Future<List<DocumentMaster>> getDocumentTypes() => _inner.getDocumentTypes();
  @override
  Future<List<GenderOption>> getGenderOptions() => _inner.getGenderOptions();
  @override
  Future<List<LegalAidCategory>> getLegalAidCategories() => _inner.getLegalAidCategories();
  @override
  Future<List<Taluka>> getTalukas({String? districtId}) => _inner.getTalukas(districtId: districtId);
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
  Future<Uint8List?> readFile(String localFilePath) async => files[localFilePath];

  @override
  Future<void> deleteFile(String localFilePath) async => files.remove(localFilePath);

  @override
  Future<void> clearDraftFiles(String draftUuid) async {
    files.removeWhere((k, _) => k.startsWith('memory://$draftUuid/'));
  }
}

class _FakeFilePicker extends FilePicker {
  final Uint8List bytesToReturn;
  final String fileName;

  _FakeFilePicker({required this.bytesToReturn, this.fileName = 'id.jpg'});

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    return FilePickerResult([
      PlatformFile(
        name: fileName,
        size: bytesToReturn.length,
        bytes: bytesToReturn,
      ),
    ]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Step4DocumentUploadScreen Widget Tests', () {
    late ApplyDataProvider applyDataProvider;
    late DraftProvider draftProvider;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      applyDataProvider = ApplyDataProvider(LocalApplyRepository());
      draftProvider = DraftProvider();
      draftProvider.setApplyDataProvider(applyDataProvider);
      await draftProvider.startNewDraft();
    });

    Widget createTestWidget({VoidCallback? onNext}) {
      return MultiProvider(
        providers: [
          ChangeNotifierProvider<ApplyDataProvider>.value(value: applyDataProvider),
          ChangeNotifierProvider<DraftProvider>.value(value: draftProvider),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Step4DocumentUploadScreen(
              onNext: onNext ?? () {},
            ),
          ),
        ),
      );
    }

    testWidgets('shows officer call confirmation notice banner', (tester) async {
      await tester.pumpWidget(createTestWidget());
      await tester.pumpAndSettle();

      expect(find.textContaining('You may skip document uploads for now'), findsOneWidget);
      expect(find.textContaining('An officer will collect and verify the documents via a confirmation call'), findsOneWidget);
      expect(find.textContaining('required to process your legal aid application'), findsOneWidget);
    });

    testWidgets('provides Skip button that proceeds to next step', (tester) async {
      bool nextCalled = false;
      await tester.pumpWidget(createTestWidget(onNext: () => nextCalled = true));
      await tester.pumpAndSettle();

      final skipBtn = find.widgetWithText(OutlinedButton, 'Skip');
      expect(skipBtn, findsOneWidget);

      await tester.tap(skipBtn);
      await tester.pumpAndSettle();

      expect(nextCalled, isTrue);
    });

    testWidgets('allows proceeding via Next button without uploading any documents', (tester) async {
      bool nextCalled = false;
      await tester.pumpWidget(createTestWidget(onNext: () => nextCalled = true));
      await tester.pumpAndSettle();

      final nextBtn = find.widgetWithText(ElevatedButton, 'Next: Review & Submit →');
      expect(nextBtn, findsOneWidget);

      await tester.tap(nextBtn);
      await tester.pumpAndSettle();

      expect(nextCalled, isTrue);
    });

    testWidgets('surfaces validation error and keeps document unattached for invalid file bytes', (tester) async {
      FilePicker.platform = _FakeFilePicker(
        bytesToReturn: Uint8List.fromList([1, 2, 3]),
      );

      final failingApplyData = ApplyDataProvider(_FakeApplyRepositoryWithDoc());
      final failingDraftProvider = DraftProvider(
        appRepo: _FailingUploadApplicationRepository(),
        documentStore: _InMemoryLocalDocumentStore(),
      );
      failingDraftProvider.setApplyDataProvider(failingApplyData);
      await failingDraftProvider.startNewDraft();
      await failingDraftProvider.updateCategory('cat-1', 'GEN', 'General');

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ApplyDataProvider>.value(value: failingApplyData),
            ChangeNotifierProvider<DraftProvider>.value(value: failingDraftProvider),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Step4DocumentUploadScreen(
                onNext: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Identity Proof'), findsOneWidget);
      expect(find.text('Status: Pending'), findsOneWidget);

      await tester.tap(find.text('Upload'));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();

      expect(find.textContaining('Unsupported or invalid image file'), findsWidgets);
      expect(find.text('Status: Pending'), findsOneWidget);
      expect(find.text('File Attached'), findsNothing);
      expect(failingDraftProvider.draft!.supportingDocuments, isEmpty);
    });

    testWidgets('compresses and caches valid image locally without cloud upload', (tester) async {
      final image = img.Image(width: 200, height: 150);
      img.fill(image, color: img.ColorRgb8(20, 90, 180));
      final validJpeg = Uint8List.fromList(img.encodeJpg(image, quality: 90));

      FilePicker.platform = _FakeFilePicker(
        bytesToReturn: validJpeg,
        fileName: 'aadhaar.jpg',
      );

      final localStore = _InMemoryLocalDocumentStore();
      final applyData = ApplyDataProvider(_FakeApplyRepositoryWithDoc());
      final localDraftProvider = DraftProvider(
        appRepo: _FailingUploadApplicationRepository(),
        documentStore: localStore,
      );
      localDraftProvider.setApplyDataProvider(applyData);
      await localDraftProvider.startNewDraft();
      await localDraftProvider.updateCategory('cat-1', 'GEN', 'General');

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ApplyDataProvider>.value(value: applyData),
            ChangeNotifierProvider<DraftProvider>.value(value: localDraftProvider),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Step4DocumentUploadScreen(
                onNext: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Upload'));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();

      expect(find.text('File Attached'), findsOneWidget);
      expect(localDraftProvider.draft!.supportingDocuments, hasLength(1));
      expect(localStore.files, hasLength(1));
    });
  });
}
