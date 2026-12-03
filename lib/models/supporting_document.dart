/// A locally cached or uploaded Supporting Document attached to a Legal Aid Application.
class SupportingDocument {
  final String id;
  final String documentCode;
  final String fileName;
  final String mimeType;
  final int fileSizeInBytes;
  final String localFilePath;
  final String? remoteStoragePath;
  final String? documentName;
  final String? signedUrl;
  final bool isVerified;
  final String? uploadedAt;
  final bool isMasked;

  const SupportingDocument({
    required this.id,
    required this.documentCode,
    required this.fileName,
    required this.mimeType,
    required this.fileSizeInBytes,
    required this.localFilePath,
    this.remoteStoragePath,
    this.documentName,
    this.signedUrl,
    this.isVerified = false,
    this.uploadedAt,
    this.isMasked = false,
  });

  bool get isPdf => mimeType == 'application/pdf';
  bool get isUploaded =>
      !isMasked &&
      remoteStoragePath != null &&
      remoteStoragePath!.isNotEmpty;

  String get displayLabel {
    if (documentName != null && documentName!.isNotEmpty) {
      return documentName!;
    }
    if (documentCode == 'OTHER') return 'Other Supporting Document';
    return documentCode;
  }

  String get fileExtension {
    if (mimeType == 'application/pdf') return 'pdf';
    if (mimeType == 'image/png') return 'png';
    if (mimeType == 'image/jpeg') return 'jpg';
    final dot = fileName.lastIndexOf('.');
    if (dot != -1 && dot < fileName.length - 1) {
      return fileName.substring(dot + 1).toLowerCase();
    }
    return 'jpg';
  }

  SupportingDocument copyWith({
    String? id,
    String? documentCode,
    String? fileName,
    String? mimeType,
    int? fileSizeInBytes,
    String? localFilePath,
    String? remoteStoragePath,
    String? documentName,
    String? signedUrl,
    bool? isVerified,
    String? uploadedAt,
    bool? isMasked,
  }) {
    return SupportingDocument(
      id: id ?? this.id,
      documentCode: documentCode ?? this.documentCode,
      fileName: fileName ?? this.fileName,
      mimeType: mimeType ?? this.mimeType,
      fileSizeInBytes: fileSizeInBytes ?? this.fileSizeInBytes,
      localFilePath: localFilePath ?? this.localFilePath,
      remoteStoragePath: remoteStoragePath ?? this.remoteStoragePath,
      documentName: documentName ?? this.documentName,
      signedUrl: signedUrl ?? this.signedUrl,
      isVerified: isVerified ?? this.isVerified,
      uploadedAt: uploadedAt ?? this.uploadedAt,
      isMasked: isMasked ?? this.isMasked,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'documentCode': documentCode,
    'fileName': fileName,
    'mimeType': mimeType,
    'fileSizeInBytes': fileSizeInBytes,
    'localFilePath': localFilePath,
    'remoteStoragePath': remoteStoragePath,
    if (documentName != null) 'documentName': documentName,
    if (signedUrl != null) 'signedUrl': signedUrl,
    'isVerified': isVerified,
    if (uploadedAt != null) 'uploadedAt': uploadedAt,
    'isMasked': isMasked,
  };

  factory SupportingDocument.fromJson(Map<String, dynamic> json) {
    final docMaster = json['document_master'] is Map
        ? Map<String, dynamic>.from(json['document_master'] as Map)
        : null;
    final masked = json['is_masked'] == true || json['isMasked'] == true;
    final rawFileName =
        (json['fileName'] ?? json['file_name'])?.toString() ?? '';
    final rawStoragePath = masked
        ? null
        : (json['remoteStoragePath'] ?? json['file_url'])?.toString();
    final rawSignedUrl = masked
        ? null
        : (json['signedUrl'] ?? json['signed_url'])?.toString();
    final explicitMime = (json['mimeType'] ?? json['mime_type'])?.toString();

    return SupportingDocument(
      id: json['id']?.toString() ?? '',
      documentCode:
          (json['documentCode'] ??
                  json['document_code'] ??
                  docMaster?['document_code'])
              ?.toString() ??
          '',
      fileName: rawFileName,
      mimeType: _resolveMimeType(
        explicitMime: explicitMime,
        fileName: rawFileName,
        storagePath: rawStoragePath,
      ),
      fileSizeInBytes:
          ((json['fileSizeInBytes'] ?? json['file_size_in_bytes']) as num?)
              ?.toInt() ??
          0,
      localFilePath:
          (json['localFilePath'] ?? json['local_file_path'])?.toString() ?? '',
      remoteStoragePath: rawStoragePath,
      documentName:
          (json['documentName'] ??
                  json['document_name'] ??
                  docMaster?['document_name'])
              ?.toString(),
      signedUrl: rawSignedUrl,
      isVerified:
          json['isVerified'] == true || json['is_verified'] == true,
      uploadedAt: (json['uploadedAt'] ?? json['uploaded_at'])?.toString(),
      isMasked: masked,
    );
  }

  static String _resolveMimeType({
    String? explicitMime,
    required String fileName,
    String? storagePath,
  }) {
    if (explicitMime != null && explicitMime.isNotEmpty) {
      return explicitMime;
    }
    final candidate = (fileName.isNotEmpty ? fileName : (storagePath ?? ''))
        .toLowerCase();
    if (candidate.endsWith('.pdf')) return 'application/pdf';
    if (candidate.endsWith('.png')) return 'image/png';
    return 'image/jpeg';
  }
}

/// Upload lifecycle status for a locally cached Supporting Document during submission.
enum DocumentUploadStatus { pending, uploading, uploaded, failed }

/// Per-file upload progress and error state tracked during Step 5 submission.
class DocumentUploadState {
  final DocumentUploadStatus status;
  final double progress;
  final String? errorMessage;

  const DocumentUploadState({
    this.status = DocumentUploadStatus.pending,
    this.progress = 0.0,
    this.errorMessage,
  });
}
