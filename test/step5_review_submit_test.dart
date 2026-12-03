import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nyaya_saathi/core/services/local_document_store.dart';
import 'package:nyaya_saathi/data/repositories/application_repository.dart';
import 'package:nyaya_saathi/data/repositories/local_apply_repository.dart';
import 'package:nyaya_saathi/models/draft_application_model.dart';
import 'package:nyaya_saathi/models/legal_aid_application.dart';
import 'package:nyaya_saathi/models/supporting_document.dart';
import 'package:nyaya_saathi/providers/apply_data_provider.dart';
import 'package:nyaya_saathi/providers/auth_provider.dart';
import 'package:nyaya_saathi/providers/draft_provider.dart';
import 'package:nyaya_saathi/screens/apply_flow/application_success_screen.dart';
import 'package:nyaya_saathi/screens/apply_flow/step5_review_submit_screen.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeAuthProvider extends AuthProvider {
  @override
  bool get isAuthenticated => false;

  @override
  User? get currentUser => null;
}

class _InMemoryDocumentStore implements LocalDocumentStore {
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

class _Step5MockRepo extends ApplicationRepository {
  final Set<String> failDocIds = {};
  final List<String> uploadCalls = [];

  @override
  Future<String> uploadSupportingDocument({
    required String draftUuid,
    required SupportingDocument document,
    required Uint8List bytes,
    void Function(double progress)? onProgress,
  }) async {
    uploadCalls.add(document.id);
    onProgress?.call(0.5);
    if (failDocIds.contains(document.id)) {
      throw Exception('Connection lost');
    }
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
  }) async {
    return LegalAidApplication(
      id: 'app-id-1',
      trackingNumber: 'SLSA-2026-7777',
      applicantPhoneNumber: draft.phone,
      applicantFullName: draft.fullName,
      categoryId: draft.categoryId,
      caseTypeId: draft.caseTypeId,
      applicantDistrictId: draft.districtId,
      status: 'SUBMITTED',
      createdAt: '2026-12-02T10:00:00Z',
      updatedAt: '2026-12-02T10:00:00Z',
    );
  }
}

Uint8List _sampleJpeg() {
  final image = img.Image(width: 80, height: 80);
  img.fill(image, color: img.ColorRgb8(20, 60, 120));
  return Uint8List.fromList(img.encodeJpg(image, quality: 80));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Step 5 shows attached supporting documents, inline Retry on failure, and submits cleanly', (tester) async {
    final store = _InMemoryDocumentStore();
    final repo = _Step5MockRepo();
    final applyDataProvider = ApplyDataProvider(LocalApplyRepository());
    final draftProvider = DraftProvider(appRepo: repo, documentStore: store);
    draftProvider.setApplyDataProvider(applyDataProvider);

    await tester.runAsync(() async {
      await draftProvider.startNewDraft();
      await draftProvider.updateCategory('cat-1', 'CAT_GENERAL', 'General');
      await draftProvider.updateApplicantDetails(
        fullName: 'Sonam Wangchuk',
        gender: 'Male',
        villageTown: 'Gangtok',
        districtId: 'dist-1',
        districtName: 'Gangtok',
        email: 'sonam@example.com',
        phone: '9876543210',
      );
      await draftProvider.attachDocument('IDENTIFICATION_DOCUMENT', 'voter.jpg', _sampleJpeg());
      await draftProvider.attachDocument(
        'OTHER',
        'court_notice.pdf',
        Uint8List.fromList('%PDF-1.4\n%content\n%%EOF'.codeUnits),
      );
    });

    final secondDoc = draftProvider.draft!.supportingDocuments[1];
    repo.failDocIds.add(secondDoc.id);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>(create: (_) => _FakeAuthProvider()),
          ChangeNotifierProvider<ApplyDataProvider>.value(value: applyDataProvider),
          ChangeNotifierProvider<DraftProvider>.value(value: draftProvider),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Step5ReviewSubmitScreen(onBack: () {}),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.scrollUntilVisible(find.text('voter.jpg'), 200);
    expect(find.text('voter.jpg'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('court_notice.pdf'), 200);
    expect(find.text('court_notice.pdf'), findsOneWidget);

    // Accept declaration and tap Submit
    await tester.scrollUntilVisible(find.byType(Checkbox), 200);
    await tester.tap(find.byType(Checkbox));
    await tester.pump();

    final submitFinder = find.byType(ElevatedButton);
    await tester.tap(submitFinder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Scroll back up to verify document statuses
    await tester.scrollUntilVisible(
      find.text('voter.jpg'),
      -200,
    );
    expect(find.text('Uploaded ✓'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Sonam Wangchuk'), -200);
    expect(find.text('Sonam Wangchuk'), findsOneWidget);

    // Fix network and tap inline Retry
    repo.failDocIds.remove(secondDoc.id);
    repo.uploadCalls.clear();
    await tester.scrollUntilVisible(find.text('Retry'), 200);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(repo.uploadCalls, equals([secondDoc.id]));
    expect(find.text('Uploaded ✓'), findsNWidgets(2));
    expect(find.text('Retry'), findsNothing);

    // Dismiss SnackBar and tap Submit again -> navigates to success screen & cleans up draft
    ScaffoldMessenger.of(tester.element(submitFinder)).clearSnackBars();
    await tester.pumpAndSettle();
    await tester.tap(submitFinder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(ApplicationSuccessScreen), findsOneWidget);
    expect(draftProvider.draft, isNull);
    expect(store.files, isEmpty);
  });

  testWidgets(
    'Step 5 Preview / Download Application PDF generates A4 PDF with attached image and PDF pages',
    (tester) async {
      final store = _InMemoryDocumentStore();
      final repo = _Step5MockRepo();
      final applyDataProvider = ApplyDataProvider(LocalApplyRepository());
      final draftProvider = DraftProvider(appRepo: repo, documentStore: store);
      draftProvider.setApplyDataProvider(applyDataProvider);

      final pageImage = img.Image(width: 40, height: 60);
      img.fill(pageImage, color: img.ColorRgb8(230, 230, 230));
      final pagePng = Uint8List.fromList(img.encodePng(pageImage));

      await tester.runAsync(() async {
        await draftProvider.startNewDraft();
        await draftProvider.updateCategory('cat-1', 'CAT_GENERAL', 'General');
        await draftProvider.updateApplicantDetails(
          fullName: 'Sonam Wangchuk',
          gender: 'Male',
          villageTown: 'Gangtok',
          districtId: 'dist-1',
          districtName: 'Gangtok',
          email: 'sonam@example.com',
          phone: '9876543210',
        );
        await draftProvider.attachDocument(
          'IDENTIFICATION_DOCUMENT',
          'voter.jpg',
          _sampleJpeg(),
        );
        await draftProvider.attachDocument(
          'OTHER',
          'court_notice.pdf',
          Uint8List.fromList('%PDF-1.4\n%content\n%%EOF'.codeUnits),
        );
      });

      Uint8List? exportedBytes;
      String? exportedFilename;

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>(
              create: (_) => _FakeAuthProvider(),
            ),
            ChangeNotifierProvider<ApplyDataProvider>.value(
              value: applyDataProvider,
            ),
            ChangeNotifierProvider<DraftProvider>.value(value: draftProvider),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Step5ReviewSubmitScreen(
                onBack: () {},
                onPreviewApplicationPdf: (bytes, filename) async {
                  exportedBytes = bytes;
                  exportedFilename = filename;
                },
                pdfRasterizer: (pdfBytes, {double dpi = 72}) async* {
                  yield pagePng;
                  yield pagePng;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final previewBtn = find.byIcon(Icons.picture_as_pdf_outlined);
      await tester.scrollUntilVisible(previewBtn, 200);
      await tester.tap(previewBtn);
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();

      expect(exportedBytes, isNotNull);
      expect(ascii.decode(exportedBytes!.sublist(0, 5)), '%PDF-');
      expect(exportedFilename, startsWith('SLSA_Draft_'));
      final raw = latin1.decode(exportedBytes!);
      final match = RegExp(
        r'/Type\s*/Pages\b[^]*?/Count\s+(\d+)',
      ).firstMatch(raw);
      expect(int.parse(match!.group(1)!), 4);
    },
  );

  testWidgets(
    'Step 5 Preview / Download Application PDF surfaces export errors via SnackBar',
    (tester) async {
      final store = _InMemoryDocumentStore();
      final repo = _Step5MockRepo();
      final applyDataProvider = ApplyDataProvider(LocalApplyRepository());
      final draftProvider = DraftProvider(appRepo: repo, documentStore: store);
      draftProvider.setApplyDataProvider(applyDataProvider);

      await tester.runAsync(() async {
        await draftProvider.startNewDraft();
        await draftProvider.updateApplicantDetails(
          fullName: 'Sonam Wangchuk',
          gender: 'Male',
          villageTown: 'Gangtok',
          districtId: 'dist-1',
          districtName: 'Gangtok',
          email: '',
          phone: '9876543210',
        );
      });

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>(
              create: (_) => _FakeAuthProvider(),
            ),
            ChangeNotifierProvider<ApplyDataProvider>.value(
              value: applyDataProvider,
            ),
            ChangeNotifierProvider<DraftProvider>.value(value: draftProvider),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Step5ReviewSubmitScreen(
                onBack: () {},
                onPreviewApplicationPdf: (_, _) async {
                  throw Exception('Print service unavailable');
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final previewBtn = find.byIcon(Icons.picture_as_pdf_outlined);
      await tester.scrollUntilVisible(previewBtn, 200);
      await tester.tap(previewBtn);
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();

      expect(find.byType(SnackBar), findsOneWidget);
    },
  );
}
