import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/constants/app_colors.dart';
import '../../core/services/device_id_service.dart';
import '../../core/services/pdf_generator_service.dart';
import '../../core/utils/district_helper.dart';
import '../../core/utils/phone_utils.dart';
import '../../data/repositories/application_repository.dart';
import '../../models/application_status.dart';
import '../../models/legal_aid_application.dart';
import '../../models/supporting_document.dart';
import '../../providers/application_provider.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/status_badge.dart';
import '../../core/utils/string_extensions.dart';
import '../../core/utils/number_extensions.dart';
import '../../core/localization/app_localizations.dart';
import '../../widgets/language_switcher_button.dart';
import '../auth/login_screen.dart';

class ApplicationDetailScreen extends StatefulWidget {
  final LegalAidApplication? application;
  final String? applicationId;
  final String? trackingNumber;
  final String? phoneNumber;
  final ApplicationRepository? repository;
  final Future<bool> Function(String phone)? onDialPhone;
  final Future<void> Function(Uint8List bytes, String filename)? onExportPdf;

  const ApplicationDetailScreen({
    super.key,
    this.application,
    this.applicationId,
    this.trackingNumber,
    this.phoneNumber,
    this.repository,
    this.onDialPhone,
    this.onExportPdf,
  }) : assert(
         application != null || applicationId != null || trackingNumber != null,
         'Either application, applicationId or trackingNumber must be provided',
       );

  @override
  State<ApplicationDetailScreen> createState() =>
      _ApplicationDetailScreenState();
}

class _ApplicationDetailScreenState extends State<ApplicationDetailScreen>
    with SingleTickerProviderStateMixin {
  late final ApplicationRepository _repository =
      widget.repository ?? ApplicationRepository();
  LegalAidApplication? _application;
  List<Map<String, dynamic>> _statusHistory = [];
  bool _isLoading = true;
  bool _isLoadingHistory = false;
  bool _isExportingPdf = false;
  bool _isRetryingUnmask = false;
  String? _loadingDocumentId;
  String? _unmaskError;
  String? _unmaskErrorCode;
  String? _errorMessage;
  RealtimeChannel? _appRealtimeChannel;
  RealtimeChannel? _historyRealtimeChannel;

  late final AnimationController _glowController;

  @override
  void initState() {
    super.initState();
    _glowController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);

    if (widget.application != null && widget.application!.id.isNotEmpty) {
      _application = widget.application;
      _isLoading = false;
      _fetchStatusHistory(_application!.id);
      _setupRealtimeSubscription(_application!.id);
      if (_application!.assignedAdvocate == null ||
          _application!.isDocumentsMasked) {
        _refreshApplicationSilently(_application!.id);
      }
    } else if (widget.trackingNumber != null &&
        widget.trackingNumber!.trim().isNotEmpty) {
      _application = widget.application;
      _fetchByTrackingNumber(widget.trackingNumber!.trim(), widget.phoneNumber);
    } else if (widget.applicationId != null) {
      _fetchApplicationDetails(widget.applicationId!);
    } else if (widget.application != null) {
      _application = widget.application;
      if (_application!.trackingNumber.isNotEmpty) {
        _fetchByTrackingNumber(
          _application!.trackingNumber,
          widget.phoneNumber ?? _application!.applicantPhoneNumber,
        );
      } else {
        _isLoading = false;
      }
    }
  }

  void _setupRealtimeSubscription(String appId) {
    _cleanupRealtime();
    try {
      _appRealtimeChannel = _repository.subscribeToApplicationDetail(
        applicationId: appId,
        onData: (payload) {
          _refreshApplicationSilently(appId);
        },
      );

      _historyRealtimeChannel = _repository.subscribeToStatusHistory(
        applicationId: appId,
        onData: (payload) {
          _fetchStatusHistorySilently(appId);
        },
      );
    } catch (_) {}
  }

  void _cleanupRealtime() {
    if (_appRealtimeChannel != null) {
      _repository.unsubscribe(_appRealtimeChannel!);
      _appRealtimeChannel = null;
    }
    if (_historyRealtimeChannel != null) {
      _repository.unsubscribe(_historyRealtimeChannel!);
      _historyRealtimeChannel = null;
    }
  }

  Future<LegalAidApplication> _unmaskSupportingDocuments(
    LegalAidApplication target,
    String applicationId,
  ) async {
    try {
      final signedDocs = await _repository.getSignedDocumentUrls(applicationId);
      if (signedDocs.isNotEmpty) {
        if (mounted && (_unmaskError != null || _unmaskErrorCode != null)) {
          setState(() {
            _unmaskError = null;
            _unmaskErrorCode = null;
          });
        }
        return target.copyWith(
          supportingDocuments: signedDocs,
          isDocumentsMasked: false,
        );
      }
      if (target.supportingDocuments.isNotEmpty && mounted) {
        setState(() {
          _unmaskError =
              'Unable to load supporting documents. Please try again.';
          _unmaskErrorCode = 'TRY_AGAIN';
        });
      }
    } catch (e) {
      final message = e is ApplicationException && e.message.isNotEmpty
          ? e.message
          : 'Unable to load supporting documents. Please try again.';
      if (mounted) {
        setState(() {
          _unmaskError = message;
          _unmaskErrorCode = e is ApplicationException ? e.code : null;
        });
      }
    }
    return target;
  }

  Future<void> _retryUnmaskSupportingDocuments() async {
    final app = _application;
    if (app == null || app.id.isEmpty || _isRetryingUnmask) return;
    setState(() {
      _isRetryingUnmask = true;
      _unmaskError = null;
      _unmaskErrorCode = null;
    });
    final unmasked = await _unmaskSupportingDocuments(app, app.id);
    if (!mounted) return;
    setState(() {
      _isRetryingUnmask = false;
      if (!identical(unmasked, app)) {
        _application = unmasked;
      }
    });
  }

  Future<void> _refreshApplicationSilently(String id) async {
    try {
      final isAuthenticated =
          mounted && context.read<AuthProvider>().isAuthenticated;
      LegalAidApplication? app = await _repository.getApplicationDetail(id);
      if (app == null &&
          _application != null &&
          _application!.trackingNumber.isNotEmpty &&
          _application!.applicantPhoneNumber.isNotEmpty) {
        app = await _repository.trackApplication(
          trackingNumber: _application!.trackingNumber,
          phoneNumber: _application!.applicantPhoneNumber,
        );
      }
      if (app != null && mounted) {
        if (app.isDocumentsMasked && isAuthenticated) {
          app = await _unmaskSupportingDocuments(app, id);
        }
        if (!mounted) return;
        setState(() {
          _application = app;
        });
        return;
      }
      if (isAuthenticated &&
          _application != null &&
          _application!.isDocumentsMasked) {
        final unmasked = await _unmaskSupportingDocuments(_application!, id);
        if (!identical(unmasked, _application) && mounted) {
          setState(() {
            _application = unmasked;
          });
          return;
        }
      }
      if (_application?.assignedAdvocateId != null &&
          _application?.assignedAdvocate == null) {
        final adv = await _repository.getAdvocateById(
          _application!.assignedAdvocateId!,
        );
        if (adv != null && mounted) {
          setState(() {
            _application = _application!.copyWith(
              assignedAdvocate: adv,
              assignedAdvocateName: adv.fullName,
            );
          });
        }
      }
    } catch (_) {}
  }

  Future<void> _fetchApplicationDetails(String id) async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      var app = await _repository.getApplicationDetail(id);
      if (app == null &&
          _application != null &&
          _application!.trackingNumber.isNotEmpty &&
          _application!.applicantPhoneNumber.isNotEmpty) {
        app = await _repository.trackApplication(
          trackingNumber: _application!.trackingNumber,
          phoneNumber: _application!.applicantPhoneNumber,
        );
      }
      if (app != null) {
        if (mounted) {
          setState(() {
            _application = app;
            _isLoading = false;
          });
          _fetchStatusHistory(app.id);
          _setupRealtimeSubscription(app.id);
        }
      } else {
        if (mounted) {
          setState(() {
            _isLoading = false;
            _errorMessage =
                'Application details could not be found. Please check the tracking number or ID.';
          });
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _errorMessage =
              'Failed to load application details. Please check your network connection.';
        });
      }
    }
  }

  Future<void> _fetchStatusHistorySilently(String appId) async {
    try {
      final history = await _repository.getStatusHistory(appId);
      if (mounted) {
        setState(() {
          _statusHistory = history;
        });
      }
    } catch (_) {}
  }

  Future<void> _fetchStatusHistory(String appId) async {
    setState(() => _isLoadingHistory = true);
    try {
      final history = await _repository.getStatusHistory(appId);
      if (mounted) {
        setState(() {
          _statusHistory = history;
          _isLoadingHistory = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isLoadingHistory = false);
      }
    }
  }

  Future<void> _fetchByTrackingNumber(
    String trackingNumber,
    String? phone,
  ) async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final cleanTracking = trackingNumber.trim();
      final cleanPhone = (phone != null && phone.trim().isNotEmpty)
          ? phone.trim()
          : null;
      final deviceId = await DeviceIdService.getDeviceId();
      final result = await _repository.trackApplication(
        trackingNumber: cleanTracking,
        phoneNumber: cleanPhone,
        deviceId: deviceId,
      );

      if (result != null) {
        if (mounted) {
          setState(() {
            _application = result;
            _isLoading = false;
          });
          if (result.id.isNotEmpty) {
            _fetchStatusHistory(result.id);
            _setupRealtimeSubscription(result.id);
            if (result.isDocumentsMasked) {
              _refreshApplicationSilently(result.id);
            }
          }
        }
      } else {
        if (mounted) {
          setState(() {
            _isLoading = false;
            _errorMessage =
                'Application details could not be found. Please check your tracking number or mobile number.';
          });
        }
      }
    } on ApplicationException catch (ae) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _errorMessage = ae.code == 'RATE_LIMITED'
              ? (ae.message.isNotEmpty
                    ? ae.message
                    : 'Too many requests. Please try again later.')
              : (ae.message.isNotEmpty
                    ? ae.message
                    : 'Something went wrong. Please try again.');
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _errorMessage =
              'Failed to load application details. Please check your network connection.';
        });
      }
    }
  }

  Future<void> _handleRefresh() async {
    final currentApp = _application;
    if (currentApp != null &&
        currentApp.trackingNumber.isNotEmpty &&
        currentApp.applicantPhoneNumber.isNotEmpty) {
      try {
        final refreshed = await _repository.trackApplication(
          trackingNumber: currentApp.trackingNumber,
          phoneNumber: currentApp.applicantPhoneNumber,
        );
        if (refreshed != null && mounted) {
          setState(() {
            _application = refreshed;
          });
          if (refreshed.id.isNotEmpty) {
            _fetchStatusHistory(refreshed.id);
          }
          return;
        }
      } catch (_) {}
    }
    final targetTracking =
        widget.trackingNumber ?? _application?.trackingNumber;
    if (targetTracking != null && targetTracking.isNotEmpty) {
      await _fetchByTrackingNumber(
        targetTracking,
        widget.phoneNumber ?? _application?.applicantPhoneNumber,
      );
      return;
    }
    final targetId = _application?.id ?? widget.applicationId;
    if (targetId != null) {
      await _fetchApplicationDetails(targetId);
    }
  }

  @override
  void dispose() {
    _glowController.dispose();
    _cleanupRealtime();
    super.dispose();
  }

  String _formatDateTime(String? isoString) {
    if (isoString == null || isoString.isEmpty) return 'N/A';
    try {
      final dt = DateTime.parse(isoString).toLocal();
      return DateFormat('dd MMM yyyy, hh:mm a').format(dt);
    } catch (_) {
      return isoString;
    }
  }

  String _formatDateOnly(String? isoString) {
    if (isoString == null || isoString.isEmpty) return 'N/A';
    try {
      final dt = DateTime.parse(isoString).toLocal();
      return DateFormat('dd MMM yyyy').format(dt);
    } catch (_) {
      return isoString.split('T')[0];
    }
  }

  Future<void> _dialNumber(BuildContext context, String phone) async {
    final dial = widget.onDialPhone ?? PhoneUtils.dialPhone;
    final success = await dial(phone);
    if (!success && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not open dialer. Please dial $phone directly.'),
          backgroundColor: AppColors.dangerRed,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  void _copyToClipboard(BuildContext context, String text, String label) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(
              Icons.check_circle_rounded,
              color: Colors.white,
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text('$label copied to clipboard!')),
          ],
        ),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        backgroundColor: const Color(0xFF1E293B),
      ),
    );
  }

  void _shareApplication(LegalAidApplication app) {
    final trackingId = app.trackingNumber.isNotEmpty
        ? app.trackingNumber
        : app.id;
    final districtName = DistrictHelper.resolveDistrictName(
      app.applicantDistrictId,
      app.districtName,
    );
    final statusFormatted = app.status.replaceAll('_', ' ');

    final shareText =
        '''
🏛️ Sikkim State Legal Services Authority (SLSA)
📄 Legal Aid Application Details

• Tracking ID: $trackingId
• Applicant: ${app.applicantFullName.orPlaceholder('Details Pending')}
• District: $districtName
• Status: $statusFormatted
• Category: ${app.categoryName.orPlaceholder('Legal Aid')}
• Filed Date: ${_formatDateOnly(app.createdAt)}
${app.assignedAdvocateName != null ? '• Advocate: ${app.assignedAdvocateName}\n' : ''}
Track application updates live on Nyaya Saathi App.
For helpline support, dial 15100 (Toll-Free).
''';

    Share.share(shareText, subject: 'Legal Aid Application #$trackingId');
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bottomInset = MediaQuery.of(context).padding.bottom;

    final effectiveTracking =
        (_application != null && _application!.trackingNumber.isNotEmpty)
        ? _application!.trackingNumber
        : widget.trackingNumber;

    final trackingDisplay =
        (effectiveTracking != null && effectiveTracking.isNotEmpty)
        ? effectiveTracking
        : ((_application?.id != null && _application!.id.isNotEmpty)
              ? _application!.id.substring(0, 8)
              : (widget.applicationId ?? 'Details'));

    return Title(
      title: 'Application Details — Nyaya Saathi',
      color: AppColors.primaryBlue,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            context.tr(
              'case_number',
              fallback: 'Case #$trackingDisplay',
              args: {'number': trackingDisplay},
            ),
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => Navigator.pop(context),
          ),
          actions: [
            const LanguageSwitcherButton(),
            if (_application != null && _application!.id.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.share_rounded, size: 20),
                tooltip: context.tr('share_application'),
                onPressed: () => _shareApplication(_application!),
              ),
            const SizedBox(width: 4),
          ],
        ),
        body: _buildBody(isDark, bottomInset),
      ),
    );
  }

  Widget _buildBody(bool isDark, double bottomInset) {
    if (_isLoading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text(
              "Loading application details...",
              style: TextStyle(
                fontSize: 14,
                color: AppColors.textSecondaryLight,
              ),
            ),
          ],
        ),
      );
    }

    if (_errorMessage != null || _application == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline_rounded,
                size: 54,
                color: AppColors.dangerRed,
              ),
              const SizedBox(height: 16),
              Text(
                _errorMessage ?? "Application not found",
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 15,
                ),
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.arrow_back, size: 16),
                    label: const Text("Go Back"),
                  ),
                  const SizedBox(width: 12),
                  ElevatedButton.icon(
                    onPressed: () {
                      final targetTracking =
                          widget.trackingNumber ?? _application?.trackingNumber;
                      if (targetTracking != null && targetTracking.isNotEmpty) {
                        _fetchByTrackingNumber(
                          targetTracking,
                          widget.phoneNumber ??
                              _application?.applicantPhoneNumber,
                        );
                      } else {
                        final targetId =
                            widget.applicationId ?? _application?.id;
                        if (targetId != null) {
                          _fetchApplicationDetails(targetId);
                        }
                      }
                    },
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text("Retry"),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final application = _application!;
    final applicant = application.applicantDetails;
    final resolvedDistrict = DistrictHelper.resolveDistrictName(
      application.applicantDistrictId,
      application.districtName,
    );

    return RefreshIndicator(
      onRefresh: _handleRefresh,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(16, 16, 16, 48 + bottomInset),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── 1. Case Header (Tracking ID, Status, Meta) ───────────
            _buildHeroTrackingCard(
              context,
              application,
              resolvedDistrict,
              isDark,
            ),
            const SizedBox(height: 18),

            // ── Callback Status Card (for Quick Apply / Callback mode) ──
            if (application.isQuickMode) ...[
              _buildCallbackStatusCard(context, application, isDark),
              const SizedBox(height: 18),
            ],

            // ── 2. Interactive Delivery-Style Milestone & Timeline ───
            _buildInteractiveTimelineCard(context, application, isDark),
            const SizedBox(height: 18),

            // ── 3. Assigned Advocate Section (if allocated or in progress) ──
            _buildAdvocateSection(context, application, isDark),
            if (application.assignedAdvocate != null ||
                (application.assignedAdvocateName != null &&
                    application.assignedAdvocateName!.trim().isNotEmpty) ||
                application.status.toUpperCase() == 'ADVOCATE_ASSIGNED')
              const SizedBox(height: 18),

            // ── 4. Applicant Details Card ────────────────────────────
            _buildDetailCard(
              context,
              title: "1. APPLICANT DETAILS",
              icon: Icons.person_outline_rounded,
              isDark: isDark,
              children: [
                _buildRow(
                  "Full Name",
                  applicant.fullName.isNotEmpty
                      ? applicant.fullName
                      : (application.isDetailsPending
                            ? context.tr('details_pending_notice')
                            : 'N/A'),
                ),
                if (applicant.gender.isNotEmpty)
                  _buildRow("Gender", applicant.gender),
                if (applicant.dateOfBirth != null &&
                    applicant.dateOfBirth!.isNotEmpty)
                  _buildRow("Date of Birth", applicant.dateOfBirth!),
                if (applicant.villageOrTown.isUsable)
                  _buildRow("Village / Town", applicant.villageOrTown),
                _buildRow(
                  "District",
                  application.isForwarded
                      ? "${application.currentDistrictName ?? resolvedDistrict} (Transferred from ${application.applicantDistrictName ?? resolvedDistrict})"
                      : (application.currentDistrictName ?? resolvedDistrict),
                ),
                _buildRow(
                  "Phone Number",
                  applicant.phoneNumber.isNotEmpty
                      ? applicant.phoneNumber
                      : application.applicantPhoneNumber,
                ),
                if (applicant.email != null && applicant.email!.isNotEmpty)
                  _buildRow("Email", applicant.email!),
              ],
            ),
            const SizedBox(height: 18),

            // ── 5. Case & Legal Aid Information Card ─────────────────
            _buildDetailCard(
              context,
              title: "2. CASE & GRIEVANCE INFORMATION",
              icon: Icons.gavel_rounded,
              isDark: isDark,
              children: [
                _buildRow(
                  "Category",
                  application.categoryName ?? 'Free Legal Aid',
                ),
                _buildRow(
                  "Case Type",
                  application.caseTypeName ?? 'General Legal Dispute',
                ),
                _buildRow(
                  "Summary of Grievance",
                  application.summaryOfGrievance.trim().isNotEmpty
                      ? application.summaryOfGrievance
                      : (application.isDetailsPending
                            ? context.tr('details_pending_notice')
                            : 'General Grievance (Details recorded)'),
                ),
                if (application.reliefSought != null &&
                    application.reliefSought!.isNotEmpty)
                  _buildRow("Relief Sought", application.reliefSought!),
                _buildRow("Filed On", _formatDateOnly(application.createdAt)),
                _buildRow(
                  "Last Updated",
                  _formatDateTime(application.updatedAt),
                ),
                if (application.withdrawalReason != null &&
                    application.withdrawalReason!.isNotEmpty)
                  _buildRow("Withdrawal Reason", application.withdrawalReason!),
              ],
            ),
            const SizedBox(height: 18),

            // ── 6. Supporting Documents Card ─────────────────────────
            if (application.supportingDocuments.isNotEmpty) ...[
              _buildSupportingDocumentsCard(context, application, isDark),
              const SizedBox(height: 18),
            ],

            // ── 7. PDF Action Card ──────────────────────────────────
            _buildPdfActionCard(context, application, isDark),

            // ── 7. Withdrawal Action Card (Active Applications only) ─
            if (application.statusEnum.isActive) ...[
              const SizedBox(height: 18),
              _buildWithdrawActionCard(context, application, isDark),
            ],
          ],
        ),
      ),
    );
  }

  // ──────────────────────────────────────────────────────────────────────────
  // Callback Status Banner (For Quick Apply / Request a Call)
  // ──────────────────────────────────────────────────────────────────────────
  Widget _buildCallbackStatusCard(
    BuildContext context,
    LegalAidApplication application,
    bool isDark,
  ) {
    final status = application.callbackStatus.toUpperCase();
    final String statusLabel;
    final IconData statusIcon;
    final Color statusColor;

    switch (status) {
      case 'ATTEMPTED':
      case 'CALL_ATTEMPTED':
      case 'CALLBACK_ATTEMPTED':
        statusLabel = context.tr('callback_attempted');
        statusIcon = Icons.phone_callback_rounded;
        statusColor = const Color(0xFFD97706);
        break;
      case 'REACHED':
      case 'DETAILS_COLLECTED':
      case 'CALLBACK_COMPLETED':
        statusLabel = context.tr('callback_details_collected');
        statusIcon = Icons.check_circle_rounded;
        statusColor = const Color(0xFF16A34A);
        break;
      case 'UNREACHABLE':
      case 'CALLBACK_UNREACHABLE':
        statusLabel = context.tr('callback_unreachable');
        statusIcon = Icons.phone_missed_rounded;
        statusColor = const Color(0xFFDC2626);
        break;
      case 'PENDING':
      case 'PENDING_CALL':
      case 'CALLBACK_PENDING':
      default:
        statusLabel = context.tr('callback_waiting');
        statusIcon = Icons.phone_in_talk_rounded;
        statusColor = const Color(0xFF2563EB);
        break;
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface1 : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: statusColor.withValues(alpha: 0.35),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: statusColor.withValues(alpha: isDark ? 0.15 : 0.05),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(statusIcon, size: 18, color: statusColor),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "QUICK APPLY — CALLBACK STATUS",
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.7,
                        color: isDark
                            ? AppColors.textSecondaryDark
                            : AppColors.textSecondaryLight,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      statusLabel,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: isDark
                            ? Colors.white
                            : AppColors.textPrimaryLight,
                      ),
                    ),
                  ],
                ),
              ),
              if (application.callbackAttempts > 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: (isDark ? Colors.white : Colors.black).withValues(
                      alpha: 0.06,
                    ),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    "Attempts: ${application.callbackAttempts}",
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: isDark
                          ? AppColors.textSecondaryDark
                          : AppColors.textSecondaryLight,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            application.isDetailsPending
                ? "An SLSA representative will call you on your registered phone number to collect case details and complete your legal aid application."
                : "Your case details have been successfully recorded by SLSA staff and your legal aid application is actively proceeding.",
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              color: isDark
                  ? AppColors.textSecondaryDark
                  : AppColors.textSecondaryLight,
            ),
          ),
        ],
      ),
    );
  }

  // ──────────────────────────────────────────────────────────────────────────
  // Supporting Documents Card (Authenticated Signed URLs vs Masked Tracking)
  // ──────────────────────────────────────────────────────────────────────────
  Widget _buildSupportingDocumentsCard(
    BuildContext context,
    LegalAidApplication application,
    bool isDark,
  ) {
    final isAuthenticated = context.watch<AuthProvider>().isAuthenticated;
    final isMaskedView = !isAuthenticated || application.isDocumentsMasked;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface1 : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? AppColors.borderDarkSubtle : const Color(0xFFE2E8F0),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.folder_copy_outlined,
                color: isDark ? AppColors.darkPrimary : AppColors.primaryBlue,
                size: 20,
              ),
              const SizedBox(width: 8),
              Text(
                '3. SUPPORTING DOCUMENTS',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.6,
                  color: isDark
                      ? AppColors.textSecondaryDark
                      : AppColors.textSecondaryLight,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < application.supportingDocuments.length; i++) ...[
            if (i > 0) const Divider(height: 16),
            _buildSupportingDocumentRow(
              context,
              application,
              application.supportingDocuments[i],
              isMaskedView: isMaskedView,
              isDark: isDark,
            ),
          ],
          if (isMaskedView) ...[
            const SizedBox(height: 14),
            Builder(
              builder: (context) {
                final showUnmaskError =
                    isAuthenticated && _unmaskError != null;
                final bannerColor = showUnmaskError
                    ? AppColors.dangerRed
                    : (isDark ? AppColors.darkPrimary : AppColors.primaryBlue);
                final showSignInAction =
                    !isAuthenticated || _unmaskErrorCode == 'UNAUTHORIZED';
                return Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: bannerColor.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: bannerColor.withValues(alpha: 0.25),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            showUnmaskError
                                ? Icons.error_outline_rounded
                                : Icons.lock_outline_rounded,
                            size: 16,
                            color: bannerColor,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              isAuthenticated
                                  ? (_unmaskError ??
                                        'Supporting documents are masked in tracking view. Open this application from My Applications to view or download supporting documents.')
                                  : 'Sign in to view supporting documents and generate the full Application PDF with supporting documents included.',
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.35,
                                color: isDark
                                    ? AppColors.textPrimaryDark
                                    : AppColors.textPrimaryLight,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (showUnmaskError && !showSignInAction) ...[
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: _isRetryingUnmask
                                ? null
                                : _retryUnmaskSupportingDocuments,
                            icon: _isRetryingUnmask
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.refresh_rounded, size: 16),
                            label: const Text('Retry'),
                          ),
                        ),
                      ],
                      if (showSignInAction) ...[
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: () {
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const LoginScreen(),
                                ),
                              );
                            },
                            icon: const Icon(Icons.login_rounded, size: 16),
                            label: const Text('Sign In'),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSupportingDocumentRow(
    BuildContext context,
    LegalAidApplication application,
    SupportingDocument doc, {
    required bool isMaskedView,
    required bool isDark,
  }) {
    final title = doc.displayLabel;
    final isLoadingThis = _loadingDocumentId == doc.id;

    return Row(
      children: [
        Icon(
          doc.isPdf ? Icons.picture_as_pdf_outlined : Icons.image_outlined,
          size: 20,
          color: isDark ? AppColors.darkPrimary : AppColors.primaryBlue,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: isDark
                      ? AppColors.textPrimaryDark
                      : AppColors.textPrimaryLight,
                ),
              ),
              if (!isMaskedView && doc.fileName.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  doc.fileSizeInBytes > 0
                      ? '${doc.fileName} • ${_formatFileSize(doc.fileSizeInBytes)}'
                      : doc.fileName,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: isDark
                        ? AppColors.textSecondaryDark
                        : AppColors.textSecondaryLight,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (isMaskedView)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: (doc.isVerified ? Colors.green : Colors.blueGrey)
                  .withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              doc.isVerified ? 'Verified' : 'Uploaded',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: doc.isVerified
                    ? Colors.green.shade700
                    : (isDark
                          ? AppColors.textSecondaryDark
                          : AppColors.textSecondaryLight),
              ),
            ),
          )
        else
          TextButton.icon(
            onPressed: isLoadingThis
                ? null
                : () => _handlePreviewDocument(application, doc),
            icon: isLoadingThis
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.visibility_outlined, size: 16),
            label: const Text('View'),
          ),
      ],
    );
  }

  String _formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  Future<Uint8List> _resolveAndDownloadDocumentBytes({
    required String applicationId,
    required SupportingDocument doc,
    bool fetchSignedUrlIfMissing = false,
  }) async {
    String? signedUrl = doc.signedUrl;
    if (fetchSignedUrlIfMissing && (signedUrl == null || signedUrl.isEmpty)) {
      final signedDocs = await _repository.getSignedDocumentUrls(
        applicationId,
        documentId: doc.id,
      );
      final match =
          signedDocs.where((d) => d.id == doc.id).firstOrNull ??
          signedDocs.firstOrNull;
      signedUrl = match?.signedUrl;
    }

    final docLabel = doc.displayLabel.isNotEmpty
        ? doc.displayLabel
        : doc.fileName;

    if (signedUrl == null || signedUrl.isEmpty) {
      throw ApplicationException(
        code: 'TRY_AGAIN',
        message: docLabel.isNotEmpty
            ? 'Unable to generate a signed download URL for $docLabel.'
            : 'Unable to generate a signed download URL.',
      );
    }

    final bytes = await _repository.downloadDocumentBytes(signedUrl);
    if (bytes == null || bytes.isEmpty) {
      throw ApplicationException(
        code: 'TRY_AGAIN',
        message: docLabel.isNotEmpty
            ? 'Unable to download supporting document: $docLabel.'
            : 'Unable to download supporting document.',
      );
    }

    return bytes;
  }

  Future<void> _handlePreviewDocument(
    LegalAidApplication application,
    SupportingDocument doc,
  ) async {
    if (_loadingDocumentId != null) return;
    setState(() => _loadingDocumentId = doc.id);

    try {
      final bytes = await _resolveAndDownloadDocumentBytes(
        applicationId: application.id,
        doc: doc,
        fetchSignedUrlIfMissing: true,
      );

      if (!mounted) return;

      if (doc.isPdf) {
        await _showDocumentPreviewDialog(
          doc: doc,
          child: SizedBox(
            height: MediaQuery.of(context).size.height * 0.72,
            child: PdfPreview(
              build: (_) async => bytes,
              canChangeOrientation: false,
              canChangePageFormat: false,
              allowSharing: true,
            ),
          ),
        );
      } else {
        await _showDocumentPreviewDialog(
          doc: doc,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.7,
            ),
            child: InteractiveViewer(
              child: Image.memory(bytes, fit: BoxFit.contain),
            ),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e is ApplicationException
                ? e.message
                : 'Unable to open supporting document.',
          ),
          backgroundColor: AppColors.dangerRed,
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _loadingDocumentId = null);
      }
    }
  }

  Future<void> _showDocumentPreviewDialog({
    required SupportingDocument doc,
    required Widget child,
  }) {
    final title = doc.fileName.isNotEmpty ? doc.fileName : doc.displayLabel;
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              child,
            ],
          ),
        ),
      ),
    );
  }

  // ──────────────────────────────────────────────────────────────────────────
  // PDF Action Card (Form PDF Export)
  // ──────────────────────────────────────────────────────────────────────────
  Widget _buildPdfActionCard(
    BuildContext context,
    LegalAidApplication application,
    bool isDark,
  ) {
    final isPending = application.isDetailsPending;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface1 : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? AppColors.borderDarkSubtle : const Color(0xFFE2E8F0),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.picture_as_pdf_rounded,
                color: isPending
                    ? (isDark ? Colors.grey.shade600 : Colors.grey.shade400)
                    : (isDark ? AppColors.darkPrimary : AppColors.primaryBlue),
                size: 20,
              ),
              const SizedBox(width: 8),
              Text(
                context.tr('download_form_pdf'),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: isDark
                      ? AppColors.textPrimaryDark
                      : AppColors.textPrimaryLight,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (isPending) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: isDark ? 0.12 : 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.amber.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 16,
                    color: isDark
                        ? Colors.amber.shade300
                        : Colors.amber.shade800,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      context.tr('pdf_disabled_details_pending'),
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: isDark
                            ? Colors.amber.shade200
                            : Colors.amber.shade900,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ] else ...[
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _isExportingPdf
                    ? null
                    : () => _handleDownloadPdf(application),
                icon: _isExportingPdf
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.download_rounded, size: 16),
                label: Text(context.tr('download_form_pdf')),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _handleDownloadPdf(LegalAidApplication application) async {
    if (_isExportingPdf) return;
    final isAuthenticated = context.read<AuthProvider>().isAuthenticated;
    final isMaskedView = !isAuthenticated || application.isDocumentsMasked;
    setState(() => _isExportingPdf = true);

    try {
      var effectiveApp = isMaskedView
          ? application.copyWith(isDocumentsMasked: true)
          : application;

      Future<Uint8List?> Function(SupportingDocument doc)? readDocumentBytes;
      if (!isMaskedView && effectiveApp.supportingDocuments.isNotEmpty) {
        final signedDocs = await _repository.getSignedDocumentUrls(
          effectiveApp.id,
        );
        if (signedDocs.isNotEmpty) {
          final signedById = {for (final d in signedDocs) d.id: d};
          final updatedDocs = effectiveApp.supportingDocuments.map((doc) {
            final signed = signedById[doc.id];
            return signed != null
                ? doc.copyWith(signedUrl: signed.signedUrl)
                : doc;
          }).toList();
          effectiveApp = effectiveApp.copyWith(supportingDocuments: updatedDocs);
        }
        readDocumentBytes = (doc) => _resolveAndDownloadDocumentBytes(
          applicationId: effectiveApp.id,
          doc: doc,
        );
      }

      final bytes = await PdfGeneratorService.generateApplicationPdf(
        effectiveApp,
        readDocumentBytes: readDocumentBytes,
      );

      final rawId = application.trackingNumber.isNotEmpty
          ? application.trackingNumber
          : (application.id.isNotEmpty ? application.id : 'application');
      final safeId = rawId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
      final filename = 'SLSA_Application_$safeId.pdf';

      if (widget.onExportPdf != null) {
        await widget.onExportPdf!(bytes, filename);
      } else {
        await Printing.layoutPdf(onLayout: (_) async => bytes, name: filename);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e is ApplicationException
                ? e.message
                : context.tr('pdf_export_error'),
          ),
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

  // ──────────────────────────────────────────────────────────────────────────
  // Hero Header Tracking Card (Clean Elevation & Hierarchy)
  // ──────────────────────────────────────────────────────────────────────────
  Widget _buildHeroTrackingCard(
    BuildContext context,
    LegalAidApplication application,
    String resolvedDistrict,
    bool isDark,
  ) {
    final trackingId = application.trackingNumber.isNotEmpty
        ? application.trackingNumber
        : (application.id.isNotEmpty
              ? 'ID: ${application.id.substring(0, 10)}...'
              : 'Submitted');

    final categoryText = application.categoryName ?? 'Legal Aid';

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface1 : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark ? AppColors.borderDarkSubtle : const Color(0xFFE2E8F0),
          width: 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.04),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Row 1: Header Category Label + Status Badge
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color:
                      (isDark ? AppColors.darkPrimary : AppColors.primaryBlue)
                          .withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.shield_outlined,
                      size: 13,
                      color: isDark
                          ? AppColors.darkPrimary
                          : AppColors.primaryBlue,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      "CASE TRACKING",
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.8,
                        color: isDark
                            ? AppColors.darkPrimary
                            : AppColors.primaryBlue,
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              Wrap(
                spacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (application.isDetailsPending)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.amber.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.amber.shade700,
                          width: 0.8,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.hourglass_top_rounded,
                            size: 12,
                            color: Colors.amber.shade800,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            context.tr('details_pending_badge'),
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.amber.shade900,
                            ),
                          ),
                        ],
                      ),
                    ),
                  StatusBadge(status: application.status),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),

          // Row 2: Prominent Tracking ID Container with Elevated Surface
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: isDark ? AppColors.darkSurface2 : const Color(0xFFF1F5F9),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isDark ? AppColors.borderDark : const Color(0xFFE2E8F0),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        "TRACKING ID",
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.6,
                          color: isDark
                              ? AppColors.textSecondaryDark
                              : AppColors.textSecondaryLight,
                        ),
                      ),
                      const SizedBox(height: 2),
                      SelectableText(
                        trackingId,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w800,
                          fontSize: 16.5,
                          letterSpacing: 1.0,
                          color: isDark
                              ? AppColors.skyBlue
                              : AppColors.primaryDark,
                        ),
                      ),
                    ],
                  ),
                ),
                Material(
                  color:
                      (isDark ? AppColors.darkPrimary : AppColors.primaryBlue)
                          .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () =>
                        _copyToClipboard(context, trackingId, "Tracking ID"),
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Icon(
                        Icons.copy_rounded,
                        size: 17,
                        color: isDark
                            ? AppColors.darkPrimary
                            : AppColors.primaryBlue,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // Row 3: Date Applied & District SLSA
          Row(
            children: [
              Icon(
                Icons.calendar_today_rounded,
                size: 13.5,
                color: isDark
                    ? AppColors.textSecondaryDark
                    : AppColors.textSecondaryLight,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  "Filed: ${_formatDateOnly(application.createdAt)}",
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: isDark
                        ? AppColors.textSecondaryDark
                        : AppColors.textSecondaryLight,
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Icon(
                Icons.location_on_rounded,
                size: 13.5,
                color: isDark
                    ? AppColors.textSecondaryDark
                    : AppColors.textSecondaryLight,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  application.currentDistrictName ?? resolvedDistrict,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: isDark
                        ? AppColors.textSecondaryDark
                        : AppColors.textSecondaryLight,
                  ),
                ),
              ),
              if (application.isForwarded) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color:
                        (isDark ? AppColors.amberGold : AppColors.warningOrange)
                            .withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color:
                          (isDark
                                  ? AppColors.amberGold
                                  : AppColors.warningOrange)
                              .withValues(alpha: 0.4),
                    ),
                  ),
                  child: Text(
                    "Transferred",
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: isDark
                          ? AppColors.amberGold
                          : AppColors.warningOrange,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          Divider(
            height: 1,
            color: isDark
                ? AppColors.borderDarkSubtle
                : const Color(0xFFF1F5F9),
          ),
          const SizedBox(height: 12),

          // Row 4: Legal Aid Category & Case Type badges
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _buildInfoBadge(
                icon: Icons.category_rounded,
                label: categoryText,
                color: isDark ? AppColors.mintGreen : AppColors.successGreen,
                isDark: isDark,
              ),
              if (application.caseTypeName != null &&
                  application.caseTypeName!.trim().isNotEmpty)
                _buildInfoBadge(
                  icon: Icons.gavel_rounded,
                  label: application.caseTypeName!,
                  color: isDark ? AppColors.darkPrimary : AppColors.primaryBlue,
                  isDark: isDark,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildInfoBadge({
    required IconData icon,
    required String label,
    required Color color,
    required bool isDark,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.15 : 0.1),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: isDark ? 0.35 : 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  // ──────────────────────────────────────────────────────────────────────────
  // Interactive Product / Logistics-Style Stepper & Status Timeline
  // ──────────────────────────────────────────────────────────────────────────
  Widget _buildInteractiveTimelineCard(
    BuildContext context,
    LegalAidApplication application,
    bool isDark,
  ) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface1 : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark ? AppColors.borderDarkSubtle : const Color(0xFFE2E8F0),
          width: 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.03),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Timeline Header
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color:
                      (isDark ? AppColors.darkPrimary : AppColors.primaryBlue)
                          .withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.route_rounded,
                  size: 16,
                  color: isDark ? AppColors.darkPrimary : AppColors.primaryBlue,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  "STATUS PROGRESS & TIMELINE",
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 12.5,
                    letterSpacing: 0.5,
                    color: isDark ? AppColors.skyBlue : AppColors.primaryBlue,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (_isLoadingHistory)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 1.8),
                ),
            ],
          ),
          const SizedBox(height: 18),

          // ── Lifecycle Stepper Progress Bar (Milestones with Animated Glow) ──
          RepaintBoundary(
            child: _buildMilestoneTracker(application.status, isDark),
          ),
          const SizedBox(height: 20),
          Divider(
            height: 1,
            color: isDark
                ? AppColors.borderDarkSubtle
                : const Color(0xFFF1F5F9),
          ),
          const SizedBox(height: 16),

          // ── Detailed Event Log (Vertical Track) ───────────────────
          Row(
            children: [
              Icon(
                Icons.history_toggle_off_rounded,
                size: 14,
                color: isDark
                    ? AppColors.textSecondaryDark
                    : AppColors.textSecondaryLight,
              ),
              const SizedBox(width: 6),
              Text(
                "Activity & Status History Log",
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: isDark
                      ? AppColors.textSecondaryDark
                      : AppColors.textSecondaryLight,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          if (_statusHistory.isEmpty) ...[
            _buildSingleHistoryNode(
              title: application.status.replaceAll('_', ' '),
              statusKey: application.status,
              remarks:
                  "Your application was registered with Sikkim SLSA and is currently active.",
              dateTime: _formatDateTime(application.createdAt),
              isFirst: true,
              isLast: true,
              isDark: isDark,
            ),
          ] else ...[
            ListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _statusHistory.length,
              itemBuilder: (context, index) {
                final item = _statusHistory[index];
                final rawStatus = (item['new_status'] ?? '').toString();
                final statusTitle = rawStatus
                    .replaceAll('_', ' ')
                    .toUpperCase();
                final createdAt = item['created_at']?.toString();
                final remarks = item['remarks']?.toString();
                final isFirst = index == 0;
                final isLast = index == _statusHistory.length - 1;

                return _buildSingleHistoryNode(
                  title: statusTitle.isNotEmpty
                      ? statusTitle
                      : 'STATUS UPDATED',
                  statusKey: rawStatus,
                  remarks: remarks,
                  dateTime: _formatDateTime(createdAt),
                  isFirst: isFirst,
                  isLast: isLast,
                  isDark: isDark,
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  // ── Multi-stage Milestone Progress Bar with Glow Animation ───────────────
  Widget _buildMilestoneTracker(String status, bool isDark) {
    int currentStage = 1;
    final upperStatus = status.toUpperCase();

    if (upperStatus == 'SUBMITTED') {
      currentStage = 1;
    } else if (upperStatus == 'UNDER_REVIEW' ||
        upperStatus == 'UNDER_SCRUTINY') {
      currentStage = 2;
    } else if (upperStatus == 'ADVOCATE_ASSIGNED' ||
        upperStatus == 'ADVOCATE_ACCEPTED') {
      currentStage = 3;
    } else if (upperStatus == 'HEARING_SCHEDULED' ||
        upperStatus == 'IN_PROGRESS' ||
        upperStatus == 'ACTION_TAKEN') {
      currentStage = 4;
    } else if (upperStatus == 'RESOLVED' || upperStatus == 'DISPOSED') {
      currentStage = 5;
    } else if (upperStatus == 'REJECTED' || upperStatus == 'WITHDRAWN') {
      currentStage = 2;
    }

    final isRejected = upperStatus == 'REJECTED';
    final isWithdrawn = upperStatus == 'WITHDRAWN';

    final stages = [
      {'title': 'Applied', 'icon': Icons.assignment_turned_in_rounded},
      {'title': 'Scrutiny', 'icon': Icons.fact_check_rounded},
      {'title': 'Advocate', 'icon': Icons.shield_rounded},
      {'title': 'Action', 'icon': Icons.gavel_rounded},
      {'title': 'Resolved', 'icon': Icons.verified_rounded},
    ];

    final successCol = isDark ? AppColors.mintGreen : AppColors.successGreen;
    final activeCol = isDark ? AppColors.darkPrimary : AppColors.primaryBlue;
    final upcomingNodeCol = isDark
        ? AppColors.darkSurface2
        : const Color(0xFFF1F5F9);
    final upcomingBorderCol = isDark
        ? AppColors.darkSurface3
        : const Color(0xFFCBD5E1);
    final upcomingLineCol = isDark
        ? AppColors.darkSurface3
        : const Color(0xFFE2E8F0);
    final upcomingIconCol = isDark
        ? AppColors.textSecondaryDark
        : const Color(0xFF94A3B8);

    return LayoutBuilder(
      builder: (context, constraints) {
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: List.generate(stages.length, (idx) {
            final stageIndex = idx + 1;
            final isCompleted = stageIndex < currentStage;
            final isCurrent =
                stageIndex == currentStage && !isRejected && !isWithdrawn;
            Color nodeColor;
            Color iconColor;
            Color borderColor;

            if (isCompleted) {
              nodeColor = successCol;
              borderColor = successCol;
              iconColor = Colors.white;
            } else if (isCurrent) {
              nodeColor = activeCol;
              borderColor = Colors.white;
              iconColor = Colors.white;
            } else if (isRejected && stageIndex == currentStage) {
              nodeColor = isDark ? AppColors.roseRed : AppColors.dangerRed;
              borderColor = Colors.white;
              iconColor = Colors.white;
            } else if (isWithdrawn && stageIndex == currentStage) {
              nodeColor = Colors.blueGrey;
              borderColor = Colors.white;
              iconColor = Colors.white;
            } else {
              nodeColor = upcomingNodeCol;
              borderColor = upcomingBorderCol;
              iconColor = upcomingIconCol;
            }

            return Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: 34,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        // 1. Connecting horizontal lines (Positioned.fill ensures full width)
                        Positioned.fill(
                          child: Row(
                            children: [
                              Expanded(
                                child: Container(
                                  height: 3.0,
                                  color: idx == 0
                                      ? Colors.transparent
                                      : (stageIndex <= currentStage
                                            ? successCol
                                            : upcomingLineCol),
                                ),
                              ),
                              Expanded(
                                child: Container(
                                  height: 3.0,
                                  color: idx == stages.length - 1
                                      ? Colors.transparent
                                      : (stageIndex < currentStage
                                            ? successCol
                                            : upcomingLineCol),
                                ),
                              ),
                            ],
                          ),
                        ),

                        // 2. Animated Glow Shadow (behind the active node bubble)
                        if (isCurrent)
                          AnimatedBuilder(
                            animation: _glowController,
                            builder: (context, child) {
                              final glowVal = _glowController.value;
                              return Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  boxShadow: [
                                    BoxShadow(
                                      color: activeCol.withValues(
                                        alpha: 0.35 + 0.35 * glowVal,
                                      ),
                                      blurRadius: 8 + 8 * glowVal,
                                      spreadRadius: 1 + 2.5 * glowVal,
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),

                        // 3. Node Bubble
                        isCurrent
                            ? Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: nodeColor,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: borderColor,
                                    width: 2,
                                  ),
                                ),
                                child: Center(
                                  child: Icon(
                                    stages[idx]['icon'] as IconData,
                                    size: 15,
                                    color: iconColor,
                                  ),
                                ),
                              )
                            : Container(
                                width: 28,
                                height: 28,
                                decoration: BoxDecoration(
                                  color: nodeColor,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: borderColor,
                                    width: 1.5,
                                  ),
                                ),
                                child: Center(
                                  child: Icon(
                                    isCompleted
                                        ? Icons.check_rounded
                                        : (stages[idx]['icon'] as IconData),
                                    size: 14,
                                    color: iconColor,
                                  ),
                                ),
                              ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    stages[idx]['title'] as String,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: (isCurrent || isCompleted)
                          ? FontWeight.bold
                          : FontWeight.w500,
                      color: isCurrent
                          ? activeCol
                          : (isCompleted
                                ? successCol
                                : (isDark
                                      ? AppColors.textSecondaryDark
                                      : AppColors.textSecondaryLight)),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            );
          }),
        );
      },
    );
  }

  // ── Single Vertical Track Node (Continuous Rail) ───────────────────────────
  Widget _buildSingleHistoryNode({
    required String title,
    required String statusKey,
    required String? remarks,
    required String dateTime,
    required bool isFirst,
    required bool isLast,
    required bool isDark,
  }) {
    Color statusColor = isDark ? AppColors.darkPrimary : AppColors.primaryBlue;
    IconData statusIcon = Icons.update_rounded;

    final key = statusKey.toUpperCase();
    if (key.contains('SUBMITTED')) {
      statusColor = isDark ? AppColors.skyBlue : AppColors.primaryBlue;
      statusIcon = Icons.assignment_turned_in_rounded;
    } else if (key.contains('REVIEW') || key.contains('SCRUTINY')) {
      statusColor = isDark ? AppColors.amberGold : const Color(0xFFF59E0B);
      statusIcon = Icons.fact_check_rounded;
    } else if (key.contains('ADVOCATE') || key.contains('ASSIGNED')) {
      statusColor = isDark ? AppColors.mintGreen : AppColors.successGreen;
      statusIcon = Icons.shield_rounded;
    } else if (key.contains('RESOLVED') || key.contains('COMPLETED')) {
      statusColor = isDark ? AppColors.mintGreen : const Color(0xFF10B981);
      statusIcon = Icons.verified_rounded;
    } else if (key.contains('REJECTED')) {
      statusColor = isDark ? AppColors.roseRed : AppColors.dangerRed;
      statusIcon = Icons.cancel_rounded;
    } else if (key.contains('WITHDRAWN')) {
      statusColor = Colors.blueGrey;
      statusIcon = Icons.remove_circle_outline_rounded;
    }

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Left track with node bullet + vertical rail line
          Column(
            children: [
              Container(
                width: isFirst ? 26 : 20,
                height: isFirst ? 26 : 20,
                margin: EdgeInsets.only(top: isFirst ? 0 : 3),
                decoration: BoxDecoration(
                  color: isFirst
                      ? statusColor
                      : statusColor.withValues(alpha: isDark ? 0.2 : 0.15),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: statusColor,
                    width: isFirst ? 2 : 1.5,
                  ),
                ),
                child: Center(
                  child: isFirst
                      ? Icon(statusIcon, size: 13, color: Colors.white)
                      : Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: statusColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                ),
              ),
              if (!isLast)
                Expanded(
                  child: Container(
                    width: 2,
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    color: isDark
                        ? AppColors.borderDark
                        : const Color(0xFFCBD5E1),
                  ),
                ),
            ],
          ),
          const SizedBox(width: 14),

          // Right Content: Sleek timeline typography (no heavy outer card box)
          Expanded(
            child: Container(
              margin: const EdgeInsets.only(bottom: 18),
              padding: isFirst
                  ? const EdgeInsets.all(12)
                  : const EdgeInsets.only(bottom: 4),
              decoration: isFirst
                  ? BoxDecoration(
                      color: isDark
                          ? AppColors.darkSurface2
                          : const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: isDark
                            ? statusColor.withValues(alpha: 0.35)
                            : const Color(0xFFE2E8F0),
                        width: 1.0,
                      ),
                    )
                  : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                            color: isFirst
                                ? statusColor
                                : (isDark
                                      ? AppColors.textPrimaryDark
                                      : AppColors.primaryDark),
                          ),
                        ),
                      ),
                      if (isFirst)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            "Latest",
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: statusColor,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Icon(
                        Icons.access_time_rounded,
                        size: 12,
                        color: isDark
                            ? AppColors.textSecondaryDark
                            : AppColors.textSecondaryLight,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        dateTime,
                        style: TextStyle(
                          fontSize: 11,
                          color: isDark
                              ? AppColors.textSecondaryDark
                              : AppColors.textSecondaryLight,
                        ),
                      ),
                    ],
                  ),
                  if (remarks != null && remarks.trim().isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: isDark
                            ? AppColors.darkSurface3
                            : const Color(0xFFEFF6FF),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: isDark
                              ? AppColors.borderDarkSubtle
                              : const Color(0xFFBFDBFE),
                          width: 0.8,
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.chat_bubble_outline_rounded,
                            size: 13,
                            color: isDark
                                ? AppColors.skyBlue
                                : AppColors.primaryBlue,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              remarks.trim(),
                              style: TextStyle(
                                fontSize: 11.5,
                                height: 1.35,
                                color: isDark
                                    ? AppColors.textPrimaryDark
                                    : const Color(0xFF1E3A8A),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ──────────────────────────────────────────────────────────────────────────
  // Advocate Section
  // ──────────────────────────────────────────────────────────────────────────
  Widget _buildAdvocateSection(
    BuildContext context,
    LegalAidApplication application,
    bool isDark,
  ) {
    final bool hasAdvocate =
        application.assignedAdvocate != null ||
        (application.assignedAdvocateName != null &&
            application.assignedAdvocateName!.trim().isNotEmpty);
    final bool isAdvocateAssignedStatus =
        application.status.toUpperCase() == 'ADVOCATE_ASSIGNED';

    if (hasAdvocate) {
      return _buildAssignedAdvocateCard(context, application, isDark);
    } else if (isAdvocateAssignedStatus) {
      return _buildAdvocateFallbackCard(context, application, isDark);
    }

    return const SizedBox.shrink();
  }

  Widget _buildAssignedAdvocateCard(
    BuildContext context,
    LegalAidApplication application,
    bool isDark,
  ) {
    final advocate = application.assignedAdvocate;
    final String advocateName =
        advocate?.fullName ??
        application.assignedAdvocateName.orPlaceholder(
          'Assigned Panel Advocate',
        );
    final String enrollmentNumber =
        advocate?.enrollmentNumber.isNotEmpty == true
        ? advocate!.enrollmentNumber
        : 'Sikkim State Bar Council Panel';
    final String? primaryPhone =
        advocate?.primaryPhoneNumber.trim().isNotEmpty == true
        ? advocate!.primaryPhoneNumber.trim()
        : null;
    final String? secondaryPhone = advocate?.secondaryPhoneNumber;
    final String? email = advocate?.primaryEmail;
    final String? officeAddress = advocate?.officeAddress;
    final int experience = advocate?.experienceYears ?? 0;

    final nameParts = advocateName
        .replaceAll(RegExp(r'^Adv\.?\s*', caseSensitive: false), '')
        .trim()
        .split(' ');
    final initials = nameParts.length > 1
        ? '${nameParts[0][0]}${nameParts[1][0]}'.toUpperCase()
        : (nameParts.isNotEmpty && nameParts[0].isNotEmpty
              ? nameParts[0][0].toUpperCase()
              : 'A');

    final accentCol = isDark ? AppColors.mintGreen : AppColors.successGreen;

    return Container(
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface2 : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: accentCol.withValues(alpha: isDark ? 0.35 : 0.4),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: accentCol.withValues(alpha: isDark ? 0.08 : 0.08),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Banner: Distinctive Accent Bar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: accentCol.withValues(alpha: isDark ? 0.18 : 0.1),
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(17),
                topRight: Radius.circular(17),
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.shield_rounded, color: accentCol, size: 19),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    "ASSIGNED LEGAL AID ADVOCATE",
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                      letterSpacing: 0.6,
                      color: accentCol,
                    ),
                  ),
                ),
                AdvocateAcceptanceBadge(
                  status: application.advocateAcceptanceStatus,
                ),
              ],
            ),
          ),

          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Advocate Profile Row
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 28,
                      backgroundColor:
                          (isDark
                                  ? AppColors.darkPrimary
                                  : AppColors.primaryBlue)
                              .withValues(alpha: isDark ? 0.25 : 0.12),
                      child: Text(
                        initials,
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.bold,
                          color: isDark
                              ? AppColors.skyBlue
                              : AppColors.primaryBlue,
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            advocateName.toLowerCase().startsWith('adv')
                                ? advocateName
                                : "Adv. $advocateName",
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16.5,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Row(
                            children: [
                              Icon(
                                Icons.badge_outlined,
                                size: 13.5,
                                color: isDark
                                    ? AppColors.textSecondaryDark
                                    : AppColors.textSecondaryLight,
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  "Bar Reg: $enrollmentNumber",
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: isDark
                                        ? AppColors.textSecondaryDark
                                        : AppColors.textSecondaryLight,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                          if (application.assignedAt != null &&
                              application.assignedAt!.isNotEmpty) ...[
                            const SizedBox(height: 3),
                            Row(
                              children: [
                                Icon(
                                  Icons.event_available_rounded,
                                  size: 13.5,
                                  color: isDark
                                      ? AppColors.textSecondaryDark
                                      : AppColors.textSecondaryLight,
                                ),
                                const SizedBox(width: 5),
                                Expanded(
                                  child: Text(
                                    "Assigned: ${_formatDateOnly(application.assignedAt)}",
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: isDark
                                          ? AppColors.textSecondaryDark
                                          : AppColors.textSecondaryLight,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                          if (experience > 0) ...[
                            const SizedBox(height: 5),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color:
                                    (isDark
                                            ? AppColors.amberGold
                                            : AppColors.accentGold)
                                        .withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.workspace_premium_rounded,
                                    size: 13,
                                    color: isDark
                                        ? AppColors.amberGold
                                        : AppColors.accentGold,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    "${experience.humanizedCount()} Years Bar Experience",
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: isDark
                                          ? AppColors.amberGold
                                          : AppColors.accentGold,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 16),

                // ── Direct High-Priority Quick Action Buttons ──
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: () {
                          final phone =
                              primaryPhone ?? PhoneUtils.nalsaHelplineNumber;
                          _dialNumber(context, phone);
                        },
                        icon: const Icon(Icons.phone_rounded, size: 16),
                        label: Text(
                          primaryPhone != null
                              ? "Call Advocate"
                              : "Call Helpline",
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: accentCol,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          final details =
                              "Advocate: $advocateName\n"
                              "Bar Reg: $enrollmentNumber\n"
                              "${primaryPhone != null ? 'Phone: $primaryPhone\n' : ''}"
                              "${email != null ? 'Email: $email\n' : ''}"
                              "Case Ref: #${application.trackingNumber}";
                          _copyToClipboard(
                            context,
                            details,
                            "Advocate contact info",
                          );
                        },
                        icon: const Icon(Icons.copy_rounded, size: 15),
                        label: const Text(
                          "Copy Details",
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          side: BorderSide(
                            color: isDark
                                ? AppColors.borderDark
                                : const Color(0xFFCBD5E1),
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 16),
                Divider(
                  height: 1,
                  color: isDark
                      ? AppColors.borderDarkSubtle
                      : const Color(0xFFF1F5F9),
                ),
                const SizedBox(height: 14),

                Text(
                  "Connect with your Advocate",
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: isDark ? AppColors.skyBlue : AppColors.primaryBlue,
                  ),
                ),
                const SizedBox(height: 10),

                // Primary Phone
                if (primaryPhone != null && primaryPhone.isNotEmpty)
                  _buildAdvocateContactRow(
                    context: context,
                    icon: Icons.phone_rounded,
                    iconColor: accentCol,
                    title: "Primary Phone",
                    value: primaryPhone,
                    copyValue: primaryPhone,
                    copyLabel: "Phone number",
                    isDark: isDark,
                  )
                else
                  _buildAdvocateContactRow(
                    context: context,
                    icon: Icons.phone_rounded,
                    iconColor: isDark
                        ? AppColors.textSecondaryDark
                        : AppColors.textSecondaryLight,
                    title: "Advocate Phone",
                    value: "Available via SLSA Helpline (15100)",
                    copyValue: "15100",
                    copyLabel: "SLSA Helpline",
                    isDark: isDark,
                  ),

                // Secondary Phone
                if (secondaryPhone != null && secondaryPhone.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  _buildAdvocateContactRow(
                    context: context,
                    icon: Icons.phone_android_rounded,
                    iconColor: isDark
                        ? AppColors.darkPrimary
                        : AppColors.primaryBlue,
                    title: "Alternate Phone",
                    value: secondaryPhone,
                    copyValue: secondaryPhone,
                    copyLabel: "Alternate phone number",
                    isDark: isDark,
                  ),
                ],

                // Email
                if (email != null && email.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  _buildAdvocateContactRow(
                    context: context,
                    icon: Icons.email_outlined,
                    iconColor: isDark
                        ? AppColors.coralOrange
                        : Colors.deepOrange,
                    title: "Email Address",
                    value: email,
                    copyValue: email,
                    copyLabel: "Email address",
                    isDark: isDark,
                  ),
                ],

                // Office Address
                if (officeAddress != null && officeAddress.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  _buildAdvocateContactRow(
                    context: context,
                    icon: Icons.location_on_outlined,
                    iconColor: isDark ? const Color(0xFFA78BFA) : Colors.purple,
                    title: "Chamber / Office Address",
                    value: officeAddress,
                    copyValue: officeAddress,
                    copyLabel: "Office address",
                    isDark: isDark,
                  ),
                ],

                const SizedBox(height: 14),

                // Free consultation notice callout
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isDark
                        ? AppColors.darkSurface3
                        : const Color(0xFFF0F7FF),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: isDark
                          ? AppColors.borderDarkSubtle
                          : const Color(0xFFBFDBFE),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 18,
                        color: isDark
                            ? AppColors.skyBlue
                            : AppColors.primaryBlue,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          "Advocate consultation under Sikkim SLSA is 100% free of charge. Please quote your Tracking No. (#${application.trackingNumber.isNotEmpty ? application.trackingNumber : application.id.substring(0, 8)}) when calling.",
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.4,
                            color: isDark
                                ? AppColors.textPrimaryDark
                                : const Color(0xFF1E3A8A),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 12),

                // Change Request button
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () => _showAdvocateChangeDialog(context),
                    icon: Icon(
                      Icons.swap_horiz,
                      size: 15,
                      color: isDark
                          ? AppColors.amberGold
                          : Colors.amber.shade900,
                    ),
                    label: Text(
                      "Request Advocate Change",
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: isDark
                            ? AppColors.amberGold
                            : Colors.amber.shade900,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAdvocateFallbackCard(
    BuildContext context,
    LegalAidApplication application,
    bool isDark,
  ) {
    final amberCol = isDark ? AppColors.amberGold : Colors.amber.shade700;

    return Container(
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface2 : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: amberCol.withValues(alpha: isDark ? 0.4 : 0.5),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: amberCol.withValues(alpha: 0.08),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: amberCol.withValues(alpha: isDark ? 0.2 : 0.12),
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(17),
                topRight: Radius.circular(17),
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.hourglass_top_rounded, color: amberCol, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    "ADVOCATE ASSIGNMENT IN PROGRESS",
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                      letterSpacing: 0.5,
                      color: amberCol,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: amberCol,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Text(
                    "Authority Processing",
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ),

          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: amberCol.withValues(alpha: isDark ? 0.2 : 0.1),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.assignment_ind_outlined,
                        color: amberCol,
                        size: 28,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            "Panel Advocate Allocation in Progress",
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            "Your application has been approved for free legal aid. The Sikkim State Legal Services Authority (SLSA) is assigning a designated panel advocate to your case.",
                            style: TextStyle(
                              fontSize: 12.5,
                              color: isDark
                                  ? AppColors.textSecondaryDark
                                  : AppColors.textSecondaryLight,
                              height: 1.4,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Divider(
                  height: 1,
                  color: isDark
                      ? AppColors.borderDarkSubtle
                      : const Color(0xFFF1F5F9),
                ),
                const SizedBox(height: 12),

                _buildFallbackBullet(
                  icon: Icons.check_circle_outline_rounded,
                  text:
                      "The advocate's name, phone number, and contact info will appear here once finalized.",
                  isDark: isDark,
                ),
                const SizedBox(height: 6),
                _buildFallbackBullet(
                  icon: Icons.notifications_none_rounded,
                  text:
                      "You will also receive an automatic update as soon as the lawyer is allocated.",
                  isDark: isDark,
                ),
                const SizedBox(height: 14),

                // Helpline
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isDark
                        ? AppColors.darkSurface3
                        : const Color(0xFFF9FAFB),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: isDark
                          ? AppColors.borderDarkSubtle
                          : AppColors.borderLight,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.support_agent_rounded,
                        size: 20,
                        color: isDark
                            ? AppColors.darkPrimary
                            : AppColors.primaryBlue,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              "Need urgent legal assistance?",
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              "Call Sikkim SLSA Helpline: 15100 (Toll-Free) / 03592-202695",
                              style: TextStyle(
                                fontSize: 11.5,
                                color: isDark
                                    ? AppColors.textSecondaryDark
                                    : AppColors.textSecondaryLight,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: _handleRefresh,
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        label: const Text(
                          "Check for Updates",
                          style: TextStyle(fontSize: 12),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: isDark
                              ? AppColors.darkPrimary
                              : AppColors.primaryBlue,
                          foregroundColor: Colors.white,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(vertical: 8),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton.icon(
                      onPressed: () =>
                          _dialNumber(context, PhoneUtils.nalsaHelplineNumber),
                      icon: const Icon(Icons.phone_outlined, size: 15),
                      label: const Text(
                        "Helpline",
                        style: TextStyle(fontSize: 12),
                      ),
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          vertical: 8,
                          horizontal: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAdvocateContactRow({
    required BuildContext context,
    required IconData icon,
    required Color iconColor,
    required String title,
    required String value,
    required String copyValue,
    required String copyLabel,
    required bool isDark,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface3 : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isDark ? AppColors.borderDarkSubtle : const Color(0xFFE2E8F0),
        ),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: iconColor),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: isDark
                        ? AppColors.textSecondaryDark
                        : AppColors.textSecondaryLight,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: isDark
                        ? AppColors.textPrimaryDark
                        : AppColors.textPrimaryLight,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            icon: Icon(
              Icons.copy_rounded,
              size: 16,
              color: isDark ? AppColors.skyBlue : AppColors.primaryBlue,
            ),
            tooltip: "Copy $copyLabel",
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: EdgeInsets.zero,
            onPressed: () => _copyToClipboard(context, copyValue, copyLabel),
          ),
        ],
      ),
    );
  }

  Widget _buildFallbackBullet({
    required IconData icon,
    required String text,
    required bool isDark,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          icon,
          size: 15,
          color: isDark ? AppColors.amberGold : Colors.amber.shade700,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12,
              color: isDark
                  ? AppColors.textSecondaryDark
                  : AppColors.textSecondaryLight,
              height: 1.35,
            ),
          ),
        ),
      ],
    );
  }

  // ──────────────────────────────────────────────────────────────────────────
  // Reusable Detail Card & Clean Label/Value Data Grid
  // ──────────────────────────────────────────────────────────────────────────
  Widget _buildDetailCard(
    BuildContext context, {
    required String title,
    required IconData icon,
    required bool isDark,
    required List<Widget> children,
  }) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface1 : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark ? AppColors.borderDarkSubtle : const Color(0xFFE2E8F0),
          width: 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.03),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color:
                      (isDark ? AppColors.darkPrimary : AppColors.primaryBlue)
                          .withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  icon,
                  size: 16,
                  color: isDark ? AppColors.darkPrimary : AppColors.primaryBlue,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 12.5,
                    letterSpacing: 0.5,
                    color: isDark ? AppColors.skyBlue : AppColors.primaryBlue,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Divider(
            height: 1,
            color: isDark
                ? AppColors.borderDarkSubtle
                : const Color(0xFFF1F5F9),
          ),
          const SizedBox(height: 14),
          ...children,
        ],
      ),
    );
  }

  Widget _buildRow(String label, String value) {
    final isLong = value.length > 35;
    return Builder(
      builder: (context) {
        final isDark = Theme.of(context).brightness == Brightness.dark;
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isLong) ...[
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: isDark
                        ? AppColors.textSecondaryDark
                        : AppColors.textSecondaryLight,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    height: 1.4,
                    color: isDark
                        ? AppColors.textPrimaryDark
                        : AppColors.textPrimaryLight,
                  ),
                ),
              ] else ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 130,
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark
                              ? AppColors.textSecondaryDark
                              : AppColors.textSecondaryLight,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        value,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: isDark
                              ? AppColors.textPrimaryDark
                              : AppColors.textPrimaryLight,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  void _showAdvocateChangeDialog(BuildContext context) {
    final isAuthenticated =
        context.read<AuthProvider?>()?.isAuthenticated ?? false;
    if (!isAuthenticated) {
      _showSignInPromptForAdvocateChange(context);
      return;
    }

    final reasonController = TextEditingController();
    bool isSubmitting = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          title: const Text(
            "Request Advocate Change",
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                "Please state your reason for requesting a change of assigned panel advocate. Your request will be reviewed by the Member Secretary, Sikkim SLSA.",
                style: TextStyle(
                  fontSize: 12.5,
                  color: AppColors.textSecondaryLight,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: reasonController,
                maxLines: 3,
                decoration: const InputDecoration(
                  hintText:
                      "State your reasons clearly (e.g. communication issue, conflict of interest)...",
                  alignLabelWithHint: true,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: isSubmitting ? null : () => Navigator.pop(ctx),
              child: const Text("Cancel"),
            ),
            ElevatedButton(
              onPressed: isSubmitting
                  ? null
                  : () async {
                      final reason = reasonController.text.trim();
                      if (reason.isEmpty) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              "Please enter a reason for advocate change",
                            ),
                          ),
                        );
                        return;
                      }

                      setDialogState(() => isSubmitting = true);
                      final success = await _repository.requestAdvocateChange(
                        applicationId: _application!.id,
                        currentAdvocateId: _application!.assignedAdvocateId,
                        reason: reason,
                      );

                      if (ctx.mounted) {
                        Navigator.pop(ctx);
                      }

                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              success
                                  ? "Advocate change request submitted successfully to SLSA."
                                  : "Failed to submit advocate change request. Please try again.",
                            ),
                            backgroundColor: success
                                ? null
                                : AppColors.dangerRed,
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      }
                    },
              child: isSubmitting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Text("Submit Request"),
            ),
          ],
        ),
      ),
    );
  }

  void _showSignInPromptForAdvocateChange(BuildContext context) {
    _showSignInPromptDialog(
      context,
      "Please sign in as a Citizen to submit an advocate change request.",
    );
  }

  Widget _buildWithdrawActionCard(
    BuildContext context,
    LegalAidApplication application,
    bool isDark,
  ) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface1 : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AppColors.dangerRed.withValues(alpha: isDark ? 0.35 : 0.25),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.cancel_outlined,
                color: AppColors.dangerRed,
                size: 20,
              ),
              const SizedBox(width: 8),
              Text(
                "Withdraw Application",
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: isDark
                      ? AppColors.textPrimaryDark
                      : AppColors.textPrimaryLight,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            "If you no longer wish to proceed with this legal aid application, you may formally withdraw it with a stated reason.",
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              color: isDark
                  ? AppColors.textSecondaryDark
                  : AppColors.textSecondaryLight,
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () => _showWithdrawDialog(context),
              icon: const Icon(
                Icons.remove_circle_outline_rounded,
                size: 18,
                color: AppColors.dangerRed,
              ),
              label: const Text(
                "Withdraw Application",
                style: TextStyle(
                  color: AppColors.dangerRed,
                  fontWeight: FontWeight.w600,
                ),
              ),
              style: OutlinedButton.styleFrom(
                side: BorderSide(
                  color: AppColors.dangerRed.withValues(alpha: 0.5),
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showWithdrawDialog(BuildContext context) {
    final isAuthenticated =
        context.read<AuthProvider?>()?.isAuthenticated ?? false;
    if (!isAuthenticated) {
      _showSignInPromptDialog(
        context,
        "Please sign in as a Citizen to withdraw this application.",
      );
      return;
    }

    final reasonController = TextEditingController();
    bool isSubmitting = false;
    String? validationError;

    showDialog(
      context: context,
      builder: (ctx) {
        final isDialogDark = Theme.of(ctx).brightness == Brightness.dark;
        return StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            title: const Text(
              "Withdraw Application",
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "Are you sure you want to withdraw this application? This action cannot be undone.",
                  style: TextStyle(
                    fontSize: 12.5,
                    color: isDialogDark
                        ? AppColors.textSecondaryDark
                        : AppColors.textSecondaryLight,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: reasonController,
                  maxLines: 3,
                  onChanged: (_) {
                    if (validationError != null) {
                      setDialogState(() => validationError = null);
                    }
                  },
                  decoration: InputDecoration(
                    hintText: "Enter reason for withdrawal (required)...",
                    alignLabelWithHint: true,
                    errorText: validationError,
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: isSubmitting ? null : () => Navigator.pop(ctx),
                child: const Text("Cancel"),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.dangerRed,
                  foregroundColor: Colors.white,
                ),
                onPressed: isSubmitting
                    ? null
                    : () async {
                        final reason = reasonController.text.trim();
                        if (reason.isEmpty) {
                          setDialogState(() {
                            validationError =
                                "Please enter a reason for withdrawal";
                          });
                          return;
                        }

                        setDialogState(() {
                          isSubmitting = true;
                          validationError = null;
                        });

                        final targetId = _application!.id;
                        final appProvider = context
                            .read<ApplicationProvider?>();
                        final success = await _repository.withdrawApplication(
                          targetId,
                          reason,
                        );

                        if (ctx.mounted) {
                          Navigator.pop(ctx);
                        }

                        if (!context.mounted) return;

                        if (success) {
                          await _refreshApplicationSilently(targetId);
                          if (mounted &&
                              _application != null &&
                              _application!.statusEnum !=
                                  ApplicationStatus.withdrawn) {
                            setState(() {
                              _application = _application!.copyWith(
                                status: ApplicationStatus.withdrawn.dbValue,
                                isWithdrawnByCitizen: true,
                                withdrawalReason: reason,
                              );
                            });
                          }
                          if (mounted) {
                            _fetchStatusHistory(targetId);
                          }
                          await appProvider?.refresh();
                        }

                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                success
                                    ? "Application withdrawn successfully."
                                    : "Failed to withdraw application. Please try again.",
                              ),
                              backgroundColor: success
                                  ? null
                                  : AppColors.dangerRed,
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        }
                      },
                child: isSubmitting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text("Confirm Withdrawal"),
              ),
            ],
          ),
        );
      },
    ).whenComplete(reasonController.dispose);
  }

  void _showSignInPromptDialog(BuildContext context, String message) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Text(
          "Sign In Required",
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
        ),
        content: Text(
          message,
          style: const TextStyle(fontSize: 13, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("Cancel"),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(ctx);
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const LoginScreen()),
              );
            },
            child: const Text("Sign In"),
          ),
        ],
      ),
    );
  }
}
