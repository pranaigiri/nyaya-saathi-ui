import '../../models/document_master.dart';

/// Formats a byte count into a human-readable `B`, `KB`, or `MB` string.
String formatByteSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
}

/// Resolves a display label for a Supporting Document from [documentLabels],
/// [masterDocuments], [fallbackName], or the `'OTHER'` / raw code fallback.
String resolveSupportingDocumentLabel(
  String documentCode, {
  Map<String, String> documentLabels = const {},
  Iterable<DocumentMaster> masterDocuments = const [],
  String? fallbackName,
}) {
  final mapped = documentLabels[documentCode];
  if (mapped != null && mapped.isNotEmpty) return mapped;

  for (final doc in masterDocuments) {
    if (doc.documentCode == documentCode && doc.documentName.isNotEmpty) {
      return doc.documentName;
    }
  }

  if (fallbackName != null && fallbackName.isNotEmpty) return fallbackName;
  if (documentCode == 'OTHER') return 'Other Supporting Document';
  return documentCode;
}
