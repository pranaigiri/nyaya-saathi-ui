import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nyaya_saathi/core/services/document_processor_service.dart';
import 'package:nyaya_saathi/core/services/local_document_store.dart';

Uint8List _makePng({int width = 100, int height = 100}) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(30, 120, 200));
  return Uint8List.fromList(img.encodePng(image));
}

Uint8List _makeJpegWithExif({int width = 2400, int height = 1600}) {
  final image = img.Image(width: width, height: height);
  for (int y = 0; y < height; y += 20) {
    for (int x = 0; x < width; x += 20) {
      image.setPixelRgb(x, y, (x * 7) % 255, (y * 13) % 255, 180);
    }
  }
  image.exif.imageIfd['Make'] = 'TestCamera';
  image.exif.gpsIfd['GPSLatitudeRef'] = 'N';
  return Uint8List.fromList(img.encodeJpg(image, quality: 95));
}

bool _hasExifApp1Marker(Uint8List jpegBytes) {
  // JPEG APP1 marker is 0xFF 0xE1 followed by length and "Exif\0\0"
  for (int i = 0; i < jpegBytes.length - 9; i++) {
    if (jpegBytes[i] == 0xFF &&
        jpegBytes[i + 1] == 0xE1 &&
        jpegBytes[i + 4] == 0x45 && // E
        jpegBytes[i + 5] == 0x78 && // x
        jpegBytes[i + 6] == 0x69 && // i
        jpegBytes[i + 7] == 0x66) {
      return true;
    }
  }
  return false;
}

void main() {
  late DocumentProcessorService processor;

  setUp(() {
    processor = DocumentProcessorService();
  });

  group('DocumentProcessorService', () {
    test('rejects raw image files larger than 10 MB', () async {
      // Valid JPEG header + oversized payload (10 MB + 1 byte)
      final oversized = Uint8List(10 * 1024 * 1024 + 1);
      oversized[0] = 0xFF;
      oversized[1] = 0xD8;
      oversized[2] = 0xFF;

      await expectLater(
        () => processor.processImage(oversized, originalFileName: 'huge.jpg'),
        throwsA(isA<DocumentValidationException>().having(
          (e) => e.message,
          'message',
          contains('10 MB'),
        )),
      );
    });

    test('rejects spoofed or invalid magic bytes', () async {
      final spoofed = Uint8List.fromList([0x01, 0x02, 0x03, 0x04, 0x05]);

      await expectLater(
        () => processor.processImage(spoofed, originalFileName: 'fake.jpg'),
        throwsA(isA<DocumentValidationException>()),
      );
    });

    test('compresses large JPEG to <= 1600px, <= 1 MB, and strips EXIF metadata', () async {
      final rawJpeg = _makeJpegWithExif(width: 2400, height: 1600);
      expect(_hasExifApp1Marker(rawJpeg), isTrue);

      final result = await processor.processImage(
        rawJpeg,
        originalFileName: 'IMG_001.JPG',
      );

      expect(result.mimeType, equals('image/jpeg'));
      expect(result.fileName, equals('IMG_001.jpg'));
      expect(result.sizeInBytes, lessThanOrEqualTo(1024 * 1024));
      expect(_hasExifApp1Marker(result.bytes), isFalse);

      final decoded = img.decodeImage(result.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, lessThanOrEqualTo(1600));
      expect(decoded.height, lessThanOrEqualTo(1600));
    });

    test('accepts PNG and converts to JPEG without upscaling small images', () async {
      final rawPng = _makePng(width: 320, height: 240);

      final result = await processor.processImage(
        rawPng,
        originalFileName: 'scan.png',
      );

      expect(result.mimeType, equals('image/jpeg'));
      expect(result.fileName, equals('scan.jpg'));
      expect(result.sizeInBytes, lessThanOrEqualTo(1024 * 1024));

      final decoded = img.decodeImage(result.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, equals(320));
      expect(decoded.height, equals(240));
    });

    test('accepts valid PDF <= 5 MB with application/pdf mimeType and original .pdf filename', () async {
      final pdfBytes = Uint8List.fromList('%PDF-1.4\n%sample pdf body\n%%EOF'.codeUnits);

      final result = await processor.processDocument(
        pdfBytes,
        originalFileName: 'Income_Certificate.PDF',
      );

      expect(result.mimeType, equals('application/pdf'));
      expect(result.fileName, equals('Income_Certificate.PDF'));
      expect(result.sizeInBytes, equals(pdfBytes.length));
      expect(result.bytes, equals(pdfBytes));
    });

    test('rejects spoofed .pdf extension with non-PDF magic bytes', () async {
      final spoofedPdf = Uint8List.fromList([0x47, 0x49, 0x46, 0x38, 0x39, 0x61]);

      await expectLater(
        () => processor.processDocument(spoofedPdf, originalFileName: 'fake.pdf'),
        throwsA(isA<DocumentValidationException>().having(
          (e) => e.message,
          'message',
          contains('PDF'),
        )),
      );
    });

    test('rejects PDF files larger than 5 MB with clear 5 MB error message', () async {
      final oversizedPdf = Uint8List(5 * 1024 * 1024 + 1);
      oversizedPdf.setRange(0, 5, '%PDF-'.codeUnits);

      await expectLater(
        () => processor.processDocument(oversizedPdf, originalFileName: 'huge.pdf'),
        throwsA(isA<DocumentValidationException>().having(
          (e) => e.message,
          'message',
          contains('5 MB'),
        )),
      );
    });
  });

  group('FileLocalDocumentStore', () {
    test('writes, reads, deletes, and clears draft files on disk', () async {
      final tempRoot = Directory.systemTemp.createTempSync('nyaya_store_test_');
      addTearDown(() {
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
      });

      final store = FileLocalDocumentStore(directoryProvider: () async => tempRoot);
      final bytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]);

      final savedPath = await store.saveFile(
        draftUuid: 'draft-123',
        documentId: 'doc-1',
        fileName: 'id_card.jpg',
        bytes: bytes,
      );

      expect(File(savedPath).existsSync(), isTrue);
      expect(await store.readFile(savedPath), equals(bytes));

      await store.deleteFile(savedPath);
      expect(File(savedPath).existsSync(), isFalse);

      final savedPath2 = await store.saveFile(
        draftUuid: 'draft-123',
        documentId: 'doc-2',
        fileName: 'income.jpg',
        bytes: bytes,
      );
      expect(File(savedPath2).existsSync(), isTrue);

      await store.clearDraftFiles('draft-123');
      expect(File(savedPath2).existsSync(), isFalse);
    });
  });
}
