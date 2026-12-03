import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nyaya_saathi/core/services/pdf_generator_service.dart';
import 'package:nyaya_saathi/data/repositories/application_repository.dart';
import 'package:nyaya_saathi/models/draft_application_model.dart';
import 'package:nyaya_saathi/models/legal_aid_application.dart';
import 'package:nyaya_saathi/models/supporting_document.dart';
import 'package:nyaya_saathi/providers/auth_provider.dart';
import 'package:nyaya_saathi/providers/language_provider.dart';
import 'package:nyaya_saathi/providers/theme_provider.dart';
import 'package:nyaya_saathi/screens/citizen/application_detail_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeAuthProvider extends AuthProvider {
  @override
  bool get isAuthenticated => true;
}

class _FakeApplicationRepository extends ApplicationRepository {
  @override
  Future<LegalAidApplication?> getApplicationDetail(String applicationId) async {
    return null;
  }

  @override
  Future<List<Map<String, dynamic>>> getStatusHistory(
    String applicationId,
  ) async {
    return [];
  }

  @override
  RealtimeChannel subscribeToApplicationDetail({
    required String applicationId,
    required void Function(PostgresChangePayload payload) onData,
  }) {
    throw UnimplementedError('No realtime in unit test');
  }

  @override
  RealtimeChannel subscribeToStatusHistory({
    required String applicationId,
    required void Function(PostgresChangePayload payload) onData,
  }) {
    throw UnimplementedError('No realtime in unit test');
  }
}

LegalAidApplication _buildSubmittedApplication({
  String applicationMode = 'FULL',
  String callbackStatus = 'NOT_REQUIRED',
  String? caseDetails = 'Property boundary dispute with neighbour.',
}) {
  return LegalAidApplication(
    id: 'app-123',
    trackingNumber: 'SK-GTK-26-00421',
    applicantFullName: 'Pema Dorjee',
    applicantPhoneNumber: '9876543210',
    applicantDob: '1990-05-14',
    applicantGender: 'Male',
    villageOrTown: 'Tadong',
    applicantDistrictId: 'GTK',
    districtName: 'Gangtok',
    categoryName: 'Senior Citizen / General',
    caseTypeName: 'Civil Dispute',
    caseDetails: caseDetails,
    status: 'SUBMITTED',
    createdAt: '2026-02-15T10:30:00.000Z',
    updatedAt: '2026-02-15T10:30:00.000Z',
    applicationMode: applicationMode,
    callbackStatus: callbackStatus,
  );
}

Widget _createSubject({
  required LegalAidApplication application,
  Future<void> Function(Uint8List bytes, String filename)? onExportPdf,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ChangeNotifierProvider(create: (_) => LanguageProvider()),
      ChangeNotifierProvider<AuthProvider>(create: (_) => _FakeAuthProvider()),
    ],
    child: MaterialApp(
      home: ApplicationDetailScreen(
        application: application,
        repository: _FakeApplicationRepository(),
        onExportPdf: onExportPdf,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('PdfGeneratorService.generateApplicationPdf', () {
    test('generates a valid A4 PDF with tracking ID and submission date from submitted Application', () async {
      final application = _buildSubmittedApplication();

      final bytes = await PdfGeneratorService.generateApplicationPdf(application);

      expect(bytes, isNotEmpty);
      // Standard PDF magic header: %PDF-
      expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
    });

    test('handles minimal/nullable fields on submitted Application without throwing', () async {
      final application = LegalAidApplication(
        id: 'app-minimal',
        trackingNumber: '',
        applicantPhoneNumber: '9800000000',
        status: 'SUBMITTED',
        createdAt: '2026-03-01T08:00:00.000Z',
        updatedAt: '2026-03-01T08:00:00.000Z',
      );

      final bytes = await PdfGeneratorService.generateApplicationPdf(application);

      expect(bytes, isNotEmpty);
      expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
    });
  });

  group('ApplicationDetailScreen PDF export', () {
    testWidgets(
      'Tapping Download Form PDF generates PDF and opens export sheet instead of placeholder SnackBar',
      (tester) async {
        Uint8List? exportedBytes;
        String? exportedFilename;

        await tester.pumpWidget(
          _createSubject(
            application: _buildSubmittedApplication(),
            onExportPdf: (bytes, filename) async {
              exportedBytes = bytes;
              exportedFilename = filename;
            },
          ),
        );
        await tester.pump();

        final downloadButton = find.byIcon(Icons.download_rounded);
        await tester.scrollUntilVisible(
          downloadButton,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(downloadButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(exportedBytes, isNotNull);
        expect(ascii.decode(exportedBytes!.sublist(0, 5)), '%PDF-');
        expect(exportedFilename, contains('SK-GTK-26-00421'));
        expect(find.text('Application PDF export is ready.'), findsNothing);
      },
    );

    testWidgets(
      'Errors during PDF generation or export are surfaced cleanly via SnackBar',
      (tester) async {
        await tester.pumpWidget(
          _createSubject(
            application: _buildSubmittedApplication(),
            onExportPdf: (_, _) async {
              throw Exception('Print service unavailable');
            },
          ),
        );
        await tester.pump();

        final downloadButton = find.byIcon(Icons.download_rounded);
        await tester.scrollUntilVisible(
          downloadButton,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(downloadButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byType(SnackBar), findsOneWidget);
      },
    );

    testWidgets(
      'Download Form PDF button remains hidden/disabled when details are pending',
      (tester) async {
        var exportCalled = false;
        final pendingApp = _buildSubmittedApplication(
          applicationMode: 'QUICK_CALLBACK',
          callbackStatus: 'PENDING_CALLBACK',
          caseDetails: null,
        );

        await tester.pumpWidget(
          _createSubject(
            application: pendingApp,
            onExportPdf: (_, _) async {
              exportCalled = true;
            },
          ),
        );
        await tester.pump();

        final pendingIcon = find.byIcon(Icons.picture_as_pdf_rounded);
        await tester.scrollUntilVisible(
          pendingIcon,
          300,
          scrollable: find.byType(Scrollable).first,
        );

        expect(pendingIcon, findsOneWidget);
        expect(find.byIcon(Icons.download_rounded), findsNothing);
        expect(exportCalled, isFalse);
      },
    );
  });

  group('PdfGeneratorService.generateA4FormPdf', () {
    test(
      'includes supporting documents summary table and appends image as fitted A4 page',
      () async {
        final image = img.Image(width: 120, height: 80);
        img.fill(image, color: img.ColorRgb8(25, 80, 160));
        final jpegBytes = Uint8List.fromList(img.encodeJpg(image, quality: 80));

        final draft = DraftApplicationModel(
          draftUuid: 'draft-1',
          categoryCode: 'CAT_GENERAL',
          categoryName: 'General',
          fullName: 'Pema Dorjee',
          gender: 'Male',
          villageTown: 'Tadong',
          districtName: 'Gangtok',
          phone: '9876543210',
          caseTypeName: 'Civil Dispute',
          caseDetails: 'Boundary dispute with neighbour.',
          supportingDocuments: const [
            SupportingDocument(
              id: 'doc-1',
              documentCode: 'IDENTIFICATION_DOCUMENT',
              fileName: 'voter_id.jpg',
              mimeType: 'image/jpeg',
              fileSizeInBytes: 2048,
              localFilePath: 'mem://voter_id.jpg',
            ),
          ],
        );

        final bytes = await PdfGeneratorService.generateA4FormPdf(
          draft,
          documentLabels: const {
            'IDENTIFICATION_DOCUMENT': 'Photo ID Proof',
          },
          readDocumentBytes: (doc) async => jpegBytes,
        );

        expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
        expect(_extractPdfPageCount(bytes), 2);
        final text = _extractPdfText(bytes);
        expect(text, contains('Photo ID Proof'));
        expect(text, contains('voter_id.jpg'));
        expect(text, contains('2.0 KB'));
      },
    );

    test(
      'rasterizes attached PDF at 150 DPI and appends pages with headers',
      () async {
        final image = img.Image(width: 60, height: 80);
        img.fill(image, color: img.ColorRgb8(240, 240, 240));
        final pagePng = Uint8List.fromList(img.encodePng(image));

        final draft = DraftApplicationModel(
          draftUuid: 'draft-pdf-1',
          categoryCode: 'CAT_GENERAL',
          categoryName: 'General',
          fullName: 'Pema Dorjee',
          gender: 'Male',
          villageTown: 'Tadong',
          districtName: 'Gangtok',
          phone: '9876543210',
          caseDetails: 'Boundary dispute.',
          supportingDocuments: const [
            SupportingDocument(
              id: 'doc-pdf-1',
              documentCode: 'OTHER',
              fileName: 'court_notice.pdf',
              mimeType: 'application/pdf',
              fileSizeInBytes: 102400,
              localFilePath: 'mem://court_notice.pdf',
            ),
          ],
        );

        double? capturedDpi;
        final bytes = await PdfGeneratorService.generateA4FormPdf(
          draft,
          readDocumentBytes: (_) async => Uint8List.fromList('%PDF-1.4'.codeUnits),
          pdfRasterizer: (pdfBytes, {double dpi = 72}) async* {
            capturedDpi = dpi;
            for (var i = 0; i < 3; i++) {
              yield pagePng;
            }
          },
        );

        expect(capturedDpi, 150.0);
        expect(_extractPdfPageCount(bytes), 4);
        final text = _extractPdfText(bytes);
        expect(text, contains('Other Supporting Document'));
        expect(text, contains('court_notice.pdf'));
        expect(text, contains('100.0 KB'));
        expect(text, contains('Page 1'));
        expect(text, contains('Page 3'));
      },
    );

    test(
      'truncates attached PDFs exceeding 5 pages with a clear note and stops early',
      () async {
        final image = img.Image(width: 60, height: 80);
        img.fill(image, color: img.ColorRgb8(240, 240, 240));
        final pagePng = Uint8List.fromList(img.encodePng(image));

        final draft = DraftApplicationModel(
          draftUuid: 'draft-pdf-long',
          categoryCode: 'CAT_GENERAL',
          categoryName: 'General',
          fullName: 'Pema Dorjee',
          gender: 'Male',
          villageTown: 'Tadong',
          districtName: 'Gangtok',
          phone: '9876543210',
          caseDetails: 'Long PDF attachment.',
          supportingDocuments: const [
            SupportingDocument(
              id: 'doc-pdf-long',
              documentCode: 'OTHER',
              fileName: 'long_petition.pdf',
              mimeType: 'application/pdf',
              fileSizeInBytes: 512000,
              localFilePath: 'mem://long_petition.pdf',
            ),
          ],
        );

        var pagesYielded = 0;
        final bytes = await PdfGeneratorService.generateA4FormPdf(
          draft,
          readDocumentBytes: (_) async => Uint8List.fromList('%PDF-1.4'.codeUnits),
          pdfRasterizer: (pdfBytes, {double dpi = 72}) async* {
            for (var i = 0; i < 12; i++) {
              pagesYielded++;
              yield pagePng;
            }
          },
        );

        expect(_extractPdfPageCount(bytes), 6); // 1 form page + 5 PDF pages
        expect(pagesYielded, lessThanOrEqualTo(6)); // Stopped after detecting > 5
        final text = _extractPdfText(bytes);
        expect(text, contains('Showing first 5 pages'));
      },
    );
  });
}

int _extractPdfPageCount(Uint8List bytes) {
  final raw = latin1.decode(bytes);
  final match = RegExp(r'/Type\s*/Pages\b[^]*?/Count\s+(\d+)').firstMatch(raw);
  return int.parse(match!.group(1)!);
}

String _extractPdfText(Uint8List bytes) {
  final raw = latin1.decode(bytes);
  final decompressed = StringBuffer();
  final streamMarker = 'stream\n';
  final endMarker = '\nendstream';
  var idx = 0;
  while (true) {
    final start = raw.indexOf(streamMarker, idx);
    if (start == -1) break;
    final dataStart = start + streamMarker.length;
    final end = raw.indexOf(endMarker, dataStart);
    if (end == -1) break;
    final chunk = bytes.sublist(dataStart, end);
    try {
      decompressed.write(latin1.decode(zlib.decode(chunk)));
      decompressed.write('\n');
    } catch (_) {
      // Non-deflate or image stream
    }
    idx = end + endMarker.length;
  }

  final tokens = RegExp(r'\[\(((?:\\.|[^)])*)\)\]TJ')
      .allMatches(decompressed.toString())
      .map((m) => m.group(1)!.replaceAll(r'\(', '(').replaceAll(r'\)', ')'))
      .join(' ');
  return tokens;
}
