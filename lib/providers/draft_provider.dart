import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:uuid/uuid.dart';
import '../models/draft_application_model.dart';
import '../models/document_master.dart';
import '../models/supporting_document.dart';
import '../core/services/document_processor_service.dart';
import '../core/services/hive_draft_service.dart';
import '../core/services/local_document_store.dart';
import '../data/repositories/application_repository.dart';
import 'apply_data_provider.dart';

import '../models/profile.dart';

/// Thrown when attaching a Supporting Document would exceed the 5-file cap.
class DocumentLimitException implements Exception {
  final String message;
  const DocumentLimitException(this.message);

  @override
  String toString() => message;
}

/// Thrown when one or more Supporting Documents fail to upload during Submit.
class DocumentUploadException implements Exception {
  final String message;
  const DocumentUploadException(this.message);

  @override
  String toString() => message;
}

class DraftProvider extends ChangeNotifier {
  DraftApplicationModel? _draft;
  List<DocumentMaster> _requiredDocuments = [];
  bool _isLoading = false;
  ApplyDataProvider? _applyDataProvider;
  final ApplicationRepository _appRepo;
  final LocalDocumentStore _documentStore;
  final DocumentProcessorService _documentProcessor;
  final Map<String, DocumentUploadState> _uploadStates = {};

  DraftProvider({
    ApplicationRepository? appRepo,
    LocalDocumentStore? documentStore,
    DocumentProcessorService? documentProcessor,
  })  : _appRepo = appRepo ?? ApplicationRepository(),
        _documentStore = documentStore ?? FileLocalDocumentStore(),
        _documentProcessor = documentProcessor ?? DocumentProcessorService();

  static const String otherDocumentCode = 'OTHER';
  static const int maxSupportingDocuments = 5;

  DraftApplicationModel? get draft => _draft;
  List<DocumentMaster> get requiredDocuments => _requiredDocuments;
  bool get isLoading => _isLoading;
  int get supportingDocumentCount => _draft?.supportingDocuments.length ?? 0;
  bool get isDocumentCapReached => supportingDocumentCount >= maxSupportingDocuments;
  Map<String, DocumentUploadState> get uploadStates =>
      Map.unmodifiable(_uploadStates);

  SupportingDocument? _findSupportingDocument(String documentId) {
    final docs = _draft?.supportingDocuments;
    if (docs == null) return null;
    for (final doc in docs) {
      if (doc.id == documentId) return doc;
    }
    return null;
  }

  DocumentUploadState uploadStateFor(String documentId) {
    final doc = _findSupportingDocument(documentId);
    if (doc != null && doc.isUploaded) {
      return const DocumentUploadState(
        status: DocumentUploadStatus.uploaded,
        progress: 1.0,
      );
    }
    return _uploadStates[documentId] ?? const DocumentUploadState();
  }

  bool get hasFailedUploads {
    final docs = _draft?.supportingDocuments;
    if (docs == null || docs.isEmpty) return false;
    return docs.any(
      (doc) => uploadStateFor(doc.id).status == DocumentUploadStatus.failed,
    );
  }

  List<SupportingDocument> documentsForCode(String docCode) {
    final docs = _draft?.supportingDocuments;
    if (docs == null) return const [];
    return docs.where((d) => d.documentCode == docCode).toList();
  }

  void setApplyDataProvider(ApplyDataProvider provider) {
    _applyDataProvider = provider;
  }

  @override
  void notifyListeners() {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        super.notifyListeners();
      });
    } else {
      super.notifyListeners();
    }
  }

  Future<void> loadDraft() async {
    _isLoading = true;
    notifyListeners();

    _draft = await HiveDraftService.getDraft();

    // Purge drafts that contain no user-entered data (e.g. the user opened
    // the wizard, selected nothing and pressed back). These should never
    // trigger a "Resume Draft Application?" prompt.
    if (_draft != null && !_draft!.hasMeaningfulData) {
      await _clearDraftFilesAndPrefs();
      _draft = null;
    }

    if (_draft != null && _draft!.categoryId != null) {
      await updateRequiredDocuments();
    }

    _isLoading = false;
    notifyListeners();
  }

  Future<void> _clearDraftFilesAndPrefs() async {
    final existing = _draft ?? await HiveDraftService.getDraft();
    if (existing != null && existing.supportingDocuments.isNotEmpty) {
      await _documentStore.clearDraftFiles(existing.draftUuid);
    }
    await HiveDraftService.clearDraft();
  }

  Future<void> startNewDraft({Profile? profile, String? districtName}) async {
    _isLoading = true;
    notifyListeners();

    await _clearDraftFilesAndPrefs();
    _draft = await HiveDraftService.createOrGetDraft();
    _requiredDocuments = [];
    _uploadStates.clear();

    if (profile != null) {
      _draft!.fullName = profile.fullName;
      _draft!.email = profile.email ?? '';
      _draft!.phone = profile.phoneNumber ?? '';
      if (profile.gender != null && profile.gender!.trim().isNotEmpty) {
        final g = profile.gender!.trim();
        _draft!.gender = g[0].toUpperCase() + (g.length > 1 ? g.substring(1).toLowerCase() : '');
      }
      _draft!.dob = profile.dob;
      _draft!.villageTown = profile.villageOrTown ?? '';
      _draft!.districtId = profile.districtId;
      _draft!.districtName = districtName ?? '';
      await HiveDraftService.saveDraft(_draft!);
    }

    _isLoading = false;
    notifyListeners();
  }

  Future<void> clearDraft() async {
    _isLoading = true;
    notifyListeners();

    await _clearDraftFilesAndPrefs();
    _draft = null;
    _requiredDocuments = [];
    _uploadStates.clear();

    _isLoading = false;
    notifyListeners();
  }

  Future<void> updateCategory(dynamic catId, String code, String name) async {
    _draft ??= await HiveDraftService.createOrGetDraft();
    _draft!.categoryId = catId?.toString();
    _draft!.categoryCode = code;
    _draft!.categoryName = name;

    if (code == 'CAT_WOMEN' || code == 'WOMAN') {
      _draft!.gender = 'Female';
    }

    await saveDraft();
    await updateRequiredDocuments();
  }

  Future<void> updateApplicantDetails({
    required String fullName,
    required String gender,
    String? dob,
    required String villageTown,
    required dynamic districtId,
    required String districtName,
    String? talukaId,
    String? talukaName,
    required String email,
    required String phone,
    String? preferredAdvocateId,
  }) async {
    _draft ??= await HiveDraftService.createOrGetDraft();
    _draft!.fullName = fullName;
    _draft!.gender = gender;
    _draft!.dob = dob;
    _draft!.villageTown = villageTown;
    _draft!.districtId = districtId?.toString();
    _draft!.districtName = districtName;
    if (talukaId != null) _draft!.talukaId = talukaId;
    if (talukaName != null) _draft!.talukaName = talukaName;
    _draft!.email = email;
    _draft!.phone = phone;
    if (preferredAdvocateId != null) _draft!.preferredAdvocateId = preferredAdvocateId;

    await saveDraft();
  }

  Future<void> updateCaseType(dynamic caseTypeId, String? code, String? name) async {
    _draft ??= await HiveDraftService.createOrGetDraft();
    _draft!.caseTypeId = caseTypeId?.toString();
    _draft!.caseTypeCode = code;
    _draft!.caseTypeName = name;

    await saveDraft();
    await updateRequiredDocuments();
  }

  Future<void> updateGrievanceDetails(String summary, [String? relief]) async {
    _draft ??= await HiveDraftService.createOrGetDraft();
    _draft!.caseDetails = summary;
    _draft!.summaryOfGrievance = summary;
    if (relief != null) _draft!.reliefSought = relief;
    await saveDraft();
  }

  Future<void> setStepIndex(int index) async {
    if (_draft != null) {
      _draft!.stepIndex = index;
      await saveDraft();
    }
  }

  Future<void> updateRequiredDocuments() async {
    if (_draft != null && _draft!.categoryId != null) {
      final provider = _applyDataProvider;
      if (provider != null) {
        _requiredDocuments = await provider.getRequiredDocuments(
          categoryId: _draft!.categoryId!,
          caseTypeId: _draft!.caseTypeId ?? '',
        );
      }
      notifyListeners();
    }
  }

  Future<void> _removeLocalDocumentsForCode(String docCode) async {
    final matching = _draft!.supportingDocuments
        .where((d) => d.documentCode == docCode)
        .toList();
    for (final doc in matching) {
      await _documentStore.deleteFile(doc.localFilePath);
    }
    _draft!.supportingDocuments.removeWhere((d) => d.documentCode == docCode);
  }

  Future<SupportingDocument> _processAndSaveDocument(
    String docCode,
    String fileName,
    List<int> bytes,
  ) async {
    final processed = await _documentProcessor.processDocument(
      Uint8List.fromList(bytes),
      originalFileName: fileName,
    );

    final docId = const Uuid().v4();
    final localPath = await _documentStore.saveFile(
      draftUuid: _draft!.draftUuid,
      documentId: docId,
      fileName: processed.fileName,
      bytes: processed.bytes,
    );

    return SupportingDocument(
      id: docId,
      documentCode: docCode,
      fileName: processed.fileName,
      mimeType: processed.mimeType,
      fileSizeInBytes: processed.sizeInBytes,
      localFilePath: localPath,
    );
  }

  Future<void> attachDocument(String docCode, String fileName, List<int> bytes) async {
    if (_draft == null) return;
    if (isDocumentCapReached) {
      throw const DocumentLimitException(
        'Maximum of $maxSupportingDocuments supporting documents reached. Remove a file before adding another.',
      );
    }

    final doc = await _processAndSaveDocument(docCode, fileName, bytes);
    _draft!.supportingDocuments.add(doc);
    await saveDraft();
  }

  Future<void> replaceDocument(String documentId, String fileName, List<int> bytes) async {
    if (_draft == null) return;
    final index = _draft!.supportingDocuments.indexWhere((d) => d.id == documentId);
    if (index == -1) return;

    final existing = _draft!.supportingDocuments[index];
    final replacement = await _processAndSaveDocument(existing.documentCode, fileName, bytes);
    await _documentStore.deleteFile(existing.localFilePath);
    _draft!.supportingDocuments[index] = replacement;
    await saveDraft();
  }

  Future<void> removeDocument(String docCode) async {
    if (_draft == null) return;
    await _removeLocalDocumentsForCode(docCode);
    _draft!.documentStoragePaths.remove(docCode);
    await saveDraft();
  }

  Future<void> removeDocumentById(String documentId) async {
    if (_draft == null) return;
    final index = _draft!.supportingDocuments.indexWhere((d) => d.id == documentId);
    if (index == -1) return;
    final removed = _draft!.supportingDocuments.removeAt(index);
    await _documentStore.deleteFile(removed.localFilePath);
    if (documentsForCode(removed.documentCode).isEmpty) {
      _draft!.documentStoragePaths.remove(removed.documentCode);
    }
    await saveDraft();
  }

  Future<Uint8List?> readLocalDocumentBytes(String localFilePath) {
    return _documentStore.readFile(localFilePath);
  }

  Future<void> saveDraft() async {
    if (_draft != null) {
      await HiveDraftService.saveDraft(_draft!);
      notifyListeners();
    }
  }

  Future<bool> _uploadSingleDocument(SupportingDocument doc) async {
    if (_draft == null) return false;
    if (doc.isUploaded) {
      _uploadStates[doc.id] = const DocumentUploadState(
        status: DocumentUploadStatus.uploaded,
        progress: 1.0,
      );
      return true;
    }

    final bytes = await _documentStore.readFile(doc.localFilePath);
    if (bytes == null) {
      _uploadStates[doc.id] = const DocumentUploadState(
        status: DocumentUploadStatus.failed,
        progress: 0.0,
        errorMessage: 'Local file missing. Please re-attach this document.',
      );
      notifyListeners();
      return false;
    }

    _uploadStates[doc.id] = const DocumentUploadState(
      status: DocumentUploadStatus.uploading,
      progress: 0.1,
    );
    notifyListeners();

    try {
      final remotePath = await _appRepo.uploadSupportingDocument(
        draftUuid: _draft!.draftUuid,
        document: doc,
        bytes: bytes,
        onProgress: (progress) {
          _uploadStates[doc.id] = DocumentUploadState(
            status: DocumentUploadStatus.uploading,
            progress: progress.clamp(0.0, 0.99),
          );
          notifyListeners();
        },
      );

      final idx = _draft!.supportingDocuments.indexWhere((d) => d.id == doc.id);
      if (idx != -1) {
        _draft!.supportingDocuments[idx] =
            _draft!.supportingDocuments[idx].copyWith(
              remoteStoragePath: remotePath,
            );
      }
      _draft!.documentStoragePaths[doc.documentCode] = remotePath;
      await HiveDraftService.saveDraft(_draft!);

      _uploadStates[doc.id] = const DocumentUploadState(
        status: DocumentUploadStatus.uploaded,
        progress: 1.0,
      );
      notifyListeners();
      return true;
    } catch (e) {
      _uploadStates[doc.id] = DocumentUploadState(
        status: DocumentUploadStatus.failed,
        progress: 0.0,
        errorMessage: e.toString().replaceAll('Exception: ', ''),
      );
      notifyListeners();
      return false;
    }
  }

  /// Retry uploading a single failed Supporting Document inline without losing draft state.
  Future<bool> retryDocumentUpload(String documentId) async {
    if (_draft == null) return false;
    final doc = _findSupportingDocument(documentId);
    if (doc == null) return false;
    return _uploadSingleDocument(doc);
  }

  Future<String> submitFinalApplication({String? loggedInCitizenId, int? clientElapsedMs}) async {
    if (_draft == null) throw Exception("No active draft found");

    final pendingDocs = List<SupportingDocument>.from(_draft!.supportingDocuments);
    for (final doc in pendingDocs) {
      await _uploadSingleDocument(doc);
    }

    final anyFailed = _draft!.supportingDocuments.any((d) => !d.isUploaded);
    if (anyFailed) {
      throw const DocumentUploadException(
        'Some supporting documents failed to upload. Please retry failed files.',
      );
    }

    final app = await _appRepo.submitApplication(
      _draft!,
      applicantId: loggedInCitizenId,
      clientElapsedMs: clientElapsedMs,
    );
    final trackingNo = app.trackingNumber.isNotEmpty ? app.trackingNumber : 'LA-${DateTime.now().millisecondsSinceEpoch}';

    await _clearDraftFilesAndPrefs();
    _draft = null;
    _requiredDocuments = [];
    _uploadStates.clear();
    notifyListeners();
    return trackingNo;
  }
}
