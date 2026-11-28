import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nyaya_saathi/data/repositories/application_repository.dart';
import 'package:nyaya_saathi/models/advocate.dart';
import 'package:nyaya_saathi/models/legal_aid_application.dart';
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
  bool requestAdvocateChangeResult;
  int requestAdvocateChangeCalls = 0;

  _FakeApplicationRepository({this.requestAdvocateChangeResult = true});

  @override
  Future<List<Map<String, dynamic>>> getStatusHistory(
    String applicationId,
  ) async {
    return [];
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

  @override
  Future<bool> requestAdvocateChange({
    required String applicationId,
    String? currentAdvocateId,
    String? preferredNewAdvocateId,
    required String reason,
  }) async {
    requestAdvocateChangeCalls++;
    return requestAdvocateChangeResult;
  }
}

LegalAidApplication _buildAssignedApplication({
  String? advocatePhone = '9876543210',
}) {
  return LegalAidApplication(
    id: 'app-1',
    trackingNumber: 'SK-GTK-26-00099',
    applicantFullName: 'Tenzing Bhutia',
    applicantPhoneNumber: '9876500000',
    status: 'ADVOCATE_ASSIGNED',
    createdAt: '2026-01-10T10:00:00.000Z',
    updatedAt: '2026-01-11T10:00:00.000Z',
    assignedAdvocateId: 'adv-1',
    assignedAdvocateName: 'Adv. Karma Lepcha',
    assignedAdvocate: Advocate(
      id: 'adv-1',
      fullName: 'Adv. Karma Lepcha',
      enrollmentNumber: 'SK/2020/123',
      primaryPhoneNumber: advocatePhone ?? '',
      experienceYears: 6,
    ),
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
    LegalAidApplication? application,
    Future<bool> Function(String phone)? onDialPhone,
  }) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ChangeNotifierProvider(create: (_) => LanguageProvider()),
        ChangeNotifierProvider<AuthProvider>(
          create: (_) => _FakeAuthProvider(authenticated: isAuthenticated),
        ),
      ],
      child: MaterialApp(
        home: ApplicationDetailScreen(
          application: application ?? _buildAssignedApplication(),
          repository: repository,
          onDialPhone: onDialPhone,
        ),
      ),
    );
  }

  group('ApplicationDetailScreen auth guard', () {
    testWidgets(
      'Guest tapping Request Advocate Change is prompted to sign in instead of opening request form',
      (tester) async {
        final repo = _FakeApplicationRepository();
        await tester.pumpWidget(
          createSubject(isAuthenticated: false, repository: repo),
        );
        await tester.pump();

        final changeButton = find.text('Request Advocate Change');
        await tester.scrollUntilVisible(
          changeButton,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(changeButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('Sign In Required'), findsOneWidget);
        expect(find.text('Sign In'), findsOneWidget);
        expect(find.text('Submit Request'), findsNothing);
        expect(repo.requestAdvocateChangeCalls, 0);
      },
    );

    testWidgets(
      'Authenticated Citizen sees error SnackBar when requestAdvocateChange returns false',
      (tester) async {
        final repo = _FakeApplicationRepository(
          requestAdvocateChangeResult: false,
        );
        await tester.pumpWidget(
          createSubject(isAuthenticated: true, repository: repo),
        );
        await tester.pump();

        final changeButton = find.text('Request Advocate Change');
        await tester.scrollUntilVisible(
          changeButton,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(changeButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('Submit Request'), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'Communication issue');
        await tester.tap(find.text('Submit Request'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(repo.requestAdvocateChangeCalls, 1);
        expect(
          find.text('Request submitted. SLSA admin will review your case.'),
          findsNothing,
        );
        expect(
          find.text(
            'Advocate change request submitted successfully to SLSA.',
          ),
          findsNothing,
        );
        expect(
          find.text(
            'Failed to submit advocate change request. Please try again.',
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('ApplicationDetailScreen dialer and copy actions', () {
    testWidgets(
      'Tapping Call Advocate launches dialer with advocate phone number',
      (tester) async {
        String? dialedPhone;
        final repo = _FakeApplicationRepository();
        await tester.pumpWidget(
          createSubject(
            isAuthenticated: true,
            repository: repo,
            onDialPhone: (phone) async {
              dialedPhone = phone;
              return true;
            },
          ),
        );
        await tester.pump();

        final callButton = find.text('Call Advocate');
        await tester.scrollUntilVisible(
          callButton,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(callButton);
        await tester.pump();

        expect(dialedPhone, '9876543210');
      },
    );

    testWidgets(
      'Tapping Call Helpline launches dialer with 15100 and shows error SnackBar if dialer fails',
      (tester) async {
        String? dialedPhone;
        final repo = _FakeApplicationRepository();
        await tester.pumpWidget(
          createSubject(
            isAuthenticated: false,
            repository: repo,
            application: _buildAssignedApplication(advocatePhone: ''),
            onDialPhone: (phone) async {
              dialedPhone = phone;
              return false;
            },
          ),
        );
        await tester.pump();

        final helplineButton = find.text('Call Helpline');
        await tester.scrollUntilVisible(
          helplineButton,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(helplineButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(dialedPhone, '15100');
        expect(
          find.text('Could not open dialer. Please dial 15100 directly.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Tapping Copy Details still copies advocate info to clipboard without dialing',
      (tester) async {
        String? copiedText;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copiedText = (call.arguments as Map)['text'] as String?;
            }
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
        });

        var dialed = false;
        final repo = _FakeApplicationRepository();
        await tester.pumpWidget(
          createSubject(
            isAuthenticated: true,
            repository: repo,
            onDialPhone: (_) async {
              dialed = true;
              return true;
            },
          ),
        );
        await tester.pump();

        final copyButton = find.text('Copy Details');
        await tester.scrollUntilVisible(
          copyButton,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(copyButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(dialed, isFalse);
        expect(copiedText, contains('Adv. Karma Lepcha'));
        expect(copiedText, contains('9876543210'));
        expect(
          find.text('Advocate contact info copied to clipboard!'),
          findsOneWidget,
        );
      },
    );
  });
}
