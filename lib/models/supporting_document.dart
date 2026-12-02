/// A locally cached or uploaded Supporting Document attached to a Legal Aid Application.
class SupportingDocument {
  final String id;
  final String documentCode;
  final String fileName;
  final String mimeType;
  final int fileSizeInBytes;
  final String localFilePath;
  final String? remoteStoragePath;

  const SupportingDocument({
    required this.id,
    required this.documentCode,
    required this.fileName,
    required this.mimeType,
    required this.fileSizeInBytes,
    required this.localFilePath,
    this.remoteStoragePath,
  });

  bool get isPdf => mimeType == 'application/pdf';
  bool get isUploaded =>
      remoteStoragePath != null && remoteStoragePath!.isNotEmpty;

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
  }) {
    return SupportingDocument(
      id: id ?? this.id,
      documentCode: documentCode ?? this.documentCode,
      fileName: fileName ?? this.fileName,
      mimeType: mimeType ?? this.mimeType,
      fileSizeInBytes: fileSizeInBytes ?? this.fileSizeInBytes,
      localFilePath: localFilePath ?? this.localFilePath,
      remoteStoragePath: remoteStoragePath ?? this.remoteStoragePath,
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
  };

  factory SupportingDocument.fromJson(Map<String, dynamic> json) {
    return SupportingDocument(
      id: json['id']?.toString() ?? '',
      documentCode: json['documentCode']?.toString() ?? '',
      fileName: json['fileName']?.toString() ?? '',
      mimeType: json['mimeType']?.toString() ?? 'image/jpeg',
      fileSizeInBytes: (json['fileSizeInBytes'] as num?)?.toInt() ?? 0,
      localFilePath: json['localFilePath']?.toString() ?? '',
      remoteStoragePath: json['remoteStoragePath']?.toString(),
    );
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
