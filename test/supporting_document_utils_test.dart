import 'package:flutter_test/flutter_test.dart';
import 'package:nyaya_saathi/core/utils/supporting_document_utils.dart';
import 'package:nyaya_saathi/models/document_master.dart';

void main() {
  group('formatByteSize', () {
    test('formats bytes below 1 KB', () {
      expect(formatByteSize(0), '0 B');
      expect(formatByteSize(512), '512 B');
      expect(formatByteSize(1023), '1023 B');
    });

    test('formats kilobytes with one decimal place', () {
      expect(formatByteSize(1024), '1.0 KB');
      expect(formatByteSize(1536), '1.5 KB');
      expect(formatByteSize(1024 * 1024 - 1), '1024.0 KB');
    });

    test('formats megabytes with two decimal places', () {
      expect(formatByteSize(1024 * 1024), '1.00 MB');
      expect(formatByteSize((2.5 * 1024 * 1024).round()), '2.50 MB');
    });
  });

  group('resolveSupportingDocumentLabel', () {
    test('prefers mapped label from documentLabels', () {
      expect(
        resolveSupportingDocumentLabel(
          'INCOME_CERT',
          documentLabels: const {'INCOME_CERT': 'Income Certificate'},
          fallbackName: 'Fallback',
        ),
        'Income Certificate',
      );
    });

    test('resolves from masterDocuments when documentLabels has no entry', () {
      const docs = [
        DocumentMaster(
          id: 'doc-1',
          documentCode: 'ID_PROOF',
          documentName: 'Identity Proof',
          isRequired: true,
        ),
      ];
      expect(
        resolveSupportingDocumentLabel('ID_PROOF', masterDocuments: docs),
        'Identity Proof',
      );
    });

    test('uses fallbackName before OTHER default and raw code', () {
      expect(
        resolveSupportingDocumentLabel('OTHER', fallbackName: 'Custom Notice'),
        'Custom Notice',
      );
      expect(
        resolveSupportingDocumentLabel('OTHER'),
        'Other Supporting Document',
      );
      expect(
        resolveSupportingDocumentLabel('UNKNOWN_CODE'),
        'UNKNOWN_CODE',
      );
    });
  });
}
