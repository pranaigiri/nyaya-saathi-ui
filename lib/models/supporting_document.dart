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
