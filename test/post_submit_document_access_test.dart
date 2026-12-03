import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:nyaya_saathi/core/services/pdf_generator_service.dart';
import 'package:nyaya_saathi/data/repositories/application_repository.dart';
import 'package:nyaya_saathi/models/advocate.dart';
import 'package:nyaya_saathi/models/legal_aid_application.dart';
import 'package:nyaya_saathi/models/supporting_document.dart';
import 'package:nyaya_saathi/providers/auth_provider.dart';
import 'package:nyaya_saathi/providers/language_provider.dart';
import 'package:nyaya_saathi/providers/theme_provider.dart';
import 'package:nyaya_saathi/screens/citizen/application_detail_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  group('SupportingDocument & LegalAidApplication document metadata parsing', () {
    test('parses authenticated application_document with document_master metadata', () {
      final doc = SupportingDocument.fromJson({
        'id': 'doc-uuid-1',
        'document_id': 'master-uuid-1',
        'file_url': 'draft-uploads/dev-1/file-1.pdf',
        'file_name': 'aadhaar_card.pdf',
        'file_size_in_bytes': 245760,
        'is_verified': true,
        'uploaded_at': '2026-12-01T10:00:00Z',
        'document_master': {
          'document_code': 'ID_PROOF',
          'document_name': 'Aadhaar / Identity Proof',
        },
      });

      expect(doc.id, 'doc-uuid-1');
      expect(doc.documentCode, 'ID_PROOF');
      expect(doc.documentName, 'Aadhaar / Identity Proof');
      expect(doc.fileName, 'aadhaar_card.pdf');
      expect(doc.mimeType, 'application/pdf');
      expect(doc.fileSizeInBytes, 245760);
      expect(doc.remoteStoragePath, 'draft-uploads/dev-1/file-1.pdf');
      expect(doc.isVerified, isTrue);
      expect(doc.uploadedAt, '2026-12-01T10:00:00Z');
      expect(doc.isMasked, isFalse);
      expect(doc.isUploaded, isTrue);
    });

    test('parses masked tracking document without storage path or signed URL', () {
      final doc = SupportingDocument.fromJson({
        'id': 'doc-uuid-2',
        'document_code': 'INCOME_CERT',
        'document_name': 'Income Certificate',
        'is_verified': false,
        'uploaded_at': '2026-12-01T10:05:00Z',
        'is_masked': true,
        'file_url': 'should-be-ignored-if-masked',
        'signed_url': 'should-be-ignored-if-masked',
      });

      expect(doc.id, 'doc-uuid-2');
      expect(doc.documentCode, 'INCOME_CERT');
      expect(doc.documentName, 'Income Certificate');
      expect(doc.isMasked, isTrue);
      expect(doc.remoteStoragePath, isNull);
      expect(doc.signedUrl, isNull);
      expect(doc.isVerified, isFalse);
    });

    test('LegalAidApplication.fromJson loads supporting_documents and documents_masked flag', () {
      final app = LegalAidApplication.fromJson({
        'id': 'app-1',
        'tracking_number': 'SK-GTK-26-00001',
        'applicant_phone_number': '9876543210',
        'status': 'SUBMITTED',
        'created_at': '2026-12-01T10:00:00Z',
        'updated_at': '2026-12-01T10:00:00Z',
        'documents_masked': false,
        'application_document': [
          {
            'id': 'doc-1',
            'file_url': 'draft-uploads/d/f.jpg',
            'file_name': 'photo.jpg',
            'file_size_in_bytes': 102400,
            'is_verified': false,
            'document_master': {
              'document_code': 'ID_PROOF',
              'document_name': 'Identity Proof',
            },
          },
        ],
      });

      expect(app.isDocumentsMasked, isFalse);
      expect(app.supportingDocuments, hasLength(1));
      expect(app.supportingDocuments.first.documentCode, 'ID_PROOF');
      expect(app.supportingDocuments.first.remoteStoragePath, 'draft-uploads/d/f.jpg');
    });

    test('LegalAidApplication.fromJson marks application masked when tracking payload sets documents_masked', () {
      final app = LegalAidApplication.fromJson({
        'id': 'app-2',
        'tracking_number': 'SK-GTK-26-00002',
        'applicant_phone_number': '98******10',
        'status': 'SUBMITTED',
        'created_at': '2026-12-01T10:00:00Z',
        'updated_at': '2026-12-01T10:00:00Z',
        'documents_masked': true,
        'supporting_documents': [
          {
            'id': 'doc-2',
            'document_code': 'ID_PROOF',
            'document_name': 'Identity Proof',
            'is_verified': true,
            'is_masked': true,
          },
        ],
      });

      expect(app.isDocumentsMasked, isTrue);
      expect(app.supportingDocuments, hasLength(1));
      expect(app.supportingDocuments.first.isMasked, isTrue);
      expect(app.supportingDocuments.first.remoteStoragePath, isNull);
    });
  });

  group('ApplicationRepository.getSignedDocumentUrls', () {
    test('returns SupportingDocuments with short-lived signedUrl from edge function', () async {
      final repo = _StubSignedUrlRepository(
        response: {
          'application_id': 'app-1',
          'expires_in': 120,
          'documents': [
            {
              'id': 'doc-1',
              'document_code': 'ID_PROOF',
              'document_name': 'Identity Proof',
              'file_name': 'aadhaar.pdf',
              'file_size_in_bytes': 12345,
              'is_verified': true,
              'uploaded_at': '2026-12-01T10:00:00Z',
              'signed_url': 'https://example.supabase.co/storage/v1/object/sign/legal-documents/file.pdf?token=abc',
              'is_masked': false,
            },
          ],
        },
      );

      final docs = await repo.getSignedDocumentUrls('app-1');

      expect(repo.lastBody, {'application_id': 'app-1'});
      expect(docs, hasLength(1));
      expect(docs.first.signedUrl, contains('token=abc'));
      expect(docs.first.isPdf, isTrue);
      expect(docs.first.isMasked, isFalse);
    });

    test('throws ApplicationException when edge function returns FORBIDDEN or UNAUTHORIZED', () async {
      final repo = _StubSignedUrlRepository(
        response: {
          'error': 'FORBIDDEN',
          'message': 'You are not authorized to access documents for this application.',
        },
      );

      expect(
        () => repo.getSignedDocumentUrls('app-1'),
        throwsA(
          isA<ApplicationException>().having(
            (e) => e.code,
            'code',
            'FORBIDDEN',
          ),
        ),
      );
    });

    test(
      'maps FunctionException 401/403/404/500 proxy failures to distinct user-facing messages',
      () async {
        final cases = <({int status, String expectedCode, Object? details})>[
          (status: 401, expectedCode: 'UNAUTHORIZED', details: {'error': 'UNAUTHORIZED'}),
          (status: 403, expectedCode: 'FORBIDDEN', details: null),
          (status: 404, expectedCode: 'NOT_FOUND', details: '{"error":"NOT_FOUND"}'),
          (status: 500, expectedCode: 'TRY_AGAIN', details: null),
        ];

        final messages = <String>{};
        for (final c in cases) {
          final repo = _ThrowingSignedUrlRepository(
            FunctionException(status: c.status, details: c.details),
          );
          try {
            await repo.getSignedDocumentUrls('app-1');
            fail('Expected ApplicationException for status ${c.status}');
          } on ApplicationException catch (e) {
            expect(e.code, c.expectedCode);
            expect(e.message.trim(), isNotEmpty);
            messages.add(e.message);
          }
        }

        expect(messages, hasLength(4));
      },
    );
  });

  group('ApplicationRepository.downloadDocumentBytes (cross-platform HTTP)', () {
    test('downloads bytes via injected http.Client on 200 OK', () async {
      final expectedBytes = Uint8List.fromList([1, 2, 3, 4, 5]);
      final mockClient = MockClient((request) async {
        expect(
          request.url.toString(),
          'https://example.supabase.co/storage/v1/object/sign/legal-documents/doc.pdf?token=xyz',
        );
        return http.Response.bytes(expectedBytes, 200);
      });

      final repo = ApplicationRepository(httpClient: mockClient);
      final bytes = await repo.downloadDocumentBytes(
        'https://example.supabase.co/storage/v1/object/sign/legal-documents/doc.pdf?token=xyz',
      );

      expect(bytes, expectedBytes);
    });

    test('returns null on non-2xx HTTP status or invalid URL', () async {
      var called = false;
      final mockClient = MockClient((_) async {
        called = true;
        return http.Response('Forbidden', 403);
      });

      final repo = ApplicationRepository(httpClient: mockClient);
      expect(await repo.downloadDocumentBytes('not-a-valid-url'), isNull);
      expect(called, isFalse);

      expect(
        await repo.downloadDocumentBytes('https://example.supabase.co/doc.pdf'),
        isNull,
      );
      expect(called, isTrue);
    });
  });

  group('PdfGeneratorService.generateApplicationPdf with supporting documents & masking', () {
    test('includes supporting documents table and appends supporting document pages when unmasked', () async {
      final image = img.Image(width: 80, height: 60);
      img.fill(image, color: img.ColorRgb8(20, 100, 180));
      final jpegBytes = Uint8List.fromList(img.encodeJpg(image));

      final app = LegalAidApplication(
        id: 'app-pdf-1',
        trackingNumber: 'SK-GTK-26-00900',
        applicantFullName: 'Pema Dorjee',
        applicantPhoneNumber: '9876543210',
        status: 'SUBMITTED',
        createdAt: '2026-12-01T10:00:00Z',
        updatedAt: '2026-12-01T10:00:00Z',
        isDocumentsMasked: false,
        supportingDocuments: const [
          SupportingDocument(
            id: 'doc-1',
            documentCode: 'ID_PROOF',
            documentName: 'Photo ID Proof',
            fileName: 'voter_id.jpg',
            mimeType: 'image/jpeg',
            fileSizeInBytes: 4096,
            localFilePath: '',
            remoteStoragePath: 'draft-uploads/d/f.jpg',
          ),
        ],
      );

      final bytes = await PdfGeneratorService.generateApplicationPdf(
        app,
        readDocumentBytes: (_) async => jpegBytes,
      );

      expect(_extractPdfPageCount(bytes), 2);
      final text = _extractPdfText(bytes);
      expect(text, contains('Photo ID Proof'));
      expect(text, contains('voter_id.jpg'));
    });

    test('omits supporting document pages and skips readDocumentBytes when application is masked', () async {
      var readCalled = false;
      final app = LegalAidApplication(
        id: 'app-pdf-2',
        trackingNumber: 'SK-GTK-26-00901',
        applicantFullName: 'P***',
        applicantPhoneNumber: '98******10',
        status: 'SUBMITTED',
        createdAt: '2026-12-01T10:00:00Z',
        updatedAt: '2026-12-01T10:00:00Z',
        isDocumentsMasked: true,
        supportingDocuments: const [
          SupportingDocument(
            id: 'doc-masked-1',
            documentCode: 'ID_PROOF',
            documentName: 'Photo ID Proof',
            fileName: '',
            mimeType: 'image/jpeg',
            fileSizeInBytes: 0,
            localFilePath: '',
            isMasked: true,
          ),
        ],
      );

      final bytes = await PdfGeneratorService.generateApplicationPdf(
        app,
        readDocumentBytes: (_) async {
          readCalled = true;
          return Uint8List(0);
        },
      );

      expect(readCalled, isFalse);
      expect(_extractPdfPageCount(bytes), 1);
      final text = _extractPdfText(bytes);
      expect(text, contains('Sign in to view'));
    });
  });

  group('ApplicationDetailScreen Supporting Documents & PDF access', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets(
      'authenticated owner sees document metadata, View action, and exports PDF with attachments',
      (tester) async {
        final image = img.Image(width: 60, height: 60);
        img.fill(image, color: img.ColorRgb8(10, 90, 160));
        final jpegBytes = Uint8List.fromList(img.encodeJpg(image));

        final repo = _FakeDetailDocumentRepository(
          signedDocs: const [
            SupportingDocument(
              id: 'doc-1',
              documentCode: 'ID_PROOF',
              documentName: 'Photo ID Proof',
              fileName: 'voter_id.jpg',
              mimeType: 'image/jpeg',
              fileSizeInBytes: 4096,
              localFilePath: '',
              remoteStoragePath: 'draft-uploads/d/f.jpg',
              signedUrl: 'https://signed.example/voter_id.jpg',
            ),
          ],
          downloadedBytes: jpegBytes,
        );

        final app = LegalAidApplication(
          id: 'app-auth-1',
          trackingNumber: 'SK-GTK-26-00910',
          applicantFullName: 'Pema Dorjee',
          applicantPhoneNumber: '9876543210',
          status: 'SUBMITTED',
          createdAt: '2026-12-01T10:00:00Z',
          updatedAt: '2026-12-01T10:00:00Z',
          isDocumentsMasked: false,
          supportingDocuments: const [
            SupportingDocument(
              id: 'doc-1',
              documentCode: 'ID_PROOF',
              documentName: 'Photo ID Proof',
              fileName: 'voter_id.jpg',
              mimeType: 'image/jpeg',
              fileSizeInBytes: 4096,
              localFilePath: '',
              remoteStoragePath: 'draft-uploads/d/f.jpg',
            ),
          ],
        );

        Uint8List? exportedPdf;
        await tester.pumpWidget(
          _buildDetailTestWidget(
            application: app,
            isAuthenticated: true,
            repository: repo,
            onExportPdf: (bytes, _) async {
              exportedPdf = bytes;
            },
          ),
        );
        await tester.pump();

        expect(find.text('Photo ID Proof'), findsOneWidget);
        expect(find.textContaining('voter_id.jpg'), findsOneWidget);
        expect(find.text('View'), findsOneWidget);
        expect(find.text('Sign In'), findsNothing);

        final downloadBtn = find.byIcon(Icons.download_rounded);
        await tester.scrollUntilVisible(
          downloadBtn,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(downloadBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(repo.signedUrlCallCount, 1);
        expect(exportedPdf, isNotNull);
        expect(_extractPdfPageCount(exportedPdf!), 2);
      },
    );

    testWidgets(
      'unauthenticated/masked tracking hides raw previews, prompts sign in, and omits PDF attachments',
      (tester) async {
        final repo = _FakeDetailDocumentRepository(
          signedDocs: const [],
          downloadedBytes: Uint8List(0),
        );

        final app = LegalAidApplication(
          id: 'app-masked-1',
          trackingNumber: 'SK-GTK-26-00911',
          applicantFullName: 'P***',
          applicantPhoneNumber: '98******10',
          status: 'SUBMITTED',
          createdAt: '2026-12-01T10:00:00Z',
          updatedAt: '2026-12-01T10:00:00Z',
          isDocumentsMasked: true,
          supportingDocuments: const [
            SupportingDocument(
              id: 'doc-m-1',
              documentCode: 'INCOME_CERT',
              documentName: 'Income Certificate',
              fileName: '',
              mimeType: 'image/jpeg',
              fileSizeInBytes: 0,
              localFilePath: '',
              isMasked: true,
            ),
          ],
        );

        Uint8List? exportedPdf;
        await tester.pumpWidget(
          _buildDetailTestWidget(
            application: app,
            isAuthenticated: false,
            repository: repo,
            onExportPdf: (bytes, _) async {
              exportedPdf = bytes;
            },
          ),
        );
        await tester.pump();

        expect(find.text('Income Certificate'), findsOneWidget);
        expect(find.text('Uploaded'), findsOneWidget);
        expect(find.text('View'), findsNothing);
        expect(find.text('Sign In'), findsOneWidget);

        final downloadBtn = find.byIcon(Icons.download_rounded);
        await tester.scrollUntilVisible(
          downloadBtn,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(downloadBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(repo.signedUrlCallCount, 0);
        expect(exportedPdf, isNotNull);
        expect(_extractPdfPageCount(exportedPdf!), 1);
      },
    );

    testWidgets(
      'authenticated owner opening masked application with assigned advocate unmasks Supporting Documents',
      (tester) async {
        const assignedAdvocate = Advocate(
          id: 'adv-1',
          fullName: 'Tenzing Bhutia',
          enrollmentNumber: 'SK/2018/042',
          primaryPhoneNumber: '9876500001',
        );

        final maskedWithAdvocate = LegalAidApplication(
          id: 'app-adv-masked-1',
          trackingNumber: 'SK-GTK-26-00920',
          applicantFullName: 'Pema Dorjee',
          applicantPhoneNumber: '9876543210',
          status: 'ADVOCATE_ASSIGNED',
          assignedAdvocateId: 'adv-1',
          assignedAdvocateName: 'Tenzing Bhutia',
          assignedAdvocate: assignedAdvocate,
          createdAt: '2026-12-01T10:00:00Z',
          updatedAt: '2026-12-01T10:00:00Z',
          isDocumentsMasked: true,
          supportingDocuments: const [
            SupportingDocument(
              id: 'doc-1',
              documentCode: 'ID_PROOF',
              documentName: 'Photo ID Proof',
              fileName: '',
              mimeType: 'image/jpeg',
              fileSizeInBytes: 0,
              localFilePath: '',
              isMasked: true,
            ),
          ],
        );

        final unmaskedDetail = maskedWithAdvocate.copyWith(
          isDocumentsMasked: false,
          supportingDocuments: const [
            SupportingDocument(
              id: 'doc-1',
              documentCode: 'ID_PROOF',
              documentName: 'Photo ID Proof',
              fileName: 'voter_id.jpg',
              mimeType: 'image/jpeg',
              fileSizeInBytes: 4096,
              localFilePath: '',
              remoteStoragePath: 'draft-uploads/d/f.jpg',
              isMasked: false,
            ),
          ],
        );

        final repo = _FakeDetailDocumentRepository(
          signedDocs: const [],
          downloadedBytes: Uint8List(0),
          detailApplication: unmaskedDetail,
        );

        await tester.pumpWidget(
          _buildDetailTestWidget(
            application: maskedWithAdvocate,
            isAuthenticated: true,
            repository: repo,
            onExportPdf: (_, _) async {},
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text('Photo ID Proof'), findsOneWidget);
        expect(find.textContaining('voter_id.jpg'), findsOneWidget);
        expect(find.text('View'), findsOneWidget);
        expect(find.text('Uploaded'), findsNothing);
      },
    );

    testWidgets(
      'tapping View surfaces specific signed-URL proxy error message in SnackBar',
      (tester) async {
        final repo = _FakeDetailDocumentRepository(
          signedDocs: const [],
          downloadedBytes: Uint8List(0),
          signedUrlError: const ApplicationException(
            code: 'FORBIDDEN',
            message:
                'You are not authorized to access supporting documents for this application.',
          ),
        );

        final app = LegalAidApplication(
          id: 'app-err-1',
          trackingNumber: 'SK-GTK-26-00930',
          applicantFullName: 'Pema Dorjee',
          applicantPhoneNumber: '9876543210',
          status: 'SUBMITTED',
          createdAt: '2026-12-01T10:00:00Z',
          updatedAt: '2026-12-01T10:00:00Z',
          isDocumentsMasked: false,
          supportingDocuments: const [
            SupportingDocument(
              id: 'doc-1',
              documentCode: 'ID_PROOF',
              documentName: 'Photo ID Proof',
              fileName: 'voter_id.jpg',
              mimeType: 'image/jpeg',
              fileSizeInBytes: 4096,
              localFilePath: '',
              remoteStoragePath: 'draft-uploads/d/f.jpg',
            ),
          ],
        );

        await tester.pumpWidget(
          _buildDetailTestWidget(
            application: app,
            isAuthenticated: true,
            repository: repo,
            onExportPdf: (_, _) async {},
          ),
        );
        await tester.pump();

        await tester.scrollUntilVisible(
          find.text('View'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('View'));
        await tester.pump();

        expect(
          find.text(
            'You are not authorized to access supporting documents for this application.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'tapping Download Application PDF surfaces specific signed-URL proxy error message in SnackBar',
      (tester) async {
        final repo = _FakeDetailDocumentRepository(
          signedDocs: const [],
          downloadedBytes: Uint8List(0),
          signedUrlError: const ApplicationException(
            code: 'FORBIDDEN',
            message:
                'You are not authorized to access supporting documents for this application.',
          ),
        );

        var exportCalled = false;
        await _pumpAndTapExportPdf(
          tester,
          application: _buildUnmaskedApp(
            id: 'app-pdf-err-1',
            trackingNumber: 'SK-GTK-26-00931',
          ),
          repository: repo,
          onExportPdf: (_, _) async {
            exportCalled = true;
          },
        );

        expect(exportCalled, isFalse);
        expect(
          find.text(
            'You are not authorized to access supporting documents for this application.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'tapping Download Application PDF surfaces explicit error when a Supporting Document is missing a signed URL',
      (tester) async {
        final repo = _FakeDetailDocumentRepository(
          signedDocs: const [],
          downloadedBytes: Uint8List(0),
        );

        var exportCalled = false;
        await _pumpAndTapExportPdf(
          tester,
          application: _buildUnmaskedApp(
            id: 'app-pdf-err-2',
            trackingNumber: 'SK-GTK-26-00932',
          ),
          repository: repo,
          onExportPdf: (_, _) async {
            exportCalled = true;
          },
        );

        expect(exportCalled, isFalse);
        expect(
          find.text(
            'Unable to generate a signed download URL for Photo ID Proof.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'tapping Download Application PDF surfaces explicit error when Supporting Document byte download fails',
      (tester) async {
        final repo = _FakeDetailDocumentRepository(
          signedDocs: const [
            SupportingDocument(
              id: 'doc-1',
              documentCode: 'ID_PROOF',
              documentName: 'Photo ID Proof',
              fileName: 'voter_id.jpg',
              mimeType: 'image/jpeg',
              fileSizeInBytes: 4096,
              localFilePath: '',
              remoteStoragePath: 'draft-uploads/d/f.jpg',
              signedUrl: 'https://example.supabase.co/storage/v1/object/sign/legal-documents/f.jpg?token=abc',
            ),
          ],
          downloadedBytes: Uint8List(0),
        );

        var exportCalled = false;
        await _pumpAndTapExportPdf(
          tester,
          application: _buildUnmaskedApp(
            id: 'app-pdf-err-3',
            trackingNumber: 'SK-GTK-26-00933',
          ),
          repository: repo,
          onExportPdf: (_, _) async {
            exportCalled = true;
          },
        );

        expect(exportCalled, isFalse);
        expect(
          find.text(
            'Unable to download supporting document: Photo ID Proof.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'authenticated owner exports Application PDF embedding all fetched Supporting Documents',
      (tester) async {
        final image = img.Image(width: 80, height: 60);
        img.fill(image, color: img.ColorRgb8(20, 120, 180));
        final jpegBytes = Uint8List.fromList(img.encodeJpg(image));

        final repo = _FakeDetailDocumentRepository(
          signedDocs: const [
            SupportingDocument(
              id: 'doc-1',
              documentCode: 'ID_PROOF',
              documentName: 'Photo ID Proof',
              fileName: 'voter_id.jpg',
              mimeType: 'image/jpeg',
              fileSizeInBytes: 4096,
              localFilePath: '',
              remoteStoragePath: 'draft-uploads/d/f1.jpg',
              signedUrl: 'https://example.supabase.co/signed/f1.jpg',
            ),
            SupportingDocument(
              id: 'doc-2',
              documentCode: 'INCOME_CERT',
              documentName: 'Income Certificate',
              fileName: 'income.jpg',
              mimeType: 'image/jpeg',
              fileSizeInBytes: 2048,
              localFilePath: '',
              remoteStoragePath: 'draft-uploads/d/f2.jpg',
              signedUrl: 'https://example.supabase.co/signed/f2.jpg',
            ),
          ],
          downloadedBytes: jpegBytes,
        );

        Uint8List? exportedPdf;
        await _pumpAndTapExportPdf(
          tester,
          application: _buildUnmaskedApp(
            id: 'app-pdf-multi-1',
            trackingNumber: 'SK-GTK-26-00934',
            supportingDocuments: const [
              SupportingDocument(
                id: 'doc-1',
                documentCode: 'ID_PROOF',
                documentName: 'Photo ID Proof',
                fileName: 'voter_id.jpg',
                mimeType: 'image/jpeg',
                fileSizeInBytes: 4096,
                localFilePath: '',
                remoteStoragePath: 'draft-uploads/d/f1.jpg',
              ),
              SupportingDocument(
                id: 'doc-2',
                documentCode: 'INCOME_CERT',
                documentName: 'Income Certificate',
                fileName: 'income.jpg',
                mimeType: 'image/jpeg',
                fileSizeInBytes: 2048,
                localFilePath: '',
                remoteStoragePath: 'draft-uploads/d/f2.jpg',
              ),
            ],
          ),
          repository: repo,
          onExportPdf: (bytes, _) async {
            exportedPdf = bytes;
          },
        );

        expect(repo.signedUrlCallCount, 1);
        expect(exportedPdf, isNotNull);
        expect(_extractPdfPageCount(exportedPdf!), 3);
        final text = _extractPdfText(exportedPdf!);
        expect(text, contains('Photo ID Proof'));
        expect(text, contains('Income Certificate'));
      },
    );

    testWidgets(
      'background unmasking failure surfaces mapped ApplicationException message and allows retry recovery',
      (tester) async {
        final maskedApp = LegalAidApplication(
          id: 'app-unmask-err-1',
          trackingNumber: 'SK-GTK-26-00940',
          applicantFullName: 'Pema Dorjee',
          applicantPhoneNumber: '9876543210',
          status: 'SUBMITTED',
          createdAt: '2026-12-01T10:00:00Z',
          updatedAt: '2026-12-01T10:00:00Z',
          isDocumentsMasked: true,
          supportingDocuments: const [
            SupportingDocument(
              id: 'doc-1',
              documentCode: 'ID_PROOF',
              documentName: 'Photo ID Proof',
              fileName: '',
              mimeType: 'image/jpeg',
              fileSizeInBytes: 0,
              localFilePath: '',
              isMasked: true,
            ),
          ],
        );

        const mappedMessage =
            'Unable to load supporting documents right now. Please try again.';
        final repo = _FakeDetailDocumentRepository(
          signedDocs: const [
            SupportingDocument(
              id: 'doc-1',
              documentCode: 'ID_PROOF',
              documentName: 'Photo ID Proof',
              fileName: 'voter_id.jpg',
              mimeType: 'image/jpeg',
              fileSizeInBytes: 4096,
              localFilePath: '',
              remoteStoragePath: 'draft-uploads/d/f.jpg',
              signedUrl: 'https://example.supabase.co/signed/f.jpg',
              isMasked: false,
            ),
          ],
          downloadedBytes: Uint8List(0),
          signedUrlError: const ApplicationException(
            code: 'TRY_AGAIN',
            message: mappedMessage,
          ),
        );

        await tester.pumpWidget(
          _buildDetailTestWidget(
            application: maskedApp,
            isAuthenticated: true,
            repository: repo,
            onExportPdf: (_, _) async {},
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(repo.signedUrlCallCount, 1);
        expect(find.text(mappedMessage), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);
        expect(find.text('View'), findsNothing);

        // Clear the error so retry succeeds and unmasks Supporting Documents.
        repo.signedUrlError = null;
        await tester.scrollUntilVisible(
          find.text('Retry'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Retry'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(repo.signedUrlCallCount, 2);
        expect(find.text(mappedMessage), findsNothing);
        expect(find.text('Retry'), findsNothing);
        expect(find.text('View'), findsOneWidget);
        expect(find.textContaining('voter_id.jpg'), findsOneWidget);
      },
    );

    testWidgets(
      'background unmasking UNAUTHORIZED failure surfaces mapped message and Sign In action',
      (tester) async {
        final maskedApp = LegalAidApplication(
          id: 'app-unmask-unauth-1',
          trackingNumber: 'SK-GTK-26-00941',
          applicantFullName: 'Pema Dorjee',
          applicantPhoneNumber: '9876543210',
          status: 'SUBMITTED',
          createdAt: '2026-12-01T10:00:00Z',
          updatedAt: '2026-12-01T10:00:00Z',
          isDocumentsMasked: true,
          supportingDocuments: const [
            SupportingDocument(
              id: 'doc-1',
              documentCode: 'ID_PROOF',
              documentName: 'Photo ID Proof',
              fileName: '',
              mimeType: 'image/jpeg',
              fileSizeInBytes: 0,
              localFilePath: '',
              isMasked: true,
            ),
          ],
        );

        const mappedMessage = 'Please sign in again to view supporting documents.';
        final repo = _FakeDetailDocumentRepository(
          signedDocs: const [],
          downloadedBytes: Uint8List(0),
          signedUrlError: const ApplicationException(
            code: 'UNAUTHORIZED',
            message: mappedMessage,
          ),
        );

        await tester.pumpWidget(
          _buildDetailTestWidget(
            application: maskedApp,
            isAuthenticated: true,
            repository: repo,
            onExportPdf: (_, _) async {},
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(repo.signedUrlCallCount, 1);
        expect(find.text(mappedMessage), findsOneWidget);
        expect(find.text('Sign In'), findsOneWidget);
        expect(find.text('Retry'), findsNothing);
      },
    );
  });
}

LegalAidApplication _buildUnmaskedApp({
  required String id,
  required String trackingNumber,
  List<SupportingDocument> supportingDocuments = const [
    SupportingDocument(
      id: 'doc-1',
      documentCode: 'ID_PROOF',
      documentName: 'Photo ID Proof',
      fileName: 'voter_id.jpg',
      mimeType: 'image/jpeg',
      fileSizeInBytes: 4096,
      localFilePath: '',
      remoteStoragePath: 'draft-uploads/d/f.jpg',
    ),
  ],
}) {
  return LegalAidApplication(
    id: id,
    trackingNumber: trackingNumber,
    applicantFullName: 'Pema Dorjee',
    applicantPhoneNumber: '9876543210',
    status: 'SUBMITTED',
    createdAt: '2026-12-01T10:00:00Z',
    updatedAt: '2026-12-01T10:00:00Z',
    isDocumentsMasked: false,
    supportingDocuments: supportingDocuments,
  );
}

Future<void> _pumpAndTapExportPdf(
  WidgetTester tester, {
  required LegalAidApplication application,
  required ApplicationRepository repository,
  required Future<void> Function(Uint8List bytes, String filename) onExportPdf,
}) async {
  await tester.pumpWidget(
    _buildDetailTestWidget(
      application: application,
      isAuthenticated: true,
      repository: repository,
      onExportPdf: onExportPdf,
    ),
  );
  await tester.pump();

  final downloadBtn = find.byIcon(Icons.download_rounded);
  await tester.scrollUntilVisible(
    downloadBtn,
    300,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.tap(downloadBtn);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

Widget _buildDetailTestWidget({
  required LegalAidApplication application,
  required bool isAuthenticated,
  required ApplicationRepository repository,
  required Future<void> Function(Uint8List bytes, String filename) onExportPdf,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ChangeNotifierProvider(create: (_) => LanguageProvider()),
      ChangeNotifierProvider<AuthProvider>(
        create: (_) => _ToggleAuthProvider(isAuthenticated),
      ),
    ],
    child: MaterialApp(
      home: ApplicationDetailScreen(
        application: application,
        repository: repository,
        onExportPdf: onExportPdf,
      ),
    ),
  );
}

class _ToggleAuthProvider extends AuthProvider {
  final bool _authed;
  _ToggleAuthProvider(this._authed);

  @override
  bool get isAuthenticated => _authed;
}

class _FakeDetailDocumentRepository extends ApplicationRepository {
  final List<SupportingDocument> signedDocs;
  final Uint8List downloadedBytes;
  final LegalAidApplication? detailApplication;
  ApplicationException? signedUrlError;
  int signedUrlCallCount = 0;

  _FakeDetailDocumentRepository({
    required this.signedDocs,
    required this.downloadedBytes,
    this.detailApplication,
    this.signedUrlError,
  });

  @override
  Future<LegalAidApplication?> getApplicationDetail(String applicationId) async {
    return detailApplication;
  }

  @override
  Future<List<Map<String, dynamic>>> getStatusHistory(
    String applicationId,
  ) async {
    return [];
  }

  @override
  Future<List<SupportingDocument>> getSignedDocumentUrls(
    String applicationId, {
    String? documentId,
  }) async {
    signedUrlCallCount++;
    if (signedUrlError != null) {
      throw signedUrlError!;
    }
    return signedDocs;
  }

  @override
  Future<Uint8List?> downloadDocumentBytes(String signedUrl) async {
    return downloadedBytes;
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
    } catch (_) {}
    idx = end + endMarker.length;
  }

  return RegExp(r'\[\(((?:\\.|[^)])*)\)\]TJ')
      .allMatches(decompressed.toString())
      .map((m) => m.group(1)!.replaceAll(r'\(', '(').replaceAll(r'\)', ')'))
      .join(' ');
}

class _StubSignedUrlRepository extends ApplicationRepository {
  final dynamic response;
  Map<String, dynamic>? lastBody;

  _StubSignedUrlRepository({required this.response});

  @override
  Future<dynamic> invokeSignedUrlEdgeFunction({
    required Map<String, dynamic> body,
  }) async {
    lastBody = body;
    return response;
  }
}

class _ThrowingSignedUrlRepository extends ApplicationRepository {
  final Object error;

  _ThrowingSignedUrlRepository(this.error);

  @override
  Future<dynamic> invokeSignedUrlEdgeFunction({
    required Map<String, dynamic> body,
  }) async {
    throw error;
  }
}
