import 'supporting_document.dart';

class DraftApplicationModel {
  final String draftUuid;
  int stepIndex;
  String? categoryId;
  String? categoryCode;
  String? categoryName;

  // Applicant details
  String fullName;
  String gender;
  String? dob;
  String villageTown;
  String? districtId;
  String districtName;
  String? talukaId;
  String? talukaName;
  String email;
  String phone;

  // Case details
  String? caseTypeId;
  String? caseTypeCode;
  String? caseTypeName;
  String caseDetails;
  String reliefSought;
  String? preferredAdvocateId;

  // Storage path map for picked documents: docCode -> Supabase Storage Path
  Map<String, String> documentStoragePaths;

  // Locally cached Supporting Documents (persisted until atomic Submit)
  List<SupportingDocument> supportingDocuments;

  String get summaryOfGrievance => caseDetails;
  set summaryOfGrievance(String value) => caseDetails = value;

  /// A draft is only worth resuming if the user has actually entered
  /// something (category, case type, applicant info, grievance or documents).
  bool get hasMeaningfulData {
    final hasCategory = (categoryId != null && categoryId!.isNotEmpty) ||
        (categoryCode != null && categoryCode!.isNotEmpty);
    final hasCaseType = (caseTypeId != null && caseTypeId!.isNotEmpty) ||
        (caseTypeCode != null && caseTypeCode!.isNotEmpty);
    final hasApplicant = fullName.trim().isNotEmpty ||
        villageTown.trim().isNotEmpty ||
        email.trim().isNotEmpty ||
        phone.trim().isNotEmpty ||
        (districtId != null && districtId!.isNotEmpty) ||
        (dob != null && dob!.isNotEmpty);
    final hasGrievance = caseDetails.trim().isNotEmpty || reliefSought.trim().isNotEmpty;
    final hasDocuments =
        documentStoragePaths.isNotEmpty || supportingDocuments.isNotEmpty;

    return hasCategory || hasCaseType || hasApplicant || hasGrievance || hasDocuments;
  }

  DraftApplicationModel({
    required this.draftUuid,
    this.stepIndex = 0,
    this.categoryId,
    this.categoryCode,
    this.categoryName,
    this.fullName = '',
    this.gender = 'Male',
    this.dob,
    this.villageTown = '',
    this.districtId,
    this.districtName = '',
    this.talukaId,
    this.talukaName,
    this.email = '',
    this.phone = '',
    this.caseTypeId,
    this.caseTypeCode,
    this.caseTypeName,
    this.caseDetails = '',
    this.reliefSought = '',
    this.preferredAdvocateId,
    Map<String, String>? documentStoragePaths,
    List<SupportingDocument>? supportingDocuments,
  }) : documentStoragePaths = documentStoragePaths ?? {},
       supportingDocuments = supportingDocuments ?? [];

  Map<String, dynamic> toJson() => {
    'draftUuid': draftUuid,
    'stepIndex': stepIndex,
    'categoryId': categoryId,
    'categoryCode': categoryCode,
    'categoryName': categoryName,
    'fullName': fullName,
    'gender': gender,
    'dob': dob,
    'villageTown': villageTown,
    'districtId': districtId,
    'districtName': districtName,
    'talukaId': talukaId,
    'talukaName': talukaName,
    'email': email,
    'phone': phone,
    'caseTypeId': caseTypeId,
    'caseTypeCode': caseTypeCode,
    'caseTypeName': caseTypeName,
    'caseDetails': caseDetails,
    'reliefSought': reliefSought,
    'preferredAdvocateId': preferredAdvocateId,
    'documentStoragePaths': documentStoragePaths,
    'supportingDocuments': supportingDocuments.map((d) => d.toJson()).toList(),
  };

  factory DraftApplicationModel.fromJson(Map<String, dynamic> json) {
    return DraftApplicationModel(
      draftUuid: json['draftUuid'] ?? '',
      stepIndex: json['stepIndex'] ?? 0,
      categoryId: json['categoryId']?.toString(),
      categoryCode: json['categoryCode'],
      categoryName: json['categoryName'],
      fullName: json['fullName'] ?? '',
      gender: json['gender'] ?? 'Male',
      dob: json['dob'],
      villageTown: json['villageTown'] ?? '',
      districtId: json['districtId']?.toString(),
      districtName: json['districtName'] ?? '',
      talukaId: json['talukaId']?.toString(),
      talukaName: json['talukaName'],
      email: json['email'] ?? '',
      phone: json['phone'] ?? '',
      caseTypeId: json['caseTypeId']?.toString(),
      caseTypeCode: json['caseTypeCode'],
      caseTypeName: json['caseTypeName'],
      caseDetails: json['caseDetails'] ?? json['summaryOfGrievance'] ?? '',
      reliefSought: json['reliefSought'] ?? '',
      preferredAdvocateId: json['preferredAdvocateId']?.toString(),
      documentStoragePaths: Map<String, String>.from(json['documentStoragePaths'] ?? {}),
      supportingDocuments: (json['supportingDocuments'] as List<dynamic>?)
              ?.whereType<Map<String, dynamic>>()
              .map(SupportingDocument.fromJson)
              .toList() ??
          [],
    );
  }
}
