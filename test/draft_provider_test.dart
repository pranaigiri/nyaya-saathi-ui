import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nyaya_saathi/data/repositories/application_repository.dart';
import 'package:nyaya_saathi/data/repositories/local_apply_repository.dart';
import 'package:nyaya_saathi/models/draft_application_model.dart';
import 'package:nyaya_saathi/providers/draft_provider.dart';

class _FailingUploadApplicationRepository extends ApplicationRepository {
  @override
  Future<String> uploadDocument({
    required String draftUuid,
    required String docCode,
    required String fileName,
    required List<int> bytes,
  }) async {
    throw Exception('Storage upload failed');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Nyaya Saathi Business Logic Tests', () {
    test('Local apply repository returns categories and case types', () async {
      final repo = LocalApplyRepository();
      final categories = await repo.getLegalAidCategories();
      final caseTypes = await repo.getCaseTypes();

      expect(categories, isNotEmpty);
      expect(caseTypes, isNotEmpty);
    });

    test('Draft Application model serialization', () {
      final draft = DraftApplicationModel(
        draftUuid: 'test-uuid-123',
        fullName: 'Passang Lhamu',
        villageTown: 'Namchi',
        districtId: '7c7faa9f-4cbb-450d-9046-15ef51430cd9',
        districtName: 'Namchi',
        phone: '9876543210',
      );

      final json = draft.toJson();
      final restored = DraftApplicationModel.fromJson(json);

      expect(restored.draftUuid, equals('test-uuid-123'));
      expect(restored.fullName, equals('Passang Lhamu'));
      expect(
        restored.districtId,
        equals('7c7faa9f-4cbb-450d-9046-15ef51430cd9'),
      );
    });

    test('attachDocument rethrows on storage failure and leaves document unattached', () async {
      SharedPreferences.setMockInitialValues({});
      final provider = DraftProvider(appRepo: _FailingUploadApplicationRepository());
      await provider.startNewDraft();

      await expectLater(
        () => provider.attachDocument('ID_PROOF', 'id.jpg', [1, 2, 3]),
        throwsException,
      );

      expect(provider.draft!.documentStoragePaths.containsKey('ID_PROOF'), isFalse);
    });
  });
}
