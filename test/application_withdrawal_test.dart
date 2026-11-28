import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nyaya_saathi/data/repositories/application_repository.dart';
import 'package:nyaya_saathi/models/legal_aid_application.dart';
import 'package:nyaya_saathi/providers/application_provider.dart';
import 'package:nyaya_saathi/providers/auth_provider.dart';
import 'package:nyaya_saathi/providers/language_provider.dart';
import 'package:nyaya_saathi/providers/theme_provider.dart';
import 'package:nyaya_saathi/screens/citizen/application_detail_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeAuthProvider extends AuthProvider {
  final bool authenticated;

  _FakeAuthProvider({required this.authenticated});

  @override
  bool get isAuthenticated => authenticated;
}

class _FakeApplicationRepository extends ApplicationRepository {
  bool withdrawResult;
  int withdrawCalls = 0;
  String? lastWithdrawnId;
  String? lastWithdrawalReason;
  int getMyApplicationsCalls = 0;
  LegalAidApplication? detailAfterWithdraw;

  _FakeApplicationRepository({this.withdrawResult = true});

  @override
  Future<List<LegalAidApplication>> getMyApplications() async {
    getMyApplicationsCalls++;
    return detailAfterWithdraw != null ? [detailAfterWithdraw!] : [];
  }

  @override
  Future<LegalAidApplication?> getApplicationDetail(String applicationId) async {
    return detailAfterWithdraw;
  }

  @override
  Future<List<Map<String, dynamic>>> getStatusHistory(
    String applicationId,
  ) async {
    return [];
  }

  @override
  Future<bool> withdrawApplication(String applicationId, String reason) async {
    withdrawCalls++;
    lastWithdrawnId = applicationId;
    lastWithdrawalReason = reason;
    return withdrawResult;
  }

  @override
  RealtimeChannel subscribeToApplications({
    required void Function(PostgresChangePayload payload) onData,
  }) {
    throw UnimplementedError('No realtime in unit test');
  }

  @override
  RealtimeChannel subscribeToApplicationDetail({
    required String applicationId,
    required void Function(PostgresChangePayload payload) onData,
  }) {
    throw UnimplementedError('No realtime in unit test');
  }

  @override
  RealtimeChannel subscribeToStatusHistory({
    required String applicationId,
    required void Function(PostgresChangePayload payload) onData,
  }) {
    throw UnimplementedError('No realtime in unit test');
  }
}

LegalAidApplication _buildApplication({
  String status = 'SUBMITTED',
  String? withdrawalReason,
}) {
  return LegalAidApplication(
    id: 'app-1',
    trackingNumber: 'SK-GTK-26-00099',
    applicantFullName: 'Tenzing Bhutia',
    applicantPhoneNumber: '9876500000',
    status: status,
    isWithdrawnByCitizen: status == 'WITHDRAWN',
    withdrawalReason: withdrawalReason,
    createdAt: '2026-01-10T10:00:00.000Z',
    updatedAt: '2026-01-11T10:00:00.000Z',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Widget createSubject({
    required bool isAuthenticated,
    required _FakeApplicationRepository repository,
    required LegalAidApplication application,
    ApplicationProvider? applicationProvider,
  }) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ChangeNotifierProvider(create: (_) => LanguageProvider()),
        ChangeNotifierProvider<AuthProvider>(
          create: (_) => _FakeAuthProvider(authenticated: isAuthenticated),
        ),
        ChangeNotifierProvider<ApplicationProvider>(
          create: (_) =>
              applicationProvider ?? ApplicationProvider(repository),
        ),
      ],
      child: MaterialApp(
        home: ApplicationDetailScreen(
          application: application,
          repository: repository,
        ),
      ),
    );
  }

  Future<void> tapWithdrawButton(WidgetTester tester) async {
    final withdrawButton = find.widgetWithText(
      OutlinedButton,
      'Withdraw Application',
    );
    expect(withdrawButton, findsOneWidget);
    await tester.ensureVisible(withdrawButton);
    await tester.pump();
    await tester.tap(withdrawButton);
    await tester.pump();
  }

  group('ApplicationDetailScreen withdrawal flow', () {
    testWidgets(
      'Guest tapping Withdraw Application is prompted to sign in',
      (tester) async {
        final repo = _FakeApplicationRepository();

        await tester.pumpWidget(
          createSubject(
            isAuthenticated: false,
            repository: repo,
            application: _buildApplication(status: 'SUBMITTED'),
          ),
        );
        await tester.pump();

        await tapWithdrawButton(tester);

        expect(find.text('Sign In Required'), findsOneWidget);
        expect(find.text('Sign In'), findsOneWidget);
        expect(find.text('Confirm Withdrawal'), findsNothing);
        expect(repo.withdrawCalls, 0);
      },
    );

    testWidgets(
      'Authenticated Citizen must enter a non-empty reason before confirming withdrawal',
      (tester) async {
        final repo = _FakeApplicationRepository();

        await tester.pumpWidget(
          createSubject(
            isAuthenticated: true,
            repository: repo,
            application: _buildApplication(status: 'UNDER_REVIEW'),
          ),
        );
        await tester.pump();

        await tapWithdrawButton(tester);

        expect(find.text('Confirm Withdrawal'), findsOneWidget);

        await tester.tap(find.text('Confirm Withdrawal'));
        await tester.pump();

        expect(
          find.text('Please enter a reason for withdrawal'),
          findsOneWidget,
        );
        expect(repo.withdrawCalls, 0);
      },
    );

    testWidgets(
      'Confirming withdrawal persists reason, refreshes detail and list, and hides withdrawal button',
      (tester) async {
        final repo = _FakeApplicationRepository(withdrawResult: true);
        final appProvider = ApplicationProvider(repo);

        await tester.pumpWidget(
          createSubject(
            isAuthenticated: true,
            repository: repo,
            application: _buildApplication(status: 'ADVOCATE_ASSIGNED'),
            applicationProvider: appProvider,
          ),
        );
        await tester.pump();

        await tapWithdrawButton(tester);

        repo.detailAfterWithdraw = _buildApplication(
          status: 'WITHDRAWN',
          withdrawalReason: 'Issue resolved privately',
        );

        await tester.enterText(
          find.byType(TextField),
          'Issue resolved privately',
        );
        await tester.tap(find.text('Confirm Withdrawal'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(repo.withdrawCalls, 1);
        expect(repo.lastWithdrawnId, 'app-1');
        expect(repo.lastWithdrawalReason, 'Issue resolved privately');
        expect(repo.getMyApplicationsCalls, 1);
        expect(appProvider.applications.single.status, 'WITHDRAWN');
        expect(
          find.widgetWithText(OutlinedButton, 'Withdraw Application'),
          findsNothing,
        );
        expect(find.text('Issue resolved privately'), findsOneWidget);
        expect(
          find.text('Application withdrawn successfully.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Authenticated Citizen sees error SnackBar when withdrawApplication fails',
      (tester) async {
        final repo = _FakeApplicationRepository(withdrawResult: false);

        await tester.pumpWidget(
          createSubject(
            isAuthenticated: true,
            repository: repo,
            application: _buildApplication(status: 'SUBMITTED'),
          ),
        );
        await tester.pump();

        await tapWithdrawButton(tester);

        await tester.enterText(find.byType(TextField), 'No longer needed');
        await tester.tap(find.text('Confirm Withdrawal'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(repo.withdrawCalls, 1);
        expect(repo.getMyApplicationsCalls, 0);
        expect(
          find.text('Failed to withdraw application. Please try again.'),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(OutlinedButton, 'Withdraw Application'),
          findsOneWidget,
        );
      },
    );

    for (final terminalStatus in ['RESOLVED', 'REJECTED', 'WITHDRAWN']) {
      testWidgets(
        'Terminal application ($terminalStatus) does not show Withdraw Application',
        (tester) async {
          final repo = _FakeApplicationRepository();

          await tester.pumpWidget(
            createSubject(
              isAuthenticated: true,
              repository: repo,
              application: _buildApplication(status: terminalStatus),
            ),
          );
          await tester.pump();

          expect(
            find.widgetWithText(OutlinedButton, 'Withdraw Application'),
            findsNothing,
          );
        },
      );
    }
  });
}
