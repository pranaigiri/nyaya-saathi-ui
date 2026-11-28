import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

class _FakeFilePicker extends FilePicker {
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
        name: 'id.jpg',
        size: 3,
        bytes: Uint8List.fromList([1, 2, 3]),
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

    Widget createTestWidget({VoidCallback? onNext, VoidCallback? onBack}) {
      return MultiProvider(
        providers: [
          ChangeNotifierProvider<ApplyDataProvider>.value(value: applyDataProvider),
          ChangeNotifierProvider<DraftProvider>.value(value: draftProvider),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Step4DocumentUploadScreen(
              onNext: onNext ?? () {},
              onBack: onBack ?? () {},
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

    testWidgets('surfaces error and keeps document unattached when upload fails', (tester) async {
      FilePicker.platform = _FakeFilePicker();

      final failingApplyData = ApplyDataProvider(_FakeApplyRepositoryWithDoc());
      final failingDraftProvider = DraftProvider(
        appRepo: _FailingUploadApplicationRepository(),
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
                onBack: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Identity Proof'), findsOneWidget);
      expect(find.text('Status: Pending'), findsOneWidget);

      await tester.tap(find.text('Upload'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Failed to upload'), findsWidgets);
      expect(find.text('Status: Pending'), findsOneWidget);
      expect(find.text('File Attached'), findsNothing);
      expect(failingDraftProvider.draft!.documentStoragePaths, isEmpty);
    });
  });
}
