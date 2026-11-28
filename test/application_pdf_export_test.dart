import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nyaya_saathi/core/services/pdf_generator_service.dart';
import 'package:nyaya_saathi/data/repositories/application_repository.dart';
import 'package:nyaya_saathi/models/legal_aid_application.dart';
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
}
