import 'dart:async';
import 'dart:typed_data';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../models/draft_application_model.dart';
import '../../models/legal_aid_application.dart';
import '../../models/supporting_document.dart';
import '../utils/district_helper.dart';

class PdfGeneratorService {
  static const int maxRasterizedPdfPages = 5;
  static const double pdfRasterDpi = 150;

  static Future<Uint8List> generateA4FormPdf(
    DraftApplicationModel draft, {
    Map<String, String> documentLabels = const {},
    Future<Uint8List?> Function(SupportingDocument doc)? readDocumentBytes,
    Stream<Uint8List> Function(Uint8List pdfBytes, {double dpi})? pdfRasterizer,
  }) async {
    final pdf = pw.Document();
    final formCode = _determineFormCode(draft.categoryCode, draft.caseTypeCode);

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(32),
        build: (pw.Context context) => [
          _buildHeader(formCode),
          pw.SizedBox(height: 12),

          // Section 1: Application & Category
          _buildSectionTitle("1. ELIGIBILITY & CATEGORY"),
          _buildRow("Category Selected:", draft.categoryName ?? 'General'),
          pw.SizedBox(height: 10),

          // Section 2: Personal Details
          _buildSectionTitle("2. APPLICANT PERSONAL INFORMATION"),
          _buildRow("Full Name:", draft.fullName),
          _buildRow("Gender:", draft.gender),
          _buildRow("Date of Birth:", draft.dob ?? 'N/A'),
          _buildRow("Address / Town:", draft.villageTown),
          _buildRow("District:", draft.districtName),
          _buildRow("Phone Number:", draft.phone),
          _buildRow(
            "Email Address:",
            draft.email.isNotEmpty ? draft.email : 'N/A',
          ),
          pw.SizedBox(height: 10),

          // Section 3: Case & Grievance
          _buildSectionTitle("3. CASE & GRIEVANCE DETAILS"),
          _buildRow("Case Type:", draft.caseTypeName ?? 'N/A'),
          _buildRow("Summary of Case:", draft.summaryOfGrievance),
          if (draft.reliefSought.isNotEmpty)
            _buildRow("Relief Sought:", draft.reliefSought),
          pw.SizedBox(height: 10),

          // Section 4: Attachments Summary
          _buildSectionTitle("4. ATTACHMENTS"),
          if (draft.supportingDocuments.isNotEmpty)
            _buildAttachmentsTable(draft.supportingDocuments, documentLabels)
          else if (draft.documentStoragePaths.isNotEmpty)
            ...draft.documentStoragePaths.keys.map(
              (code) => pw.Bullet(text: "Verified Document Upload: $code"),
            )
          else
            pw.Text(
              "No supporting documents attached.",
              style: pw.TextStyle(
                fontSize: 9,
                fontStyle: pw.FontStyle.italic,
                color: PdfColors.grey700,
              ),
            ),
          pw.SizedBox(height: 20),

          _buildDeclarationBox(DateTime.now().toString().split(' ')[0]),
        ],
      ),
    );

    if (readDocumentBytes != null) {
      await _appendSupportingDocumentPages(
        pdf: pdf,
        documents: draft.supportingDocuments,
        documentLabels: documentLabels,
        readDocumentBytes: readDocumentBytes,
        pdfRasterizer: pdfRasterizer,
      );
    }

    return pdf.save();
  }

  static Future<void> _appendSupportingDocumentPages({
    required pw.Document pdf,
    required List<SupportingDocument> documents,
    required Map<String, String> documentLabels,
    required Future<Uint8List?> Function(SupportingDocument doc)
        readDocumentBytes,
    Stream<Uint8List> Function(Uint8List pdfBytes, {double dpi})? pdfRasterizer,
  }) async {
    for (var i = 0; i < documents.length; i++) {
      final doc = documents[i];
      if (doc.isMasked) continue;
      final bytes = await readDocumentBytes(doc);
      if (bytes == null || bytes.isEmpty) continue;
      final label = _resolveDocumentLabel(
        doc.documentCode,
        documentLabels,
        fallbackName: doc.documentName,
      );

      if (!doc.isPdf) {
        _appendImageAttachmentPage(
          pdf: pdf,
          index: i + 1,
          doc: doc,
          label: label,
          imageBytes: bytes,
        );
      } else {
        await _appendPdfAttachmentPages(
          pdf: pdf,
          index: i + 1,
          doc: doc,
          label: label,
          pdfBytes: bytes,
          rasterizer: pdfRasterizer ?? _defaultPdfRasterizer,
        );
      }
    }
  }

  static Stream<Uint8List> _defaultPdfRasterizer(
    Uint8List pdfBytes, {
    double dpi = pdfRasterDpi,
  }) async* {
    await for (final page in Printing.raster(pdfBytes, dpi: dpi)) {
      yield await page.toPng();
    }
  }

  static pw.Widget _buildAttachmentsTable(
    List<SupportingDocument> documents,
    Map<String, String> documentLabels,
  ) {
    final rows = <pw.TableRow>[
      pw.TableRow(
        decoration: const pw.BoxDecoration(color: PdfColors.grey200),
        children: [
          _tableCell("Document / Category", isHeader: true),
          _tableCell("Filename", isHeader: true),
          _tableCell("Size", isHeader: true),
        ],
      ),
      for (final doc in documents)
        pw.TableRow(
          children: [
            _tableCell(
              _resolveDocumentLabel(
                doc.documentCode,
                documentLabels,
                fallbackName: doc.documentName,
              ),
            ),
            _tableCell(doc.fileName),
            _tableCell(_formatBytes(doc.fileSizeInBytes)),
          ],
        ),
    ];

    return pw.Table(
      border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.6),
      columnWidths: const {
        0: pw.FlexColumnWidth(2.2),
        1: pw.FlexColumnWidth(2.5),
        2: pw.FlexColumnWidth(1.0),
      },
      children: rows,
    );
  }

  static pw.Widget _tableCell(String text, {bool isHeader = false}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 5),
      child: pw.Text(
        text,
        style: pw.TextStyle(
          fontSize: 8.5,
          fontWeight: isHeader ? pw.FontWeight.bold : pw.FontWeight.normal,
        ),
      ),
    );
  }

  static void _appendImageAttachmentPage({
    required pw.Document pdf,
    required int index,
    required SupportingDocument doc,
    required String label,
    required Uint8List imageBytes,
  }) {
    _addFittedAttachmentPage(
      pdf: pdf,
      title: "Attachment $index: $label",
      doc: doc,
      imageBytes: imageBytes,
    );
  }

  static Future<void> _appendPdfAttachmentPages({
    required pw.Document pdf,
    required int index,
    required SupportingDocument doc,
    required String label,
    required Uint8List pdfBytes,
    required Stream<Uint8List> Function(Uint8List pdfBytes, {double dpi})
    rasterizer,
  }) async {
    final iterator = StreamIterator(rasterizer(pdfBytes, dpi: pdfRasterDpi));
    final pages = <Uint8List>[];
    var isTruncated = false;

    try {
      while (await iterator.moveNext()) {
        if (pages.length >= maxRasterizedPdfPages) {
          isTruncated = true;
          break;
        }
        pages.add(iterator.current);
      }
    } finally {
      await iterator.cancel();
    }

    for (var i = 0; i < pages.length; i++) {
      final pageNum = i + 1;
      final isLastTruncatedPage = isTruncated && i == pages.length - 1;
      _addFittedAttachmentPage(
        pdf: pdf,
        title: "Attachment $index: $label (Page $pageNum)",
        doc: doc,
        imageBytes: pages[i],
        footer: isLastTruncatedPage
            ? pw.Container(
                width: double.infinity,
                padding: const pw.EdgeInsets.all(8),
                decoration: pw.BoxDecoration(
                  color: PdfColors.amber50,
                  border: pw.Border.all(
                    color: PdfColors.amber700,
                    width: 0.8,
                  ),
                  borderRadius: const pw.BorderRadius.all(
                    pw.Radius.circular(4),
                  ),
                ),
                child: pw.Text(
                  "Note: ${doc.fileName} exceeds $maxRasterizedPdfPages pages. Showing first $maxRasterizedPdfPages pages only.",
                  style: pw.TextStyle(
                    fontSize: 8.5,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColors.amber900,
                  ),
                ),
              )
            : null,
      );
    }
  }

  static void _addFittedAttachmentPage({
    required pw.Document pdf,
    required String title,
    required SupportingDocument doc,
    required Uint8List imageBytes,
    pw.Widget? footer,
  }) {
    final image = pw.MemoryImage(imageBytes);
    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        build: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            _buildAttachmentPageHeader(
              title: title,
              subtitle:
                  "${doc.fileName} (${_formatBytes(doc.fileSizeInBytes)})",
            ),
            pw.SizedBox(height: 10),
            pw.Expanded(
              child: pw.Center(
                child: pw.Image(image, fit: pw.BoxFit.contain),
              ),
            ),
            if (footer != null) ...[
              pw.SizedBox(height: 8),
              footer,
            ],
          ],
        ),
      ),
    );
  }

  static pw.Widget _buildAttachmentPageHeader({
    required String title,
    required String subtitle,
  }) {
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.only(bottom: 6),
      decoration: const pw.BoxDecoration(
        border: pw.Border(
          bottom: pw.BorderSide(color: PdfColors.blue900, width: 1),
        ),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            title,
            style: pw.TextStyle(
              fontSize: 11,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.blue900,
            ),
          ),
          pw.SizedBox(height: 2),
          pw.Text(
            subtitle,
            style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700),
          ),
        ],
      ),
    );
  }

  static String _resolveDocumentLabel(
    String docCode,
    Map<String, String> documentLabels, {
    String? fallbackName,
  }) {
    final mapped = documentLabels[docCode];
    if (mapped != null && mapped.isNotEmpty) return mapped;
    if (fallbackName != null && fallbackName.isNotEmpty) return fallbackName;
    if (docCode == 'OTHER') return 'Other Supporting Document';
    return docCode;
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  /// Generates a formatted SLSA A4 PDF for a submitted [LegalAidApplication],
  /// including its Tracking ID and submission date.
  static Future<Uint8List> generateApplicationPdf(
    LegalAidApplication application, {
    Map<String, String> documentLabels = const {},
    Future<Uint8List?> Function(SupportingDocument doc)? readDocumentBytes,
    Stream<Uint8List> Function(Uint8List pdfBytes, {double dpi})? pdfRasterizer,
  }) async {
    final pdf = pw.Document();
    final formCode = _determineFormCode(
      application.categoryId,
      application.caseTypeId,
    );
    final trackingId = application.trackingNumber.isNotEmpty
        ? application.trackingNumber
        : (application.id.isNotEmpty ? application.id : 'N/A');
    final submissionDate = _formatDate(application.createdAt);
    final resolvedDistrict = DistrictHelper.resolveDistrictName(
      application.currentDistrictId ?? application.applicantDistrictId,
      application.districtName ??
          application.currentDistrictName ??
          application.applicantDistrictName,
    );

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(32),
        build: (pw.Context context) => [
          _buildHeader(formCode),
          pw.SizedBox(height: 10),

          // Tracking & Submission Metadata Banner
          pw.Container(
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(
              color: PdfColors.grey100,
              border: pw.Border.all(color: PdfColors.blue900, width: 0.8),
              borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
            ),
            child: pw.Column(
              children: [
                _buildRow("Tracking ID:", trackingId),
                _buildRow("Submission Date:", submissionDate),
                _buildRow("Current Status:", application.displayStatus),
              ],
            ),
          ),
          pw.SizedBox(height: 12),

          // Section 1: Application & Category
          _buildSectionTitle("1. ELIGIBILITY & CATEGORY"),
          _buildRow(
            "Category Selected:",
            application.categoryName ?? 'Free Legal Aid',
          ),
          pw.SizedBox(height: 10),

          // Section 2: Personal Details
          _buildSectionTitle("2. APPLICANT PERSONAL INFORMATION"),
          _buildRow("Full Name:", application.applicantFullName ?? 'N/A'),
          _buildRow("Gender:", application.applicantGender ?? 'N/A'),
          _buildRow("Date of Birth:", application.applicantDob ?? 'N/A'),
          _buildRow("Address / Town:", application.villageOrTown ?? 'N/A'),
          _buildRow("District:", resolvedDistrict),
          _buildRow("Phone Number:", application.applicantPhoneNumber),
          pw.SizedBox(height: 10),

          // Section 3: Case & Grievance
          _buildSectionTitle("3. CASE & GRIEVANCE DETAILS"),
          _buildRow(
            "Case Type:",
            application.caseTypeName ?? 'General Legal Dispute',
          ),
          _buildRow(
            "Summary of Case:",
            application.summaryOfGrievance.isNotEmpty
                ? application.summaryOfGrievance
                : 'General Grievance (Details recorded)',
          ),
          if (application.assignedAdvocateName != null &&
              application.assignedAdvocateName!.isNotEmpty)
            _buildRow("Assigned Advocate:", application.assignedAdvocateName!),
          pw.SizedBox(height: 10),

          // Section 4: Attachments
          _buildSectionTitle("4. ATTACHMENTS"),
          if (application.isDocumentsMasked)
            pw.Text(
              "Supporting documents are hidden in unauthenticated tracking mode. Sign in to view or export attached documents.",
              style: pw.TextStyle(
                fontSize: 9,
                fontStyle: pw.FontStyle.italic,
                color: PdfColors.grey700,
              ),
            )
          else if (application.supportingDocuments.isNotEmpty)
            _buildAttachmentsTable(
              application.supportingDocuments,
              documentLabels,
            )
          else
            pw.Text(
              "No supporting documents attached.",
              style: pw.TextStyle(
                fontSize: 9,
                fontStyle: pw.FontStyle.italic,
                color: PdfColors.grey700,
              ),
            ),
          pw.SizedBox(height: 20),

          _buildDeclarationBox(submissionDate),
        ],
      ),
    );

    if (!application.isDocumentsMasked &&
        readDocumentBytes != null &&
        application.supportingDocuments.isNotEmpty) {
      await _appendSupportingDocumentPages(
        pdf: pdf,
        documents: application.supportingDocuments,
        documentLabels: documentLabels,
        readDocumentBytes: readDocumentBytes,
        pdfRasterizer: pdfRasterizer,
      );
    }

    return pdf.save();
  }

  static pw.Widget _buildHeader(String formCode) {
    return pw.Center(
      child: pw.Column(
        children: [
          pw.Text(
            "SIKKIM STATE LEGAL SERVICES AUTHORITY (SLSA)",
            style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            "FORM $formCode — APPLICATION FOR FREE LEGAL AID",
            style: pw.TextStyle(
              fontSize: 14,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.blue900,
            ),
          ),
          pw.SizedBox(height: 2),
          pw.Text(
            "[Under Regulation 3 of Sikkim State Legal Services Regulations]",
            style: pw.TextStyle(fontSize: 9, fontStyle: pw.FontStyle.italic),
          ),
          pw.Divider(thickness: 1.5, color: PdfColors.blue900),
        ],
      ),
    );
  }

  static pw.Widget _buildDeclarationBox(String dateLabel) {
    return pw.Container(
      padding: const pw.EdgeInsets.all(10),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey400),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            "DECLARATION",
            style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            "I hereby declare that all particulars stated above are true to the best of my knowledge and belief. I agree to abide by the provisions of the Legal Services Authorities Act, 1987.",
            style: const pw.TextStyle(fontSize: 8),
          ),
          pw.SizedBox(height: 24),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                "Date: $dateLabel",
                style: const pw.TextStyle(fontSize: 9),
              ),
              pw.Text(
                "Signature / Thumb Impression of Applicant",
                style: pw.TextStyle(
                  fontSize: 9,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static String _formatDate(String rawDate) {
    try {
      final dt = DateTime.parse(rawDate);
      return DateFormat('dd MMM yyyy').format(dt.toLocal());
    } catch (_) {
      return rawDate.isNotEmpty ? rawDate.split('T').first : 'N/A';
    }
  }

  static String _determineFormCode(String? catCode, String? caseCode) {
    if (catCode == 'CAT_WOMEN') return 'A';
    if (catCode == 'CAT_SC_ST') return 'B';
    if (caseCode == 'CT_CRIMINAL_DEFENSE') return 'C';
    return 'D'; // Generic Form
  }

  static pw.Widget _buildSectionTitle(String title) {
    return pw.Container(
      margin: const pw.EdgeInsets.only(bottom: 6),
      child: pw.Text(
        title,
        style: pw.TextStyle(
          fontSize: 11,
          fontWeight: pw.FontWeight.bold,
          color: PdfColors.blue900,
        ),
      ),
    );
  }

  static pw.Widget _buildRow(String label, String value) {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 4),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.SizedBox(
            width: 140,
            child: pw.Text(
              label,
              style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
            ),
          ),
          pw.Expanded(
            child: pw.Text(
              value.isNotEmpty ? value : 'N/A',
              style: const pw.TextStyle(fontSize: 9),
            ),
          ),
        ],
      ),
    );
  }
}
