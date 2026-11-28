import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nyaya_saathi/data/models/district.dart';
import 'package:nyaya_saathi/data/models/gender_option.dart';
import 'package:nyaya_saathi/data/repositories/apply_repository.dart';
import 'package:nyaya_saathi/data/repositories/local_apply_repository.dart';
import 'package:nyaya_saathi/models/advocate.dart';
import 'package:nyaya_saathi/models/case_type_master.dart';
import 'package:nyaya_saathi/models/document_master.dart';
import 'package:nyaya_saathi/models/legal_aid_category.dart';
import 'package:nyaya_saathi/models/taluka.dart';
import 'package:nyaya_saathi/providers/apply_data_provider.dart';
import 'package:nyaya_saathi/providers/draft_provider.dart';
import 'package:nyaya_saathi/screens/apply_flow/step1_category_screen.dart';
import 'package:nyaya_saathi/screens/apply_flow/step2_applicant_details_screen.dart';
import 'package:nyaya_saathi/screens/apply_flow/step3_casetype_screen.dart';

class _FlakyApplyRepository implements ApplyRepository {
  final _inner = LocalApplyRepository();
  bool failCategories;
  bool failDistricts;
  bool failCaseTypes;

  _FlakyApplyRepository({
    this.failCategories = false,
    this.failDistricts = false,
    this.failCaseTypes = false,
  });

  @override
  Future<List<LegalAidCategory>> getLegalAidCategories() async {
    if (failCategories) throw Exception('Failed to fetch categories');
    return _inner.getLegalAidCategories();
  }

  @override
  Future<List<District>> getDistricts() async {
    if (failDistricts) throw Exception('Failed to fetch districts');
    return _inner.getDistricts();
  }

  @override
  Future<List<CaseTypeMaster>> getCaseTypes() async {
    if (failCaseTypes) throw Exception('Failed to fetch case types');
    return _inner.getCaseTypes();
  }

  @override
  Future<List<Advocate>> getAdvocatesForDistrict(String districtId) =>
      _inner.getAdvocatesForDistrict(districtId);

  @override
  Future<List<DocumentMaster>> getDocumentTypes() => _inner.getDocumentTypes();

  @override
  Future<List<GenderOption>> getGenderOptions() => _inner.getGenderOptions();

  @override
  Future<List<DocumentMaster>> getRequiredDocuments({
    required String categoryId,
    required String caseTypeId,
  }) =>
      _inner.getRequiredDocuments(
        categoryId: categoryId,
        caseTypeId: caseTypeId,
      );

  @override
  Future<List<Taluka>> getTalukas({String? districtId}) =>
      _inner.getTalukas(districtId: districtId);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Widget wrapWithProviders({
    required ApplyDataProvider applyDataProvider,
    required DraftProvider draftProvider,
    required Widget child,
  }) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<ApplyDataProvider>.value(value: applyDataProvider),
        ChangeNotifierProvider<DraftProvider>.value(value: draftProvider),
      ],
      child: MaterialApp(
        home: Scaffold(body: child),
      ),
    );
  }

  group('Apply Wizard Reliability Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets('Step 2 preserves prefilled Citizen email when saving', (tester) async {
      final applyDataProvider = ApplyDataProvider(LocalApplyRepository());
      final draftProvider = DraftProvider();
      draftProvider.setApplyDataProvider(applyDataProvider);
      await draftProvider.startNewDraft();
      await draftProvider.updateApplicantDetails(
        fullName: 'Passang Lhamu',
        gender: 'Female',
        villageTown: 'Gangtok',
        districtId: '162e0db6-feb9-44ea-9476-483c844f4956',
        districtName: 'Gangtok',
        email: 'citizen@example.com',
        phone: '9876543210',
      );

      bool nextCalled = false;
      await tester.pumpWidget(
        wrapWithProviders(
          applyDataProvider: applyDataProvider,
          draftProvider: draftProvider,
          child: Step2ApplicantDetailsScreen(
            onNext: () => nextCalled = true,
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Next: Case Type'));
      await tester.pumpAndSettle();

      expect(nextCalled, isTrue);
      expect(draftProvider.draft!.email, equals('citizen@example.com'));
    });

    testWidgets('Step 1 displays error message and working Retry button when categories fail to load', (tester) async {
      final repo = _FlakyApplyRepository(failCategories: true);
      final applyDataProvider = ApplyDataProvider(repo);
      final draftProvider = DraftProvider();
      draftProvider.setApplyDataProvider(applyDataProvider);
      await draftProvider.startNewDraft();

      await tester.pumpWidget(
        wrapWithProviders(
          applyDataProvider: applyDataProvider,
          draftProvider: draftProvider,
          child: Step1CategoryScreen(onNext: () {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Failed to load categories'), findsOneWidget);
      final retryBtn = find.widgetWithText(ElevatedButton, 'Retry');
      expect(retryBtn, findsOneWidget);

      repo.failCategories = false;
      await tester.tap(retryBtn);
      await tester.pumpAndSettle();

      expect(find.text('Scheduled Caste or Scheduled Tribe'), findsOneWidget);
    });

    testWidgets('Step 2 displays error message and working Retry button when districts fail to load', (tester) async {
      final repo = _FlakyApplyRepository(failDistricts: true);
      final applyDataProvider = ApplyDataProvider(repo);
      final draftProvider = DraftProvider();
      draftProvider.setApplyDataProvider(applyDataProvider);
      await draftProvider.startNewDraft();

      await tester.pumpWidget(
        wrapWithProviders(
          applyDataProvider: applyDataProvider,
          draftProvider: draftProvider,
          child: Step2ApplicantDetailsScreen(onNext: () {}, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Failed to load districts'), findsOneWidget);
      final retryBtn = find.text('Retry');
      expect(retryBtn, findsOneWidget);

      repo.failDistricts = false;
      await tester.ensureVisible(retryBtn);
      await tester.tap(retryBtn);
      await tester.pumpAndSettle();

      expect(find.text('Select district'), findsOneWidget);
    });

    testWidgets('Step 3 displays error message and working Retry button when case types fail to load', (tester) async {
      final repo = _FlakyApplyRepository(failCaseTypes: true);
      final applyDataProvider = ApplyDataProvider(repo);
      final draftProvider = DraftProvider();
      draftProvider.setApplyDataProvider(applyDataProvider);
      await draftProvider.startNewDraft();

      await tester.pumpWidget(
        wrapWithProviders(
          applyDataProvider: applyDataProvider,
          draftProvider: draftProvider,
          child: Step3CaseTypeScreen(onNext: () {}, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -400));
      await tester.pumpAndSettle();

      expect(find.textContaining('Failed to load case types'), findsOneWidget);
      final retryBtn = find.text('Retry');
      expect(retryBtn, findsOneWidget);

      repo.failCaseTypes = false;
      await tester.ensureVisible(retryBtn);
      await tester.tap(retryBtn);
      await tester.pumpAndSettle();

      expect(find.textContaining('Failed to load case types'), findsNothing);
      expect(find.text('Search Case Type...'), findsOneWidget);
    });
  });
}
