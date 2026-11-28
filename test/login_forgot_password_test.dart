import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nyaya_saathi/providers/auth_provider.dart';
import 'package:nyaya_saathi/providers/language_provider.dart';
import 'package:nyaya_saathi/screens/auth/login_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class FakeAuthProvider extends AuthProvider {
  bool nextResult = true;
  String? nextError;
  Completer<bool>? pendingCompleter;
  String? lastResetEmail;
  int resetCallCount = 0;

  @override
  String? get errorMessage => nextError;

  @override
  Future<bool> sendPasswordResetEmail(String email) async {
    resetCallCount++;
    lastResetEmail = email.trim();
    if (pendingCompleter != null) {
      return pendingCompleter!.future;
    }
    return nextResult;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AuthProvider.sendPasswordResetEmail', () {
    test('returns true and clears errorMessage when reset succeeds', () async {
      String? capturedEmail;
      final authProvider = AuthProvider(
        resetPasswordFn: (email) async {
          capturedEmail = email;
        },
      );

      final result = await authProvider.sendPasswordResetEmail('  citizen@example.com  ');

      expect(result, isTrue);
      expect(capturedEmail, 'citizen@example.com');
      expect(authProvider.isLoading, isFalse);
      expect(authProvider.errorMessage, isNull);
    });

    test('returns false with mapped message on AuthException rate limit', () async {
      final authProvider = AuthProvider(
        resetPasswordFn: (_) async {
          throw const AuthException('Email rate limit exceeded');
        },
      );

      final result = await authProvider.sendPasswordResetEmail('citizen@example.com');

      expect(result, isFalse);
      expect(authProvider.isLoading, isFalse);
      expect(authProvider.errorMessage, 'Too many attempts. Please wait a moment and try again.');
    });

    test('returns false with connection message on unexpected error', () async {
      final authProvider = AuthProvider(
        resetPasswordFn: (_) async {
          throw Exception('SocketException');
        },
      );

      final result = await authProvider.sendPasswordResetEmail('citizen@example.com');

      expect(result, isFalse);
      expect(authProvider.isLoading, isFalse);
      expect(authProvider.errorMessage, 'Unable to connect. Please check your internet connection.');
    });
  });

  group('LoginScreen Forgot Password Flow', () {
    late FakeAuthProvider fakeAuthProvider;
    late LanguageProvider languageProvider;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      fakeAuthProvider = FakeAuthProvider();
      languageProvider = LanguageProvider()..completeFirstLaunch('en');
    });

    Widget buildLoginScreen() {
      return MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>.value(value: fakeAuthProvider),
          ChangeNotifierProvider<LanguageProvider>.value(value: languageProvider),
        ],
        child: const MaterialApp(
          home: LoginScreen(),
        ),
      );
    }

    testWidgets('shows Forgot Password button and pre-fills typed email in dialog', (tester) async {
      await tester.pumpWidget(buildLoginScreen());
      await tester.pumpAndSettle();

      // Type email on LoginScreen first
      await tester.enterText(find.byType(TextField).first, 'citizen@example.com');
      await tester.pump();

      final forgotBtn = find.byKey(const Key('forgot_password_button'));
      expect(forgotBtn, findsOneWidget);

      await tester.ensureVisible(forgotBtn);
      await tester.tap(forgotBtn);
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      final dialogEmailField = tester.widget<TextFormField>(
        find.byKey(const Key('forgot_password_email_field')),
      );
      expect(dialogEmailField.controller?.text, 'citizen@example.com');
    });

    testWidgets('validates empty and invalid email before submitting', (tester) async {
      await tester.pumpWidget(buildLoginScreen());
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('forgot_password_button')));
      await tester.tap(find.byKey(const Key('forgot_password_button')));
      await tester.pumpAndSettle();

      // Empty submit
      await tester.tap(find.byKey(const Key('forgot_password_submit_button')));
      await tester.pump();
      expect(find.text('please_enter_email'), findsOneWidget);
      expect(fakeAuthProvider.resetCallCount, 0);

      // Invalid email submit
      await tester.enterText(find.byKey(const Key('forgot_password_email_field')), 'not-an-email');
      await tester.tap(find.byKey(const Key('forgot_password_submit_button')));
      await tester.pump();
      expect(find.text('please_enter_valid_email'), findsOneWidget);
      expect(fakeAuthProvider.resetCallCount, 0);
    });

    testWidgets('shows loading state and confirmation feedback on successful reset', (tester) async {
      final completer = Completer<bool>();
      fakeAuthProvider.pendingCompleter = completer;

      await tester.pumpWidget(buildLoginScreen());
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('forgot_password_button')));
      await tester.tap(find.byKey(const Key('forgot_password_button')));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('forgot_password_email_field')), 'citizen@example.com');
      await tester.tap(find.byKey(const Key('forgot_password_submit_button')));
      await tester.pump();

      // Loading indicator shown while request is in flight
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(fakeAuthProvider.resetCallCount, 1);
      expect(fakeAuthProvider.lastResetEmail, 'citizen@example.com');

      // Complete successfully
      completer.complete(true);
      await tester.pumpAndSettle();

      expect(find.text('forgot_password_sent_body'), findsOneWidget);
    });

    testWidgets('shows mapped error feedback when reset fails', (tester) async {
      fakeAuthProvider.nextResult = false;
      fakeAuthProvider.nextError = 'Too many attempts. Please wait a moment and try again.';

      await tester.pumpWidget(buildLoginScreen());
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('forgot_password_button')));
      await tester.tap(find.byKey(const Key('forgot_password_button')));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('forgot_password_email_field')), 'citizen@example.com');
      await tester.tap(find.byKey(const Key('forgot_password_submit_button')));
      await tester.pumpAndSettle();

      expect(find.text('Too many attempts. Please wait a moment and try again.'), findsOneWidget);
    });
  });
}
