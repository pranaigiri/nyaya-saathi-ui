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
import 'package:nyaya_saathi/models/supporting_document.dart';
import 'package:nyaya_saathi/models/taluka.dart';
import 'package:nyaya_saathi/data/models/district.dart';
import 'package:nyaya_saathi/data/models/gender_option.dart';
import 'package:nyaya_saathi/providers/apply_data_provider.dart';
import 'package:nyaya_saathi/providers/draft_provider.dart';
import 'package:nyaya_saathi/screens/apply_flow/step4_document_upload_screen.dart';

class _FailingUploadApplicationRepository extends ApplicationRepository {
  @override
  Future<String> uploadSupportingDocument({
    required String draftUuid,
    required SupportingDocument document,
    required Uint8List bytes,
    void Function(double progress)? onProgress,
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
  List<String>? lastAllowedExtensions;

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
    lastAllowedExtensions = allowedExtensions;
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
      expect(find.text('Status: Pending'), findsNWidgets(2));

      await tester.tap(find.text('Upload').first);
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();

      expect(find.textContaining('Unsupported or invalid image file'), findsWidgets);
      expect(find.text('Status: Pending'), findsNWidgets(2));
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

      await tester.tap(find.text('Upload').first);
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();

      expect(find.text('File Attached'), findsOneWidget);
      expect(localDraftProvider.draft!.supportingDocuments, hasLength(1));
      expect(localStore.files, hasLength(1));
    });

    testWidgets('shows live 5-file counter and Other section even when required list is empty', (tester) async {
      final image = img.Image(width: 100, height: 100);
      img.fill(image, color: img.ColorRgb8(10, 120, 40));
      final validJpeg = Uint8List.fromList(img.encodeJpg(image, quality: 90));

      FilePicker.platform = _FakeFilePicker(
        bytesToReturn: validJpeg,
        fileName: 'extra_note.jpg',
      );

      final localStore = _InMemoryLocalDocumentStore();
      final localDraftProvider = DraftProvider(
        appRepo: _FailingUploadApplicationRepository(),
        documentStore: localStore,
      );
      localDraftProvider.setApplyDataProvider(applyDataProvider);
      await localDraftProvider.startNewDraft();

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ApplyDataProvider>.value(value: applyDataProvider),
            ChangeNotifierProvider<DraftProvider>.value(value: localDraftProvider),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Step4DocumentUploadScreen(onNext: () {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('0 / 5 attached'), findsOneWidget);
      expect(find.text('Other / Additional Documents'), findsOneWidget);

      await tester.tap(find.text('Upload'));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();

      expect(find.text('1 / 5 attached'), findsOneWidget);
      expect(localDraftProvider.documentsForCode(DraftProvider.otherDocumentCode), hasLength(1));
    });

    testWidgets('supports multi-file grouping, individual removal, and 5-file cap in UI', (tester) async {
      final image = img.Image(width: 100, height: 100);
      img.fill(image, color: img.ColorRgb8(180, 90, 20));
      final validJpeg = Uint8List.fromList(img.encodeJpg(image, quality: 90));

      FilePicker.platform = _FakeFilePicker(
        bytesToReturn: validJpeg,
        fileName: 'id_front.jpg',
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
              body: Step4DocumentUploadScreen(onNext: () {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Attach 2 files to Identity Proof
      await tester.tap(find.text('Upload').first);
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();

      FilePicker.platform = _FakeFilePicker(
        bytesToReturn: validJpeg,
        fileName: 'id_back.jpg',
      );
      await tester.tap(find.text('Upload').first);
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();

      expect(find.text('2 Files Attached'), findsOneWidget);
      expect(find.text('2 / 5 attached'), findsOneWidget);
      expect(find.text('id_front.jpg'), findsOneWidget);
      expect(find.text('id_back.jpg'), findsOneWidget);

      // Scroll down so the Other tile is clearly above the bottom button bar
      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pumpAndSettle();

      // Attach 3 more files to reach the 5-file cap
      for (var i = 0; i < 3; i++) {
        FilePicker.platform = _FakeFilePicker(
          bytesToReturn: validJpeg,
          fileName: 'extra_$i.jpg',
        );
        final otherUploadBtn = find.text('Upload').last;
        await tester.tap(otherUploadBtn);
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
        await tester.pumpAndSettle();
        await tester.drag(find.byType(ListView), const Offset(0, -100));
        await tester.pumpAndSettle();
      }

      // Scroll back up to verify the live counter at the top
      await tester.drag(find.byType(ListView), const Offset(0, 600));
      await tester.pumpAndSettle();

      expect(find.text('5 / 5 attached'), findsOneWidget);
      expect(localDraftProvider.isDocumentCapReached, isTrue);

      // Tapping Upload when capped does nothing (button is disabled)
      final uploadBtn = tester.widget<ElevatedButton>(
        find.ancestor(
          of: find.text('Upload').first,
          matching: find.byType(ElevatedButton),
        ),
      );
      expect(uploadBtn.onPressed, isNull);

      // Remove one individual file and verify slot is freed
      final deleteBtn = find.byTooltip('Remove Document').first;
      await tester.ensureVisible(deleteBtn);
      await tester.tap(deleteBtn);
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, 600));
      await tester.pumpAndSettle();

      expect(find.text('4 / 5 attached'), findsOneWidget);
      expect(localStore.files, hasLength(4));
      expect(localDraftProvider.isDocumentCapReached, isFalse);
    });

    testWidgets('uploads valid PDF, preserves application/pdf metadata, and shows PDF preview', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final localStore = _InMemoryLocalDocumentStore();
      final pdfBytes = Uint8List.fromList('%PDF-1.4\n%valid pdf\n%%EOF'.codeUnits);
      final fakePicker = _FakeFilePicker(
        bytesToReturn: pdfBytes,
        fileName: 'income_proof.pdf',
      );
      FilePicker.platform = fakePicker;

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
              body: Step4DocumentUploadScreen(onNext: () {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Upload').first);
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();

      expect(fakePicker.lastAllowedExtensions, contains('pdf'));
      expect(find.text('income_proof.pdf'), findsOneWidget);
      expect(localDraftProvider.draft!.supportingDocuments, hasLength(1));
      final attached = localDraftProvider.draft!.supportingDocuments.first;
      expect(attached.mimeType, equals('application/pdf'));
      expect(attached.fileSizeInBytes, equals(pdfBytes.length));

      await tester.tap(find.byTooltip('View').first);
      await tester.pumpAndSettle();

      expect(find.text('PDF Document Attached'), findsOneWidget);
      expect(find.text('Unable to render image preview'), findsNothing);
    });

    testWidgets('rejects spoofed .pdf and > 5 MB PDF with clear SnackBar errors', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final localStore = _InMemoryLocalDocumentStore();
      FilePicker.platform = _FakeFilePicker(
        bytesToReturn: Uint8List.fromList([0x47, 0x49, 0x46, 0x38, 0x39, 0x61]),
        fileName: 'spoofed.pdf',
      );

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
              body: Step4DocumentUploadScreen(onNext: () {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Upload').first);
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pumpAndSettle();

      expect(find.textContaining('valid PDF'), findsWidgets);
      expect(localDraftProvider.draft!.supportingDocuments, isEmpty);
      expect(localStore.files, isEmpty);

      // Now try a > 5 MB PDF
      final oversizedPdf = Uint8List(5 * 1024 * 1024 + 1);
      oversizedPdf.setRange(0, 5, '%PDF-'.codeUnits);
      FilePicker.platform = _FakeFilePicker(
        bytesToReturn: oversizedPdf,
        fileName: 'too_big.pdf',
      );

      await tester.tap(find.text('Upload').first);
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pumpAndSettle();

      expect(find.textContaining('5 MB'), findsWidgets);
      expect(localDraftProvider.draft!.supportingDocuments, isEmpty);
      expect(localStore.files, isEmpty);
    });
  });
}
