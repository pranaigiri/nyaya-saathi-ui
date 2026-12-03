import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nyaya_saathi/providers/auth_provider.dart';
import 'package:nyaya_saathi/providers/language_provider.dart';
import 'package:nyaya_saathi/screens/auth/login_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePhoneOtpAuthProvider extends AuthProvider {
  bool nextSendResult = true;
  String nextVerifyResult = 'citizen';
  String? nextError;

  int sendCalls = 0;
  int verifyCalls = 0;
  String? lastPhone;
  String? lastOtp;

  @override
  String? get errorMessage => nextError;

  @override
  Future<bool> sendPhoneOtp(String phone) async {
    sendCalls++;
    lastPhone = phone;
    return nextSendResult;
  }

  @override
  Future<String> verifyPhoneOtp(String phone, String otp) async {
    verifyCalls++;
    lastPhone = phone;
    lastOtp = otp;
    return nextVerifyResult;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakePhoneOtpAuthProvider fakeAuthProvider;
  late LanguageProvider languageProvider;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fakeAuthProvider = _FakePhoneOtpAuthProvider();
    languageProvider = LanguageProvider()..completeFirstLaunch('en');
  });

  Widget buildLoginScreen() {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>.value(value: fakeAuthProvider),
        ChangeNotifierProvider<LanguageProvider>.value(value: languageProvider),
      ],
      child: MaterialApp(
        home: LoginScreen(
          authenticatedHomeBuilder: (_) =>
              const Scaffold(body: Text('Citizen Home')),
        ),
      ),
    );
  }

  Future<void> openPhoneOtpAndSend(WidgetTester tester, String phone) async {
    final switchBtn = find.byKey(const Key('switch_to_phone_otp_button'));
    await tester.ensureVisible(switchBtn);
    await tester.tap(switchBtn);
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('phone_otp_number_field')), phone);
    final sendBtn = find.byKey(const Key('send_otp_button'));
    await tester.ensureVisible(sendBtn);
    await tester.tap(sendBtn);
    await tester.pumpAndSettle();
  }

  testWidgets('keeps Email + Password primary and shows secondary Phone + OTP option', (tester) async {
    await tester.pumpWidget(buildLoginScreen());
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('forgot_password_button')), findsOneWidget);
    expect(find.byKey(const Key('switch_to_phone_otp_button')), findsOneWidget);
    expect(find.byKey(const Key('phone_otp_number_field')), findsNothing);
  });

  testWidgets('validates Indian phone number before calling sendPhoneOtp', (tester) async {
    await tester.pumpWidget(buildLoginScreen());
    await tester.pumpAndSettle();

    await openPhoneOtpAndSend(tester, '12345');

    expect(fakeAuthProvider.sendCalls, 0);
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('shows error SnackBar when sendPhoneOtp fails', (tester) async {
    fakeAuthProvider.nextSendResult = false;
    fakeAuthProvider.nextError = 'Too many attempts. Please wait a moment and try again.';

    await tester.pumpWidget(buildLoginScreen());
    await tester.pumpAndSettle();

    await openPhoneOtpAndSend(tester, '9876501234');

    expect(fakeAuthProvider.sendCalls, 1);
    expect(find.byKey(const Key('phone_otp_code_field')), findsNothing);
    expect(
      find.text('Too many attempts. Please wait a moment and try again.'),
      findsOneWidget,
    );
  });

  testWidgets('validates 6-digit OTP before calling verifyPhoneOtp', (tester) async {
    await tester.pumpWidget(buildLoginScreen());
    await tester.pumpAndSettle();

    await openPhoneOtpAndSend(tester, '9876501234');

    await tester.enterText(find.byKey(const Key('phone_otp_code_field')), '123');
    final verifyBtn = find.byKey(const Key('verify_otp_button'));
    await tester.ensureVisible(verifyBtn);
    await tester.tap(verifyBtn);
    await tester.pumpAndSettle();

    expect(fakeAuthProvider.verifyCalls, 0);
    expect(find.text('Please enter a valid 6-digit OTP.'), findsOneWidget);
  });

  testWidgets('sends OTP for valid 10-digit phone and verifies 6-digit OTP to sign in', (tester) async {
    await tester.pumpWidget(buildLoginScreen());
    await tester.pumpAndSettle();

    await openPhoneOtpAndSend(tester, '9876501234');

    expect(fakeAuthProvider.sendCalls, 1);
    expect(fakeAuthProvider.lastPhone, '9876501234');
    expect(find.byKey(const Key('phone_otp_code_field')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('phone_otp_code_field')), '654321');
    final verifyBtn = find.byKey(const Key('verify_otp_button'));
    await tester.ensureVisible(verifyBtn);
    await tester.tap(verifyBtn);
    await tester.pumpAndSettle();

    expect(fakeAuthProvider.verifyCalls, 1);
    expect(fakeAuthProvider.lastOtp, '654321');
    expect(find.text('Citizen Home'), findsOneWidget);
  });

  testWidgets('shows error SnackBar when OTP verification fails', (tester) async {
    fakeAuthProvider.nextVerifyResult = 'error';
    fakeAuthProvider.nextError = 'Invalid or expired OTP. Please request a new code and try again.';

    await tester.pumpWidget(buildLoginScreen());
    await tester.pumpAndSettle();

    await openPhoneOtpAndSend(tester, '9876501234');

    await tester.enterText(find.byKey(const Key('phone_otp_code_field')), '111111');
    final verifyBtn = find.byKey(const Key('verify_otp_button'));
    await tester.ensureVisible(verifyBtn);
    await tester.tap(verifyBtn);
    await tester.pumpAndSettle();

    expect(fakeAuthProvider.verifyCalls, 1);
    expect(
      find.text('Invalid or expired OTP. Please request a new code and try again.'),
      findsOneWidget,
    );
  });
}
