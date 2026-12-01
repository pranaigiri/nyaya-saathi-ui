import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nyaya_saathi/providers/auth_provider.dart';
import 'package:nyaya_saathi/providers/language_provider.dart';
import 'package:nyaya_saathi/screens/auth/login_screen.dart';
import 'package:nyaya_saathi/screens/auth/register_screen.dart';
import 'package:nyaya_saathi/widgets/captcha_box.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeRegisterAuthProvider extends AuthProvider {
  String nextResult = 'error';
  String? nextError;
  bool nextDuplicateError = false;
  int registerCalls = 0;
  String? lastPhoneNumber;

  @override
  String? get errorMessage => nextError;

  @override
  bool get hasDuplicateRegistrationError => nextDuplicateError;

  @override
  Future<String> registerCitizen({
    required String email,
    required String password,
    required String fullName,
    String? phoneNumber,
  }) async {
    registerCalls++;
    lastPhoneNumber = phoneNumber;
    return nextResult;
  }
}

User _fakeUser(String id, String email) {
  return User(
    id: id,
    appMetadata: const {},
    userMetadata: const {},
    aud: 'authenticated',
    createdAt: '2026-12-01T00:00:00Z',
    email: email,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AuthProvider.registerCitizen duplicate phone & error handling', () {
    test('1. signup with completely new phone number normalizes and succeeds', () async {
      String? checkedPhone;
      String? signedUpPhone;

      final authProvider = AuthProvider(
        checkSignupEligibilityFn: ({required email, phoneNumber}) async {
          checkedPhone = phoneNumber;
          return const SignupPrecheckResult(
            status: SignupPrecheckStatus.eligible,
          );
        },
        signUpFn: ({required email, required password, data}) async {
          signedUpPhone = data?['phone_number'] as String?;
          return AuthResponse(
            user: _fakeUser('user-1', email),
          );
        },
      );

      final result = await authProvider.registerCitizen(
        email: 'newuser@example.com',
        password: 'password123',
        fullName: 'New Citizen',
        phoneNumber: '9812345678',
      );

      expect(result, 'confirmation_required');
      expect(checkedPhone, '9812345678');
      expect(signedUpPhone, '9812345678');
      expect(authProvider.errorMessage, isNull);
      expect(authProvider.hasDuplicateRegistrationError, isFalse);
    });

    test('2. signup with already registered phone stops at precheck without calling signUp', () async {
      var signUpCalled = false;

      final authProvider = AuthProvider(
        checkSignupEligibilityFn: ({required email, phoneNumber}) async {
          return const SignupPrecheckResult(
            status: SignupPrecheckStatus.conflict,
          );
        },
        signUpFn: ({required email, required password, data}) async {
          signUpCalled = true;
          return AuthResponse(user: _fakeUser('user-2', email));
        },
      );

      final result = await authProvider.registerCitizen(
        email: 'second@example.com',
        password: 'password123',
        fullName: 'Second Citizen',
        phoneNumber: '9812345678',
      );

      expect(result, 'error');
      expect(signUpCalled, isFalse);
      expect(authProvider.hasDuplicateRegistrationError, isTrue);
      expect(
        authProvider.errorMessage,
        AuthProvider.duplicateRegistrationMessage,
      );
    });

    test('3. signup with a different phone number succeeds', () async {
      final registeredPhones = {'9812345678'};

      final authProvider = AuthProvider(
        checkSignupEligibilityFn: ({required email, phoneNumber}) async {
          if (registeredPhones.contains(phoneNumber)) {
            return const SignupPrecheckResult(
              status: SignupPrecheckStatus.conflict,
            );
          }
          return const SignupPrecheckResult(
            status: SignupPrecheckStatus.eligible,
          );
        },
        signUpFn: ({required email, required password, data}) async {
          return AuthResponse(user: _fakeUser('user-3', email));
        },
      );

      final result = await authProvider.registerCitizen(
        email: 'third@example.com',
        password: 'password123',
        fullName: 'Third Citizen',
        phoneNumber: '9812345679',
      );

      expect(result, 'confirmation_required');
      expect(authProvider.hasDuplicateRegistrationError, isFalse);
      expect(authProvider.errorMessage, isNull);
    });

    test('4. signup with same number in different formatting normalizes consistently', () async {
      final seenPhones = <String?>[];

      final authProvider = AuthProvider(
        checkSignupEligibilityFn: ({required email, phoneNumber}) async {
          seenPhones.add(phoneNumber);
          return const SignupPrecheckResult(
            status: SignupPrecheckStatus.conflict,
          );
        },
      );

      for (final formatted in [
        '+91 98123 45678',
        '919812345678',
        '98123-45678',
        '98123 45678',
      ]) {
        final result = await authProvider.registerCitizen(
          email: 'test@example.com',
          password: 'password123',
          fullName: 'Test User',
          phoneNumber: formatted,
        );
        expect(result, 'error');
        expect(authProvider.hasDuplicateRegistrationError, isTrue);
      }

      expect(seenPhones, everyElement('9812345678'));
    });

    test('5. simultaneous signup attempts with same phone: first succeeds, second maps unexpected_failure gracefully', () async {
      final completer = Completer<void>();
      var attempt = 0;

      AuthProvider makeProvider() => AuthProvider(
            checkSignupEligibilityFn: ({required email, phoneNumber}) async {
              // Simulate race where both pass precheck before commit
              return const SignupPrecheckResult(
                status: SignupPrecheckStatus.eligible,
              );
            },
            signUpFn: ({required email, required password, data}) async {
              attempt++;
              if (attempt == 1) {
                await completer.future;
                return AuthResponse(user: _fakeUser('user-race-1', email));
              }
              await completer.future;
              throw const AuthException(
                'Database error saving new user',
                statusCode: '500',
                code: 'unexpected_failure',
              );
            },
          );

      final p1 = makeProvider();
      final p2 = makeProvider();

      final f1 = p1.registerCitizen(
        email: 'race1@example.com',
        password: 'password123',
        fullName: 'Race One',
        phoneNumber: '9812345678',
      );
      final f2 = p2.registerCitizen(
        email: 'race2@example.com',
        password: 'password123',
        fullName: 'Race Two',
        phoneNumber: '+91 98123 45678',
      );

      completer.complete();
      final results = await Future.wait([f1, f2]);

      expect(results[0], 'confirmation_required');
      expect(results[1], 'error');
      expect(p2.hasDuplicateRegistrationError, isTrue);
      expect(p2.errorMessage, AuthProvider.duplicateRegistrationMessage);
      expect(p2.errorMessage, isNot(contains('Database error')));
    });

    test('6. network interruption during signup shows connection error separately', () async {
      final authProvider = AuthProvider(
        checkSignupEligibilityFn: ({required email, phoneNumber}) async {
          return const SignupPrecheckResult(
            status: SignupPrecheckStatus.networkError,
          );
        },
      );

      final result = await authProvider.registerCitizen(
        email: 'net@example.com',
        password: 'password123',
        fullName: 'Net User',
        phoneNumber: '9812345678',
      );

      expect(result, 'error');
      expect(authProvider.hasDuplicateRegistrationError, isFalse);
      expect(authProvider.errorMessage, AuthProvider.networkErrorMessage);
    });

    test('7. failed signup followed by valid registration clears error state and succeeds', () async {
      var shouldConflict = true;

      final authProvider = AuthProvider(
        checkSignupEligibilityFn: ({required email, phoneNumber}) async {
          if (shouldConflict) {
            return const SignupPrecheckResult(
              status: SignupPrecheckStatus.conflict,
            );
          }
          return const SignupPrecheckResult(
            status: SignupPrecheckStatus.eligible,
          );
        },
        signUpFn: ({required email, required password, data}) async {
          return AuthResponse(user: _fakeUser('user-retry', email));
        },
      );

      final firstResult = await authProvider.registerCitizen(
        email: 'retry@example.com',
        password: 'password123',
        fullName: 'Retry User',
        phoneNumber: '9812345678',
      );
      expect(firstResult, 'error');
      expect(authProvider.hasDuplicateRegistrationError, isTrue);

      shouldConflict = false;
      final secondResult = await authProvider.registerCitizen(
        email: 'retry@example.com',
        password: 'password123',
        fullName: 'Retry User',
        phoneNumber: '9812345679',
      );
      expect(secondResult, 'confirmation_required');
      expect(authProvider.hasDuplicateRegistrationError, isFalse);
      expect(authProvider.errorMessage, isNull);
    });

    test('never exposes raw SQL, JSON, or stack traces from AuthException', () async {
      final authProvider = AuthProvider(
        checkSignupEligibilityFn: ({required email, phoneNumber}) async {
          return const SignupPrecheckResult(
            status: SignupPrecheckStatus.unavailable,
          );
        },
        signUpFn: ({required email, required password, data}) async {
          throw const AuthException(
            'duplicate key value violates unique constraint "profiles_phone_number_key" SQLSTATE 23505',
          );
        },
      );

      final result = await authProvider.registerCitizen(
        email: 'raw@example.com',
        password: 'password123',
        fullName: 'Raw Error',
        phoneNumber: '9812345678',
      );

      expect(result, 'error');
      expect(authProvider.hasDuplicateRegistrationError, isTrue);
      expect(authProvider.errorMessage, AuthProvider.duplicateRegistrationMessage);
      expect(authProvider.errorMessage, isNot(contains('23505')));
      expect(authProvider.errorMessage, isNot(contains('profiles_phone_number_key')));
    });
  });

  group('RegisterScreen duplicate error UI & navigation', () {
    late _FakeRegisterAuthProvider fakeAuthProvider;
    late LanguageProvider languageProvider;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      fakeAuthProvider = _FakeRegisterAuthProvider();
      languageProvider = LanguageProvider()..completeFirstLaunch('en');
    });

    Widget buildRegisterScreen() {
      return MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>.value(value: fakeAuthProvider),
          ChangeNotifierProvider<LanguageProvider>.value(value: languageProvider),
        ],
        child: const MaterialApp(
          home: RegisterScreen(),
        ),
      );
    }

    testWidgets('shows friendly message with Sign In and Recover Account actions on duplicate error', (tester) async {
      fakeAuthProvider.nextResult = 'error';
      fakeAuthProvider.nextDuplicateError = true;
      fakeAuthProvider.nextError = AuthProvider.duplicateRegistrationMessage;

      await tester.pumpWidget(buildRegisterScreen());
      await tester.pumpAndSettle();

      // Fill required fields
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'Test Citizen');
      await tester.enterText(fields.at(1), 'citizen@example.com');
      await tester.enterText(fields.at(2), '9812345678');
      await tester.enterText(fields.at(3), 'password123');
      await tester.enterText(fields.at(4), 'password123');

      final captchaBox = tester.widget<CaptchaBox>(find.byType(CaptchaBox));
      final code = captchaBox.controller!.code!;
      await tester.enterText(fields.at(5), code);

      final registerBtn = find.byType(ElevatedButton).last;
      await tester.ensureVisible(registerBtn);
      await tester.tap(registerBtn);
      await tester.pumpAndSettle();

      expect(fakeAuthProvider.registerCalls, 1);
      expect(fakeAuthProvider.lastPhoneNumber, '9812345678');
      expect(find.byKey(const Key('register_error_banner')), findsOneWidget);
      expect(find.text(AuthProvider.duplicateRegistrationMessage), findsOneWidget);
      expect(find.byKey(const Key('duplicate_error_sign_in_button')), findsOneWidget);
      expect(find.byKey(const Key('duplicate_error_recover_button')), findsOneWidget);

      // Tap Recover Account -> navigates to LoginScreen and opens Forgot Password dialog
      final recoverBtn = find.byKey(const Key('duplicate_error_recover_button'));
      await tester.ensureVisible(recoverBtn);
      await tester.tap(recoverBtn);
      await tester.pumpAndSettle();

      expect(find.byType(LoginScreen), findsOneWidget);
      expect(find.byType(AlertDialog), findsOneWidget);
      final dialogField = tester.widget<TextFormField>(
        find.byKey(const Key('forgot_password_email_field')),
      );
      expect(dialogField.controller?.text, 'citizen@example.com');
    });

    testWidgets('LoginScreen opens Forgot Password dialog automatically when openForgotPasswordOnStart is true', (tester) async {
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: fakeAuthProvider),
            ChangeNotifierProvider<LanguageProvider>.value(value: languageProvider),
          ],
          child: const MaterialApp(
            home: LoginScreen(
              initialEmail: 'existing@example.com',
              openForgotPasswordOnStart: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      final dialogField = tester.widget<TextFormField>(
        find.byKey(const Key('forgot_password_email_field')),
      );
      expect(dialogField.controller?.text, 'existing@example.com');
    });
  });
}
