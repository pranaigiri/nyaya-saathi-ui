import 'dart:isolate';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:image/image.dart' as img;
import 'dart:typed_data';

class DocumentValidationException implements Exception {
  final String message;
  const DocumentValidationException(this.message);

  @override
  String toString() => message;
}

class ProcessedDocumentResult {
  final Uint8List bytes;
  final String fileName;
  final String mimeType;
  final int sizeInBytes;

  const ProcessedDocumentResult({
    required this.bytes,
    required this.fileName,
    required this.mimeType,
    required this.sizeInBytes,
  });
}

/// Validates and compresses user-captured or gallery images on-device.
///
/// Enforces a 10 MB raw input limit, verifies magic bytes (JPEG, PNG, WebP,
/// HEIC/HEIF), strips EXIF/GPS metadata, caps the longest edge at 1600px,
/// and encodes JPEG targeting <= 1 MB inside a background isolate.
class DocumentProcessorService {
  static const int maxRawBytes = 10 * 1024 * 1024; // 10 MB
  static const int maxPdfBytes = 5 * 1024 * 1024; // 5 MB
  static const int targetMaxImageBytes = 1 * 1024 * 1024; // 1 MB
  static const int maxImageDimension = 1600;

  static const Set<String> _heicBrands = {
    'heic',
    'heix',
    'hevc',
    'hevx',
    'mif1',
    'msf1',
  };

  /// Detects supported image format from magic bytes, or returns null if invalid.
  static String? detectImageMimeType(Uint8List bytes) {
    if (bytes.length < 4) return null;

    // JPEG: FF D8 FF
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
      return 'image/jpeg';
    }

    // PNG: 89 50 4E 47 0D 0A 1A 0A
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return 'image/png';
    }

    // WebP: RIFF....WEBP
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }

    // HEIC/HEIF: ....ftyp<brand>
    if (bytes.length >= 12 &&
        bytes[4] == 0x66 &&
        bytes[5] == 0x74 &&
        bytes[6] == 0x79 &&
        bytes[7] == 0x70) {
      final brand = String.fromCharCodes(bytes.sublist(8, 12));
      if (_heicBrands.contains(brand)) {
        return 'image/heic';
      }
    }

    return null;
  }

  /// Returns true when [bytes] starts with the `%PDF-` magic header.
  static bool isPdfBytes(Uint8List bytes) {
    return bytes.length >= 5 &&
        bytes[0] == 0x25 && // %
        bytes[1] == 0x50 && // P
        bytes[2] == 0x44 && // D
        bytes[3] == 0x46 && // F
        bytes[4] == 0x2D; // -
  }

  /// Validates and processes a Supporting Document (image or PDF).
  ///
  /// PDFs must have valid `%PDF-` magic bytes and be <= 5 MB; they are cached
  /// as-is with `application/pdf` and their original filename. Images are
  /// delegated to [processImage].
  Future<ProcessedDocumentResult> processDocument(
    Uint8List rawBytes, {
    required String originalFileName,
  }) async {
    if (rawBytes.isEmpty) {
      throw const DocumentValidationException('Selected file is empty.');
    }

    final trimmedName = originalFileName.trim();
    final hasPdfExtension = trimmedName.toLowerCase().endsWith('.pdf');

    if (isPdfBytes(rawBytes)) {
      if (rawBytes.length > maxPdfBytes) {
        throw const DocumentValidationException(
          'PDF exceeds the 5 MB maximum file size limit.',
        );
      }
      final safePdfName = trimmedName.isEmpty
          ? 'document.pdf'
          : (hasPdfExtension ? trimmedName : '$trimmedName.pdf');
      return ProcessedDocumentResult(
        bytes: rawBytes,
        fileName: safePdfName,
        mimeType: 'application/pdf',
        sizeInBytes: rawBytes.length,
      );
    }

    if (hasPdfExtension) {
      throw const DocumentValidationException(
        'Invalid or corrupted PDF file. Please select a valid PDF document.',
      );
    }

    return processImage(rawBytes, originalFileName: originalFileName);
  }

  /// Validates and compresses a raw image into a stripped JPEG <= 1 MB.
  Future<ProcessedDocumentResult> processImage(
    Uint8List rawBytes, {
    required String originalFileName,
  }) async {
    if (rawBytes.isEmpty) {
      throw const DocumentValidationException('Selected file is empty.');
    }
    if (rawBytes.length > maxRawBytes) {
      throw const DocumentValidationException(
        'Image exceeds the 10 MB maximum raw file size limit.',
      );
    }

    final detectedMime = detectImageMimeType(rawBytes);
    if (detectedMime == null) {
      throw const DocumentValidationException(
        'Unsupported or invalid image file. Please select a valid JPEG, PNG, WebP, or HEIC image.',
      );
    }

    final compressed = kIsWeb
        ? _compressImageSync(rawBytes)
        : await Isolate.run(() => _compressImageSync(rawBytes));

    if (compressed == null) {
      throw const DocumentValidationException(
        'Could not decode this image format on this device. Please convert to JPEG or PNG and try again.',
      );
    }

    return ProcessedDocumentResult(
      bytes: compressed,
      fileName: _normalizeToJpgName(originalFileName),
      mimeType: 'image/jpeg',
      sizeInBytes: compressed.length,
    );
  }

  static Uint8List? _compressImageSync(Uint8List rawBytes) {
    final decoded = img.decodeImage(rawBytes);
    if (decoded == null) return null;

    var working = img.bakeOrientation(decoded);
    // Strip all EXIF / GPS metadata before re-encoding.
    working.exif.clear();

    if (working.width > maxImageDimension || working.height > maxImageDimension) {
      working = working.width >= working.height
          ? img.copyResize(working, width: maxImageDimension)
          : img.copyResize(working, height: maxImageDimension);
    }

    const qualities = [82, 72, 60, 48, 35];
    Uint8List encoded = Uint8List(0);
    for (final q in qualities) {
      encoded = Uint8List.fromList(img.encodeJpg(working, quality: q));
      if (encoded.length <= targetMaxImageBytes) {
        return encoded;
      }
    }

    // Fallback downscale if still > 1 MB at lowest quality step.
    while (encoded.length > targetMaxImageBytes &&
        working.width > 400 &&
        working.height > 400) {
      working = img.copyResize(
        working,
        width: (working.width * 0.8).round(),
      );
      encoded = Uint8List.fromList(img.encodeJpg(working, quality: 35));
    }

    return encoded;
  }

  static String _normalizeToJpgName(String original) {
    final trimmed = original.trim();
    if (trimmed.isEmpty) return 'document.jpg';
    final dotIndex = trimmed.lastIndexOf('.');
    if (dotIndex <= 0) return '$trimmed.jpg';
    return '${trimmed.substring(0, dotIndex)}.jpg';
  }
}
