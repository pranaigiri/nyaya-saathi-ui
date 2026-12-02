import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/services/pdf_generator_service.dart';
import '../../models/draft_application_model.dart';
import '../../providers/draft_provider.dart';
import '../../providers/auth_provider.dart';
import 'application_success_screen.dart';
import '../../widgets/bottom_padding.dart';
import '../../core/utils/number_extensions.dart';
import '../../data/repositories/application_repository.dart';
import '../../models/document_master.dart';
import '../../models/supporting_document.dart';
import '../../widgets/rate_limit_dialog.dart';

class Step5ReviewSubmitScreen extends StatefulWidget {
  final VoidCallback onBack;
  final Future<void> Function(Uint8List bytes, String filename)? onExportPdf;
  final Stream<Uint8List> Function(Uint8List pdfBytes, {double dpi})?
  pdfRasterizer;

  const Step5ReviewSubmitScreen({
    super.key,
    required this.onBack,
    this.onExportPdf,
    this.pdfRasterizer,
  });

  @override
  State<Step5ReviewSubmitScreen> createState() => _Step5ReviewSubmitScreenState();
}

class _Step5ReviewSubmitScreenState extends State<Step5ReviewSubmitScreen> {
  bool _declarationAccepted = false;
  bool _isSubmitting = false;
  bool _isExportingPdf = false;
  final DateTime _screenOpenedAt = DateTime.now();

  Future<void> _handlePreviewPdf(
    DraftProvider draftProvider,
    DraftApplicationModel draft,
    List<DocumentMaster> docs,
  ) async {
    if (_isExportingPdf) return;
    setState(() => _isExportingPdf = true);

    try {
      final documentLabels = <String, String>{
        for (final d in docs) d.documentCode: d.documentName,
      };
      final bytes = await PdfGeneratorService.generateA4FormPdf(
        draft,
        documentLabels: documentLabels,
        readDocumentBytes: (doc) =>
            draftProvider.readLocalDocumentBytes(doc.localFilePath),
        pdfRasterizer: widget.pdfRasterizer,
      );

      final safeId = draft.draftUuid.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
      final filename = 'SLSA_Draft_${safeId.isNotEmpty ? safeId : 'application'}.pdf';

      if (widget.onExportPdf != null) {
        await widget.onExportPdf!(bytes, filename);
      } else {
        await Printing.layoutPdf(onLayout: (_) async => bytes, name: filename);
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.tr('pdf_export_error')),
          backgroundColor: AppColors.dangerRed,
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isExportingPdf = false);
      }
    }
  }

  Future<void> _submitApplication() async {
    setState(() => _isSubmitting = true);
    try {
      final auth = Provider.of<AuthProvider>(context, listen: false);
      final citizenId = auth.profile?.id ?? auth.currentUser?.id;
      final elapsed = DateTime.now().difference(_screenOpenedAt).inMilliseconds;
      final appNum = await Provider.of<DraftProvider>(context, listen: false).submitFinalApplication(
        loggedInCitizenId: citizenId,
        clientElapsedMs: elapsed,
      );
      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => ApplicationSuccessScreen(applicationNumber: appNum)),
          (route) => false,
        );
      }
    } on DocumentUploadException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.message),
            backgroundColor: AppColors.dangerRed,
          ),
        );
      }
    } catch (e, stack) {
      // ignore: avoid_print
      print('[Step5ReviewSubmitScreen] Submission error: $e');
      // ignore: avoid_print
      print(stack);
      if (mounted) {
        final draft = Provider.of<DraftProvider>(context, listen: false).draft;
        final phone = draft?.phone ?? '';

        if (e is ApplicationException && e.isRateLimited) {
          showRateLimitDialog(
            context: context,
            retryAfterMinutes: e.retryAfterMinutes,
            phoneNumber: phone,
          );
        } else if (e.toString().contains('RATE_LIMITED') || e.toString().contains('429')) {
          showRateLimitDialog(
            context: context,
            retryAfterMinutes: 10,
            phoneNumber: phone,
          );
        } else {
          final errorMsg = e is ApplicationException ? e.message : e.toString().replaceAll('Exception: ', '');
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text("Submission failed: $errorMsg"), backgroundColor: AppColors.dangerRed),
          );
        }
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final draftProvider = Provider.of<DraftProvider>(context);
    final draft = draftProvider.draft;
    final docs = draftProvider.requiredDocuments;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (draft == null) {
      return const Center(child: Text("No draft application data found"));
    }

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(20, 20, 20, BottomPadding.of(context, minimum: 24)),
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  context.tr("step5_header"),
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                context.tr("step_review_sub", fallback: "Please review all information filled in your legal aid application before final submission."),
                style: const TextStyle(fontSize: 13, color: AppColors.textSecondaryLight),
              ),
              const SizedBox(height: 20),

              // Section 1: Category Details
              _buildSectionCard(
                context: context,
                title: "Legal Aid Category",
                icon: Icons.category_outlined,
                children: [
                  _buildDetailRow("Selected Category", draft.categoryName ?? 'General'),
                ],
              ),
              const SizedBox(height: 16),

              // Section 2: Applicant Personal Details
              _buildSectionCard(
                context: context,
                title: "Applicant Details",
                icon: Icons.person_outline,
                children: [
                  _buildDetailRow("Full Name", draft.fullName),
                  _buildDetailRow("Gender", draft.gender),
                  if (draft.dob != null && draft.dob!.isNotEmpty) _buildDetailRow("Date of Birth", draft.dob!),
                  _buildDetailRow("Phone Number", draft.phone),
                  _buildDetailRow("Email Address", draft.email.isNotEmpty ? draft.email : "Not Provided"),
                  _buildDetailRow("Village / Town", draft.villageTown),
                  _buildDetailRow("District", draft.districtName),
                ],
              ),
              const SizedBox(height: 16),

              // Section 3: Case & Grievance Details
              _buildSectionCard(
                context: context,
                title: "Case & Grievance Details",
                icon: Icons.gavel_outlined,
                children: [
                  _buildDetailRow(
                    "Case Type",
                    (draft.caseTypeName != null && draft.caseTypeName!.isNotEmpty)
                        ? draft.caseTypeName!
                        : "Not Selected (Officer will confirm via call)",
                  ),
                  _buildDetailRow(
                    "Summary of Grievance",
                    draft.summaryOfGrievance.isNotEmpty
                        ? draft.summaryOfGrievance
                        : "Not Provided (Officer will record via call)",
                    isFullWidth: true,
                  ),
                  if (draft.reliefSought.isNotEmpty)
                    _buildDetailRow("Relief Sought", draft.reliefSought, isFullWidth: true),
                ],
              ),
              const SizedBox(height: 16),

              // Section 4: Supporting Documents Summary & Upload Progress
              _buildSectionCard(
                context: context,
                title:
                    "Supporting Documents (${(draft.supportingDocuments.isNotEmpty ? draft.supportingDocuments.length : draft.documentStoragePaths.length).humanizedCount()} Attached)",
                icon: Icons.folder_open_outlined,
                children: [
                  if (draft.supportingDocuments.isEmpty &&
                      draft.documentStoragePaths.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        "No documents attached (Officer will collect during call confirmation)",
                        style: TextStyle(fontSize: 13, color: AppColors.textSecondaryLight, fontStyle: FontStyle.italic),
                      ),
                    )
                  else if (draft.supportingDocuments.isNotEmpty)
                    ...draft.supportingDocuments.map((doc) {
                      final label = _resolveDocumentLabel(doc.documentCode, docs);
                      final uploadState = draftProvider.uploadStateFor(doc.id);
                      return _buildSupportingDocumentTile(
                        doc: doc,
                        label: label,
                        uploadState: uploadState,
                        onRetry: _isSubmitting
                            ? null
                            : () => draftProvider.retryDocumentUpload(doc.id),
                      );
                    })
                  else if (docs.isNotEmpty)
                    ...docs.map((doc) {
                      final isUploaded = draft.documentStoragePaths.containsKey(doc.documentCode);
                      return _buildDocumentTile(doc.documentName, isUploaded);
                    })
                  else
                    ...draft.documentStoragePaths.keys.map((docCode) {
                      return _buildDocumentTile(docCode, true);
                    }),
                ],
              ),
              const SizedBox(height: 16),

              // Pre-Submit Application PDF Preview / Download Action
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: (_isExportingPdf || _isSubmitting)
                      ? null
                      : () => _handlePreviewPdf(draftProvider, draft, docs),
                  icon: _isExportingPdf
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.picture_as_pdf_outlined),
                  label: Text(
                    _isExportingPdf
                        ? 'Generating Application PDF...'
                        : 'Preview / Download Application PDF',
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.primaryBlue,
                    side: const BorderSide(color: AppColors.primaryBlue),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Declaration Checkbox
              Material(
                color: isDark ? AppColors.darkSurface : Colors.white,
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: _declarationAccepted ? AppColors.primaryBlue : (isDark ? AppColors.borderDark : AppColors.borderLight)),
                  ),
                  child: CheckboxListTile(
                    value: _declarationAccepted,
                    onChanged: (val) => setState(() => _declarationAccepted = val ?? false),
                    activeColor: AppColors.primaryBlue,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    title: Text(
                      context.tr("step5_declaration"),
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        // Fixed bottom Submit button
        Container(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          decoration: BoxDecoration(
            color: isDark ? AppColors.darkBg : AppColors.lightBg,
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.3 : 0.08),
                blurRadius: 8,
                offset: const Offset(0, -2),
              ),
            ],
          ),
          child: SafeArea(
            top: false,
              child: SizedBox(
                height: 52,
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: (!_declarationAccepted || _isSubmitting)
                      ? null
                      : _submitApplication,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.successGreen,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  child: _isSubmitting
                      ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                      : FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            "${context.tr("submit_application")} ✓",
                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Colors.white),
                          ),
                        ),
                ),
              ),
          ),
        ),
      ],
    );
  }

  Widget _buildSectionCard({
    required BuildContext context,
    required String title,
    required IconData icon,
    required List<Widget> children,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: isDark ? AppColors.borderDark : AppColors.borderLight),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.04),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: AppColors.primaryBlue, size: 20),
              const SizedBox(width: 8),
              Text(
                title,
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: AppColors.primaryBlue),
              ),
            ],
          ),
          const Divider(height: 20),
          ...children,
        ],
      ),
    );
  }

  Widget _buildDetailRow(String label, String value, {bool isFullWidth = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: isFullWidth
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(fontSize: 12, color: AppColors.textSecondaryLight, fontWeight: FontWeight.w500)),
                const SizedBox(height: 3),
                Text(value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 130,
                  child: Text(label, style: const TextStyle(fontSize: 12, color: AppColors.textSecondaryLight, fontWeight: FontWeight.w500)),
                ),
                Expanded(
                  child: Text(value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                ),
              ],
            ),
    );
  }

  String _resolveDocumentLabel(String docCode, List<DocumentMaster> docs) {
    if (docCode == DraftProvider.otherDocumentCode) {
      return 'Other Supporting Document';
    }
    for (final d in docs) {
      if (d.documentCode == docCode) return d.documentName;
    }
    return docCode;
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  Widget _buildSupportingDocumentTile({
    required SupportingDocument doc,
    required String label,
    required DocumentUploadState uploadState,
    VoidCallback? onRetry,
  }) {
    final status = uploadState.status;
    final (IconData icon, Color color, String badgeLabel) = switch (status) {
      DocumentUploadStatus.uploaded => (
          Icons.check_circle,
          AppColors.successGreen,
          'Uploaded ✓',
        ),
      DocumentUploadStatus.failed => (
          Icons.error_outline,
          AppColors.dangerRed,
          'Failed',
        ),
      DocumentUploadStatus.uploading => (
          Icons.cloud_upload_outlined,
          AppColors.primaryBlue,
          '${(uploadState.progress * 100).round()}%',
        ),
      DocumentUploadStatus.pending => (
          Icons.insert_drive_file_outlined,
          AppColors.accentGold,
          'Ready',
        ),
    };
    final iconColor = status == DocumentUploadStatus.pending
        ? AppColors.textSecondaryLight
        : color;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: iconColor, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      doc.fileName,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      '$label • ${_formatBytes(doc.fileSizeInBytes)}',
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textSecondaryLight,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (status == DocumentUploadStatus.failed)
                TextButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Retry'),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.dangerRed,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                )
              else
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    badgeLabel,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: color,
                    ),
                  ),
                ),
            ],
          ),
          if (status == DocumentUploadStatus.uploading) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: uploadState.progress > 0 ? uploadState.progress : null,
              minHeight: 4,
              borderRadius: BorderRadius.circular(4),
            ),
          ],
          if (status == DocumentUploadStatus.failed &&
              uploadState.errorMessage != null) ...[
            const SizedBox(height: 4),
            Text(
              uploadState.errorMessage!,
              style: const TextStyle(fontSize: 11, color: AppColors.dangerRed),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDocumentTile(String name, bool isUploaded) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Icon(
            isUploaded ? Icons.check_circle : Icons.radio_button_unchecked,
            color: isUploaded ? AppColors.successGreen : AppColors.textSecondaryLight,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              name,
              style: TextStyle(
                fontSize: 13,
                fontWeight: isUploaded ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: (isUploaded ? AppColors.successGreen : AppColors.accentGold).withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              isUploaded ? "Attached ✓" : "Pending",
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: isUploaded ? AppColors.successGreen : AppColors.accentGold,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
