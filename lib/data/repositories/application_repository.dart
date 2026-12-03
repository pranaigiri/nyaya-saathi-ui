import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../models/advocate.dart';
import '../../models/legal_aid_application.dart';
import '../../models/draft_application_model.dart';
import '../../models/supporting_document.dart';
import '../../core/utils/tracking_number_formatter.dart';
import '../../core/utils/phone_utils.dart';
import '../../core/services/device_id_service.dart';

class ApplicationException implements Exception {
  final String code; // 'RATE_LIMITED' | 'INVALID_INPUT' | 'TRY_AGAIN' | 'CAPTCHA_REQUIRED'
  final String message;
  final int retryAfterMinutes;
  final Map<String, dynamic>? captchaData;

  const ApplicationException({
    required this.code,
    required this.message,
    this.retryAfterMinutes = 10,
    this.captchaData,
  });

  bool get isRateLimited => code == 'RATE_LIMITED';
  bool get isCaptchaRequired => code == 'CAPTCHA_REQUIRED';

  @override
  String toString() => message;
}

class QuickApplyResult {
  final String trackingNumber;
  final bool isDuplicate;
  final int? queuePosition;
  final int? totalPending;
  final String? estimatedWaitText;
  final bool isReliableEstimate;

  const QuickApplyResult({
    required this.trackingNumber,
    this.isDuplicate = false,
    this.queuePosition,
    this.totalPending,
    this.estimatedWaitText,
    this.isReliableEstimate = false,
  });
}

class ApplicationRepository {
  final http.Client? httpClient;

  ApplicationRepository({this.httpClient});

  SupabaseClient get _client => Supabase.instance.client;

  static const String _applicationSelectFields =
      '*, legal_aid_category(category_name), case_type_master(case_type_name), advocate_master:assigned_advocate_id(*), applicant_district:applicant_district_id(district_name), current_district:current_district_id(district_name), application_document(id, document_id, file_url, file_name, file_size_in_bytes, is_verified, uploaded_at, document_master(document_code, document_name))';

  /// Build normalized document payloads from uploaded Supporting Documents.
  List<Map<String, dynamic>> buildDocumentPayloads(DraftApplicationModel draft) {
    final uploadedDocs = draft.supportingDocuments
        .where((doc) => doc.isUploaded)
        .map(
          (doc) => <String, dynamic>{
            'document_code': doc.documentCode,
            'file_url': doc.remoteStoragePath!,
            'file_name': doc.fileName,
            'file_size_in_bytes': doc.fileSizeInBytes,
          },
        )
        .toList();
    if (uploadedDocs.isNotEmpty) {
      return uploadedDocs;
    }
    return [
      for (final entry in draft.documentStoragePaths.entries)
        <String, dynamic>{
          'document_code': entry.key,
          'file_url': entry.value,
          'file_name': '${entry.key}.jpg',
          'file_size_in_bytes': null,
        },
    ];
  }

  /// Invoke the atomic `submit_legal_aid_application` RPC for authenticated submissions.
  Future<Map<String, dynamic>> invokeSubmitRpc({
    required Map<String, dynamic> application,
    required List<Map<String, dynamic>> documents,
  }) async {
    final res = await _client.rpc(
      'submit_legal_aid_application',
      params: {
        'p_application': application,
        'p_documents': documents,
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  /// Invoke the `submit-application` Edge Function for guest submissions.
  Future<dynamic> invokeSubmitEdgeFunction({
    required Map<String, dynamic> body,
  }) async {
    final res = await _client.functions.invoke('submit-application', body: body);
    return res.data;
  }

  /// Invoke the `get-document-signed-url` Edge Function for authenticated document access.
  Future<dynamic> invokeSignedUrlEdgeFunction({
    required Map<String, dynamic> body,
  }) async {
    final res = await _client.functions.invoke(
      'get-document-signed-url',
      body: body,
    );
    return res.data;
  }

  /// Fetch short-lived signed download URLs for an authenticated owner or SLSA staff.
  Future<List<SupportingDocument>> getSignedDocumentUrls(
    String applicationId, {
    String? documentId,
  }) async {
    final cleanAppId = applicationId.trim();
    if (cleanAppId.isEmpty) {
      throw const ApplicationException(
        code: 'INVALID_INPUT',
        message: 'Application ID is required.',
      );
    }

    try {
      final data = await invokeSignedUrlEdgeFunction(
        body: {
          'application_id': cleanAppId,
          if (documentId != null && documentId.trim().isNotEmpty)
            'document_id': documentId.trim(),
        },
      );

      if (data is Map && data['error'] != null) {
        final code = data['error'].toString();
        final rawMessage = data['message']?.toString().trim();
        final message = (rawMessage != null && rawMessage.isNotEmpty)
            ? rawMessage
            : _mapErrorCode(code, action: 'document');
        throw ApplicationException(code: code, message: message);
      }

      if (data is Map && data['documents'] is List) {
        return (data['documents'] as List)
            .whereType<Map>()
            .map(
              (item) => SupportingDocument.fromJson(
                Map<String, dynamic>.from(item),
              ),
            )
            .toList();
      }

      return const [];
    } on FunctionException catch (fe) {
      final code = _extractErrorCode(fe.details, fe.status);
      throw ApplicationException(
        code: code,
        message: _mapErrorCode(code, action: 'document'),
      );
    } catch (e) {
      if (e is ApplicationException) rethrow;
      throw const ApplicationException(
        code: 'TRY_AGAIN',
        message: 'Unable to load supporting documents. Please try again.',
      );
    }
  }

  /// Download raw bytes from a short-lived signed document URL.
  Future<Uint8List?> downloadDocumentBytes(String signedUrl) async {
    final uri = Uri.tryParse(signedUrl.trim());
    if (uri == null || !uri.hasScheme) return null;

    final client = httpClient ?? http.Client();
    final ownsClient = httpClient == null;
    try {
      final response = await client.get(uri);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      return response.bodyBytes;
    } catch (_) {
      return null;
    } finally {
      if (ownsClient) {
        client.close();
      }
    }
  }

  /// Submit a new legal aid application from a draft.
  ///
  /// For logged-in users, atomically inserts application and documents via RPC.
  /// For guest (unauthenticated) users, invokes the `submit-application` Edge Function (mode FULL).
  Future<LegalAidApplication> submitApplication(
    DraftApplicationModel draft, {
    String? applicantId,
    String? deviceId,
    int? clientElapsedMs,
    bool forceGuest = false,
  }) async {
    final String? effectiveApplicantId;
    if (forceGuest) {
      effectiveApplicantId = null;
    } else if (applicantId != null && applicantId.isNotEmpty) {
      effectiveApplicantId = applicantId;
    } else {
      effectiveApplicantId = _client.auth.currentUser?.id;
    }

    final documentPayloads = buildDocumentPayloads(draft);

    final insertData = <String, dynamic>{
      if (effectiveApplicantId != null && effectiveApplicantId.isNotEmpty)
        'applicant_id': effectiveApplicantId,
      'category_id': draft.categoryId,
      'applicant_full_name': draft.fullName,
      'applicant_phone_number': draft.phone,
      'applicant_dob': draft.dob,
      'applicant_gender': draft.gender.toUpperCase(),
      'village_or_town': draft.villageTown.isNotEmpty
          ? draft.villageTown
          : null,
      'applicant_district_id': draft.districtId,
      'case_type_id': (draft.caseTypeId != null && draft.caseTypeId!.isNotEmpty)
          ? draft.caseTypeId
          : null,
      'current_district_id': draft.districtId,
      'current_taluka_id': draft.talukaId,
      'case_details': draft.caseDetails.trim().isNotEmpty
          ? draft.caseDetails.trim()
          : null,
      'preferred_advocate_id':
          (draft.preferredAdvocateId != null &&
              draft.preferredAdvocateId!.isNotEmpty)
          ? draft.preferredAdvocateId
          : null,
      'tracking_number': '', // Trigger will generate
      'application_mode': 'FULL',
    };

    // ignore: avoid_print
    print(
      '[ApplicationRepository] Submitting application (applicant: $effectiveApplicantId)',
    );

    try {
      final LegalAidApplication application;

      if (effectiveApplicantId == null) {
        // Anonymous (not logged in) submission through Edge Function
        final persistentDeviceId =
            deviceId ?? await DeviceIdService.getDeviceId();
        final elapsed = clientElapsedMs ?? 20000;

        final data = await invokeSubmitEdgeFunction(
          body: {
            'mode': 'FULL',
            'phone': PhoneUtils.normalize(draft.phone),
            'full_payload': insertData,
            if (documentPayloads.isNotEmpty) 'documents': documentPayloads,
            'device_id': persistentDeviceId,
            'honeypot': '',
            'client_elapsed_ms': elapsed,
          },
        );

        if (data is Map && data['tracking_number'] != null) {
          final trackingNo = data['tracking_number'].toString();
          final tracked = await trackApplication(
            trackingNumber: trackingNo,
            phoneNumber: draft.phone,
          );
          application =
              tracked ??
              LegalAidApplication(
                id: trackingNo,
                trackingNumber: trackingNo,
                applicantPhoneNumber: draft.phone,
                applicantFullName: draft.fullName,
                categoryId: draft.categoryId,
                caseTypeId: draft.caseTypeId,
                applicantDistrictId: draft.districtId,
                status: 'SUBMITTED',
                createdAt: DateTime.now().toIso8601String(),
                updatedAt: DateTime.now().toIso8601String(),
              );
        } else if (data is Map && data['error'] != null) {
          throw ApplicationException(
            code: data['error'].toString(),
            message: _mapErrorCode(data['error'].toString()),
          );
        } else {
          throw const ApplicationException(
            code: 'TRY_AGAIN',
            message: 'Unable to submit application. Please try again.',
          );
        }
      } else {
        // Authenticated citizen: atomic RPC insert (application + application_document)
        final res = await invokeSubmitRpc(
          application: insertData,
          documents: documentPayloads,
        );
        application = LegalAidApplication.fromJson(res);
      }

      return application;
    } on FunctionException catch (fe) {
      final code = _extractErrorCode(fe.details, fe.status);
      final retryMinutes = _extractRetryMinutes(fe.details);
      throw ApplicationException(
        code: code,
        message: _mapErrorCode(code, retryMinutes: retryMinutes),
        retryAfterMinutes: retryMinutes,
      );
    } catch (e, stack) {
      // ignore: avoid_print
      print('========================================');
      // ignore: avoid_print
      print('[ApplicationRepository] SUBMIT FAILED ERROR: $e');
      // ignore: avoid_print
      print('[ApplicationRepository] STACK TRACE: $stack');
      // ignore: avoid_print
      print('========================================');
      if (e is ApplicationException) rethrow;
      throw const ApplicationException(
        code: 'TRY_AGAIN',
        message:
            'Something went wrong. Please check your connection and try again.',
      );
    }
  }

  /// Submit a quick application requesting a call back from SLSA.
  ///
  /// Calls the `submit-application` Edge Function with mode `QUICK_CALLBACK`.
  /// Returns a [QuickApplyResult] containing tracking number, duplicate status, and queue estimation.
  Future<QuickApplyResult> submitQuickApplication({
    required String phone,
    String? name,
    String? districtId,
    String? note,
    required String deviceId,
    required String honeypot,
    required int clientElapsedMs,
    String? captchaToken,
    String? captchaSolution,
  }) async {
    final cleanPhone = PhoneUtils.normalize(phone);

    try {
      final res = await _client.functions.invoke(
        'submit-application',
        body: {
          'mode': 'QUICK_CALLBACK',
          'phone': cleanPhone,
          if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
          if (districtId != null && districtId.trim().isNotEmpty)
            'district_id': districtId.trim(),
          if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
          'device_id': deviceId,
          'honeypot': honeypot,
          'client_elapsed_ms': clientElapsedMs,
          'captcha_token': ?captchaToken,
          'captcha_solution': ?captchaSolution,
        },
      );

      final data = res.data;
      if (data is Map && data['tracking_number'] != null) {
        return QuickApplyResult(
          trackingNumber: data['tracking_number'].toString(),
          isDuplicate: data['is_duplicate'] == true,
          queuePosition: (data['queue_position'] as num?)?.toInt(),
          totalPending: (data['total_pending'] as num?)?.toInt(),
          estimatedWaitText: data['estimated_wait_text'] as String?,
          isReliableEstimate: data['is_reliable_estimate'] == true,
        );
      }

      if (data is Map && data['error'] != null) {
        final errCode = data['error'].toString();
        final captchaMap = _extractCaptchaData(data);
        throw ApplicationException(
          code: errCode,
          message: errCode == 'CAPTCHA_REQUIRED'
              ? 'Security verification required to continue.'
              : _mapErrorCode(errCode),
          captchaData: captchaMap,
        );
      }

      throw const ApplicationException(
        code: 'TRY_AGAIN',
        message:
            'Something went wrong. Please check your connection and try again.',
      );
    } on FunctionException catch (fe) {
      final code = _extractErrorCode(fe.details, fe.status);
      final retryMinutes = _extractRetryMinutes(fe.details);
      final captchaMap = _extractCaptchaData(fe.details);
      throw ApplicationException(
        code: code,
        message: code == 'CAPTCHA_REQUIRED'
            ? 'Security verification required to continue.'
            : _mapErrorCode(code, retryMinutes: retryMinutes),
        retryAfterMinutes: retryMinutes,
        captchaData: captchaMap,
      );
    } catch (e) {
      if (e is ApplicationException) rethrow;
      throw const ApplicationException(
        code: 'TRY_AGAIN',
        message:
            'Something went wrong. Please check your connection and try again.',
      );
    }
  }

  /// Fetches real-time queue estimate for a phone number or general queue.
  Future<Map<String, dynamic>?> getCallbackQueueEstimate([String? phone]) async {
    try {
      final cleanPhone = phone != null ? PhoneUtils.normalize(phone) : null;
      final res = await _client.rpc(
        'get_callback_queue_estimate',
        params: {'p_phone': cleanPhone},
      );
      if (res is Map) {
        return Map<String, dynamic>.from(res);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Track all applications associated with a phone number.
  ///
  /// Calls the `track-by-phone` Edge Function and returns a list of applications.
  Future<List<LegalAidApplication>> trackApplicationsByPhone({
    required String phone,
    required String deviceId,
  }) async {
    final cleanPhone = PhoneUtils.normalize(phone);

    try {
      final res = await _client.functions.invoke(
        'track-by-phone',
        body: {'phone': cleanPhone, 'device_id': deviceId},
      );

      final data = res.data;
      if (data is Map && data['applications'] is List) {
        final list = data['applications'] as List;
        return list.map((item) {
          final m = Map<String, dynamic>.from(item as Map);
          return LegalAidApplication.fromJson(m);
        }).toList();
      }

      if (data is Map && data['error'] != null) {
        final errCode = data['error'].toString();
        throw ApplicationException(
          code: errCode,
          message: _mapErrorCode(errCode),
        );
      }

      return [];
    } on FunctionException catch (fe) {
      final code = _extractErrorCode(fe.details, fe.status);
      throw ApplicationException(code: code, message: _mapErrorCode(code));
    } catch (e) {
      if (e is ApplicationException) rethrow;
      throw const ApplicationException(
        code: 'TRY_AGAIN',
        message:
            'Something went wrong. Please check your connection and try again.',
      );
    }
  }

  static String _extractErrorCode(dynamic details, int? status) {
    if (details is Map && details['error'] != null) {
      return details['error'].toString();
    }
    if (details is String) {
      try {
        final decoded = jsonDecode(details);
        if (decoded is Map && decoded['error'] != null) {
          return decoded['error'].toString();
        }
      } catch (_) {}
      if (details.contains('RATE_LIMITED')) return 'RATE_LIMITED';
      if (details.contains('INVALID_INPUT')) return 'INVALID_INPUT';
      if (details.contains('UNAUTHORIZED')) return 'UNAUTHORIZED';
      if (details.contains('FORBIDDEN')) return 'FORBIDDEN';
      if (details.contains('NOT_FOUND')) return 'NOT_FOUND';
      if (details.contains('TRY_AGAIN')) return 'TRY_AGAIN';
    }
    if (status == 401) return 'UNAUTHORIZED';
    if (status == 403) return 'FORBIDDEN';
    if (status == 404) return 'NOT_FOUND';
    if (status == 429) return 'RATE_LIMITED';
    if (status == 400) return 'INVALID_INPUT';
    return 'TRY_AGAIN';
  }

  static int _extractRetryMinutes(dynamic details) {
    if (details is Map && details['retry_after_minutes'] != null) {
      final val = details['retry_after_minutes'];
      if (val is int) return val;
      if (val is num) return val.toInt();
      final parsed = int.tryParse(val.toString());
      if (parsed != null) return parsed;
    }
    if (details is String) {
      try {
        final decoded = jsonDecode(details);
        if (decoded is Map && decoded['retry_after_minutes'] != null) {
          final parsed = int.tryParse(
            decoded['retry_after_minutes'].toString(),
          );
          if (parsed != null) return parsed;
        }
      } catch (_) {}
    }
    return 10;
  }

  static Map<String, dynamic>? _extractCaptchaData(dynamic details) {
    if (details is Map && details['captcha'] is Map) {
      return Map<String, dynamic>.from(details['captcha'] as Map);
    }
    if (details is String) {
      try {
        final decoded = jsonDecode(details);
        if (decoded is Map && decoded['captcha'] is Map) {
          return Map<String, dynamic>.from(decoded['captcha'] as Map);
        }
      } catch (_) {}
    }
    return null;
  }

  static String _mapErrorCode(
    String code, {
    int retryMinutes = 10,
    String action = 'submission',
  }) {
    switch (code) {
      case 'RATE_LIMITED':
        if (action == 'track') {
          return 'Tracking query limit reached. Please wait a few minutes before searching again.';
        }
        return 'Submission limit reached for this phone number. Please wait $retryMinutes minutes before submitting again.';
      case 'INVALID_INPUT':
        return 'Please enter a valid 10-digit mobile number or tracking number.';
      case 'UNAUTHORIZED':
        return 'Your session has expired. Please sign in again to access supporting documents.';
      case 'FORBIDDEN':
        return 'You are not authorized to access supporting documents for this application.';
      case 'NOT_FOUND':
        return 'The requested application or supporting document was not found.';
      case 'TRY_AGAIN':
        if (action == 'document') {
          return 'Unable to load supporting documents right now. Please try again.';
        }
        return 'Something went wrong. Please check your connection and try again.';
      default:
        return 'Something went wrong. Please check your connection and try again.';
    }
  }

  /// Fetch citizen's own applications
  Future<List<LegalAidApplication>> getMyApplications() async {
    final res = await _client
        .from('legal_aid_application')
        .select(_applicationSelectFields)
        .order('created_at', ascending: false);

    return (res as List).map((x) => LegalAidApplication.fromJson(x)).toList();
  }

  /// Fetch advocate master details by ID
  Future<Advocate?> getAdvocateById(String advocateId) async {
    final cleanId = advocateId.trim();
    if (cleanId.isEmpty) return null;
    try {
      final res = await _client
          .from('advocate_master')
          .select('*')
          .eq('id', cleanId)
          .maybeSingle();
      if (res != null) {
        return Advocate.fromJson(res);
      }
    } catch (_) {}
    return null;
  }

  /// Fetch a single application with details
  Future<LegalAidApplication?> getApplicationDetail(
    String applicationId,
  ) async {
    final cleanId = applicationId.trim();
    if (cleanId.isEmpty) return null;

    try {
      final res = await _client
          .from('legal_aid_application')
          .select(_applicationSelectFields)
          .eq('id', cleanId)
          .maybeSingle();

      if (res != null) {
        var app = LegalAidApplication.fromJson(res);
        if (app.assignedAdvocateId != null && app.assignedAdvocate == null) {
          final adv = await getAdvocateById(app.assignedAdvocateId!);
          if (adv != null) {
            app = app.copyWith(
              assignedAdvocate: adv,
              assignedAdvocateName: adv.fullName,
            );
          }
        }
        return app;
      }
    } catch (_) {}

    try {
      final res = await _client
          .from('legal_aid_application')
          .select(_applicationSelectFields)
          .eq('tracking_number', cleanId)
          .maybeSingle();

      if (res != null) {
        var app = LegalAidApplication.fromJson(res);
        if (app.assignedAdvocateId != null && app.assignedAdvocate == null) {
          final adv = await getAdvocateById(app.assignedAdvocateId!);
          if (adv != null) {
            app = app.copyWith(
              assignedAdvocate: adv,
              assignedAdvocateName: adv.fullName,
            );
          }
        }
        return app;
      }
    } catch (_) {}

    return null;
  }

  /// Track application using Edge Function (with IP/device rate limiting spam check)
  /// or RPC function with automatic district alias fallback. Phone number is optional for Direct ID tracking.
  Future<LegalAidApplication?> trackApplication({
    required String trackingNumber,
    String? phoneNumber,
    String? deviceId,
  }) async {
    final cleanTracking = trackingNumber.trim();
    final cleanPhone = phoneNumber?.trim();
    final effectivePhone = (cleanPhone != null && cleanPhone.isNotEmpty)
        ? cleanPhone
        : null;
    final candidateNumbers = TrackingNumberHelper.getAlternativeTrackingNumbers(
      cleanTracking,
    );

    // Try track-by-id edge function for background rate-limiting & anti-spam checks
    try {
      final effectiveDeviceId = deviceId ?? await DeviceIdService.getDeviceId();
      final res = await _client.functions.invoke(
        'track-by-id',
        body: {
          'tracking_number': cleanTracking,
          'phone': ?effectivePhone,
          'device_id': effectiveDeviceId,
        },
      );

      final data = res.data;
      if (data is Map && data['application'] != null) {
        final rawApp = LegalAidApplication.fromJson(
          Map<String, dynamic>.from(data['application'] as Map),
        );
        if (rawApp.id.isNotEmpty) {
          final fullApp = await getApplicationDetail(rawApp.id);
          if (fullApp != null) return fullApp;
        }

        var app = rawApp;
        if (app.assignedAdvocateId != null && app.assignedAdvocate == null) {
          final adv = await getAdvocateById(app.assignedAdvocateId!);
          if (adv != null) {
            app = app.copyWith(
              assignedAdvocate: adv,
              assignedAdvocateName: adv.fullName,
            );
          }
        }
        return app;
      }

      if (data is Map && data['error'] != null) {
        final errCode = data['error'].toString();
        if (errCode == 'RATE_LIMITED') {
          throw ApplicationException(
            code: 'RATE_LIMITED',
            message: _mapErrorCode(errCode, action: 'track'),
          );
        }
      }
    } on FunctionException catch (fe) {
      final code = _extractErrorCode(fe.details, fe.status);
      if (code == 'RATE_LIMITED') {
        throw ApplicationException(
          code: 'RATE_LIMITED',
          message: _mapErrorCode(code, action: 'track'),
        );
      }
    } catch (e) {
      if (e is ApplicationException) rethrow;
    }

    // Direct fallback to track_application RPC
    for (final num in candidateNumbers) {
      try {
        final res = await _client.rpc(
          'track_application',
          params: {'p_tracking_number': num, 'p_phone_number': effectivePhone},
        );

        if (res != null && (res is! List || res.isNotEmpty)) {
          final data = res is List ? res.first : res;
          if (data != null && data is Map) {
            final rawApp = LegalAidApplication.fromJson(
              Map<String, dynamic>.from(data),
            );

            // Attempt to load fully-joined application (with category, case type, district names)
            if (rawApp.id.isNotEmpty) {
              final fullApp = await getApplicationDetail(rawApp.id);
              if (fullApp != null) {
                return fullApp;
              }
            }

            var app = rawApp;
            // If advocate is assigned by ID but advocate details were not joined in the flat RPC return
            if (app.assignedAdvocateId != null &&
                app.assignedAdvocate == null) {
              final adv = await getAdvocateById(app.assignedAdvocateId!);
              if (adv != null) {
                app = app.copyWith(
                  assignedAdvocate: adv,
                  assignedAdvocateName: adv.fullName,
                );
              }
            }

            return app;
          }
        }
      } catch (_) {}
    }

    return null;
  }

  /// Withdraw an application
  Future<bool> withdrawApplication(String applicationId, String reason) async {
    try {
      await _client
          .from('legal_aid_application')
          .update({
            'status': 'WITHDRAWN',
            'is_withdrawn_by_citizen': true,
            'withdrawal_reason': reason,
            'withdrawn_at': DateTime.now().toUtc().toIso8601String(),
          })
          .eq('id', applicationId);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Fetch status history for an application
  Future<List<Map<String, dynamic>>> getStatusHistory(
    String applicationId,
  ) async {
    final res = await _client
        .from('application_status_history')
        .select('id, previous_status, new_status, remarks, created_at')
        .eq('application_id', applicationId)
        .order('created_at', ascending: false);
    return List<Map<String, dynamic>>.from(res);
  }

  /// Build the unpredictable private storage path for a Supporting Document.
  static String buildStoragePath({
    required String draftUuid,
    required SupportingDocument document,
  }) {
    return 'draft-uploads/$draftUuid/${document.id}.${document.fileExtension}';
  }

  /// Upload a locally cached Supporting Document to private storage (write-only INSERT).
  Future<String> uploadSupportingDocument({
    required String draftUuid,
    required SupportingDocument document,
    required Uint8List bytes,
    void Function(double progress)? onProgress,
  }) async {
    final path = buildStoragePath(draftUuid: draftUuid, document: document);
    onProgress?.call(0.15);
    await _client.storage
        .from('legal-documents')
        .uploadBinary(
          path,
          bytes,
          fileOptions: FileOptions(
            upsert: false,
            contentType: document.mimeType,
          ),
        );
    onProgress?.call(1.0);
    return path;
  }

  /// Request a change of assigned advocate
  Future<bool> requestAdvocateChange({
    required String applicationId,
    String? currentAdvocateId,
    String? preferredNewAdvocateId,
    required String reason,
  }) async {
    try {
      final userId = _client.auth.currentUser?.id;
      if (userId == null || userId.isEmpty) {
        // ignore: avoid_print
        print(
          '[ApplicationRepository] Cannot request advocate change: user is not authenticated',
        );
        return false;
      }
      await _client.from('advocate_change_request').insert({
        'application_id': applicationId,
        'requested_by_citizen_id': userId,
        'current_advocate_id': currentAdvocateId,
        'preferred_new_advocate_id': preferredNewAdvocateId,
        'reason': reason.trim(),
        'request_status': 'PENDING',
      });
      return true;
    } catch (e) {
      // ignore: avoid_print
      print('[ApplicationRepository] requestAdvocateChange error: $e');
      return false;
    }
  }

  /// Subscribe to realtime updates for legal_aid_application.
  RealtimeChannel subscribeToApplications({
    required void Function(PostgresChangePayload payload) onData,
  }) {
    final channelName =
        'public:legal_aid_application_${DateTime.now().millisecondsSinceEpoch}';
    final userId = _client.auth.currentUser?.id;

    final channel = _client
        .channel(channelName)
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'legal_aid_application',
          filter: (userId != null && userId.isNotEmpty)
              ? PostgresChangeFilter(
                  type: PostgresChangeFilterType.eq,
                  column: 'applicant_id',
                  value: userId,
                )
              : null,
          callback: onData,
        );
    channel.subscribe();
    return channel;
  }

  /// Subscribe to realtime updates for a single application by ID
  RealtimeChannel subscribeToApplicationDetail({
    required String applicationId,
    required void Function(PostgresChangePayload payload) onData,
  }) {
    final cleanId = applicationId.trim();
    final channelName =
        'app_detail_${cleanId}_${DateTime.now().millisecondsSinceEpoch}';
    final channel = _client
        .channel(channelName)
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'legal_aid_application',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'id',
            value: cleanId,
          ),
          callback: onData,
        );
    channel.subscribe();
    return channel;
  }

  /// Subscribe to realtime updates for status history of an application
  RealtimeChannel subscribeToStatusHistory({
    required String applicationId,
    required void Function(PostgresChangePayload payload) onData,
  }) {
    final cleanId = applicationId.trim();
    final channelName =
        'app_history_${cleanId}_${DateTime.now().millisecondsSinceEpoch}';
    final channel = _client
        .channel(channelName)
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'application_status_history',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'application_id',
            value: cleanId,
          ),
          callback: onData,
        );
    channel.subscribe();
    return channel;
  }

  /// Unsubscribe a realtime channel
  Future<String> unsubscribe(RealtimeChannel channel) async {
    return await _client.removeChannel(channel);
  }
}
