import 'dart:typed_data';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../../models/draft_application_model.dart';
import '../../models/legal_aid_application.dart';
import '../utils/district_helper.dart';

class PdfGeneratorService {
  static Future<Uint8List> generateA4FormPdf(
    DraftApplicationModel draft,
  ) async {
    final pdf = pw.Document();
    final formCode = _determineFormCode(draft.categoryCode, draft.caseTypeCode);

    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(32),
        build: (pw.Context context) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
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

              // Section 4: Documents Attached
              _buildSectionTitle("5. ATTACHED DOCUMENTS"),
              ...draft.documentStoragePaths.keys.map(
                (code) => pw.Bullet(text: "Verified Document Upload: $code"),
              ),
              pw.SizedBox(height: 20),

              _buildDeclarationBox(DateTime.now().toString().split(' ')[0]),
            ],
          );
        },
      ),
    );

    return pdf.save();
  }

  /// Generates a formatted SLSA A4 PDF for a submitted [LegalAidApplication],
  /// including its Tracking ID and submission date.
  static Future<Uint8List> generateApplicationPdf(
    LegalAidApplication application,
  ) async {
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
          pw.SizedBox(height: 20),

          _buildDeclarationBox(submissionDate),
        ],
      ),
    );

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
