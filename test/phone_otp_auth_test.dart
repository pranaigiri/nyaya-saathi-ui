import 'package:flutter_test/flutter_test.dart';
import 'package:nyaya_saathi/core/utils/phone_utils.dart';
import 'package:nyaya_saathi/providers/auth_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PhoneUtils.toE164', () {
    test('normalizes valid 10-digit Indian mobile number to +91 E.164', () {
      expect(PhoneUtils.toE164('9876501234'), '+919876501234');
      expect(PhoneUtils.toE164('+91 98765-01234'), '+919876501234');
      expect(PhoneUtils.toE164('919876501234'), '+919876501234');
    });

    test('returns null for invalid Indian mobile numbers', () {
      expect(PhoneUtils.toE164(''), isNull);
      expect(PhoneUtils.toE164('1234567890'), isNull);
      expect(PhoneUtils.toE164('5876543210'), isNull);
      expect(PhoneUtils.toE164('9999999999'), isNull);
      expect(PhoneUtils.toE164('98765'), isNull);
    });
  });

  group('AuthProvider.sendPhoneOtp', () {
    test('normalizes to +91 E.164 and returns true when OTP dispatch succeeds', () async {
      String? capturedPhone;
      final authProvider = AuthProvider(
        sendPhoneOtpFn: (e164Phone) async {
          capturedPhone = e164Phone;
        },
      );

      final result = await authProvider.sendPhoneOtp('98765 01234');

      expect(result, isTrue);
      expect(capturedPhone, '+919876501234');
      expect(authProvider.isLoading, isFalse);
      expect(authProvider.errorMessage, isNull);
    });

    test('returns false with validation error and does not call Supabase for invalid phone', () async {
      var called = false;
      final authProvider = AuthProvider(
        sendPhoneOtpFn: (_) async {
          called = true;
        },
      );

      final result = await authProvider.sendPhoneOtp('5123456789');

      expect(result, isFalse);
      expect(called, isFalse);
      expect(authProvider.errorMessage, 'Mobile number must start with 6, 7, 8, or 9');
    });

    test('maps AuthException rate limit and network errors cleanly', () async {
      final rateLimitedProvider = AuthProvider(
        sendPhoneOtpFn: (_) async {
          throw const AuthException('SMS rate limit exceeded');
        },
      );
      expect(await rateLimitedProvider.sendPhoneOtp('9876501234'), isFalse);
      expect(
        rateLimitedProvider.errorMessage,
        'Too many attempts. Please wait a moment and try again.',
      );

      final networkErrorProvider = AuthProvider(
        sendPhoneOtpFn: (_) async {
          throw Exception('SocketException: Failed host lookup');
        },
      );
      expect(await networkErrorProvider.sendPhoneOtp('9876501234'), isFalse);
      expect(networkErrorProvider.errorMessage, AuthProvider.networkErrorMessage);
    });
  });

  group('AuthProvider.verifyPhoneOtp', () {
    test('rejects invalid phone or non-6-digit OTP without calling Supabase', () async {
      var called = false;
      final authProvider = AuthProvider(
        verifyPhoneOtpFn: ({required phone, required token}) async {
          called = true;
          return AuthResponse();
        },
      );

      expect(await authProvider.verifyPhoneOtp('12345', '123456'), 'error');
      expect(called, isFalse);
      expect(authProvider.errorMessage, isNotNull);

      expect(await authProvider.verifyPhoneOtp('9876501234', '12345'), 'error');
      expect(called, isFalse);
      expect(authProvider.errorMessage, 'Please enter a valid 6-digit OTP.');
    });

    test('verifies E.164 phone + 6-digit OTP, fetches citizen profile, and syncs notification token', () async {
      String? capturedPhone;
      String? capturedToken;
      var syncedToken = false;

      final authProvider = AuthProvider(
        verifyPhoneOtpFn: ({required phone, required token}) async {
          capturedPhone = phone;
          capturedToken = token;
          return AuthResponse();
        },
        fetchProfileFn: () async => 'citizen',
        syncNotificationTokenFn: () {
          syncedToken = true;
        },
      );

      final result = await authProvider.verifyPhoneOtp('9876501234', ' 654321 ');

      expect(result, 'citizen');
      expect(capturedPhone, '+919876501234');
      expect(capturedToken, '654321');
      expect(syncedToken, isTrue);
      expect(authProvider.isLoading, isFalse);
      expect(authProvider.errorMessage, isNull);
    });

    test('maps expired/invalid OTP AuthException and network errors cleanly', () async {
      final expiredOtpProvider = AuthProvider(
        verifyPhoneOtpFn: ({required phone, required token}) async {
          throw const AuthException('Token has expired or is invalid');
        },
      );

      expect(await expiredOtpProvider.verifyPhoneOtp('9876501234', '123456'), 'error');
      expect(
        expiredOtpProvider.errorMessage,
        'Invalid or expired OTP. Please request a new code and try again.',
      );

      final networkProvider = AuthProvider(
        verifyPhoneOtpFn: ({required phone, required token}) async {
          throw Exception('SocketException');
        },
      );

      expect(await networkProvider.verifyPhoneOtp('9876501234', '123456'), 'error');
      expect(networkProvider.errorMessage, AuthProvider.networkErrorMessage);
    });

    test('sets errorMessage when profile lookup returns none or non_citizen', () async {
      final missingProfileProvider = AuthProvider(
        verifyPhoneOtpFn: ({required phone, required token}) async => AuthResponse(),
        fetchProfileFn: () async => 'none',
      );
      expect(await missingProfileProvider.verifyPhoneOtp('9876501234', '123456'), 'none');
      expect(missingProfileProvider.errorMessage, AuthProvider.genericAuthErrorMessage);

      final nonCitizenProvider = AuthProvider(
        verifyPhoneOtpFn: ({required phone, required token}) async => AuthResponse(),
        fetchProfileFn: () async => 'non_citizen',
      );
      expect(await nonCitizenProvider.verifyPhoneOtp('9876501234', '123456'), 'non_citizen');
      expect(
        nonCitizenProvider.errorMessage,
        'Access denied. Only citizens may use this application.',
      );
    });
  });

  group('Ticket 04: existing-account phone resolution and guest linking', () {
    test('sendPhoneOtp resolves existing phone before dispatching OTP and fails open if resolution throws', () async {
      final events = <String>[];

      final resolvingProvider = AuthProvider(
        resolvePhoneSigninFn: (e164Phone) async {
          events.add('resolve:$e164Phone');
        },
        sendPhoneOtpFn: (e164Phone) async {
          events.add('send:$e164Phone');
        },
      );

      expect(await resolvingProvider.sendPhoneOtp('9876501234'), isTrue);
      expect(events, ['resolve:+919876501234', 'send:+919876501234']);

      final failOpenEvents = <String>[];
      final failOpenProvider = AuthProvider(
        resolvePhoneSigninFn: (e164Phone) async {
          failOpenEvents.add('resolve_failed');
          throw Exception('Edge function temporarily unavailable');
        },
        sendPhoneOtpFn: (e164Phone) async {
          failOpenEvents.add('send:$e164Phone');
        },
      );

      expect(await failOpenProvider.sendPhoneOtp('9876501234'), isTrue);
      expect(failOpenEvents, ['resolve_failed', 'send:+919876501234']);
    });

    test('verifyPhoneOtp links matching guest applications after active citizen profile is verified', () async {
      final events = <String>[];

      final authProvider = AuthProvider(
        verifyPhoneOtpFn: ({required phone, required token}) async {
          events.add('verify:$phone:$token');
          return AuthResponse();
        },
        fetchProfileFn: () async {
          events.add('fetchProfile');
          return 'citizen';
        },
        linkGuestApplicationsFn: () async {
          events.add('linkGuests');
          return 2;
        },
        syncNotificationTokenFn: () {
          events.add('syncToken');
        },
      );

      final result = await authProvider.verifyPhoneOtp('9876501234', '123456');

      expect(result, 'citizen');
      expect(authProvider.hasDuplicateRegistrationError, isFalse);
      expect(authProvider.errorMessage, isNull);
      expect(events, [
        'verify:+919876501234:123456',
        'fetchProfile',
        'linkGuests',
        'syncToken',
      ]);
    });

    test('verifyPhoneOtp does not link guest applications when profile is non_citizen or missing', () async {
      var linked = false;

      final nonCitizenProvider = AuthProvider(
        verifyPhoneOtpFn: ({required phone, required token}) async => AuthResponse(),
        fetchProfileFn: () async => 'non_citizen',
        linkGuestApplicationsFn: () async {
          linked = true;
          return 0;
        },
      );

      expect(await nonCitizenProvider.verifyPhoneOtp('9876501234', '123456'), 'non_citizen');
      expect(linked, isFalse);
    });

    test('verifyPhoneOtp succeeds even if linkGuestApplicationsFn throws transiently', () async {
      var syncedToken = false;

      final authProvider = AuthProvider(
        verifyPhoneOtpFn: ({required phone, required token}) async => AuthResponse(),
        fetchProfileFn: () async => 'citizen',
        linkGuestApplicationsFn: () async {
          throw Exception('Transient RPC error');
        },
        syncNotificationTokenFn: () {
          syncedToken = true;
        },
      );

      final result = await authProvider.verifyPhoneOtp('9876501234', '123456');

      expect(result, 'citizen');
      expect(syncedToken, isTrue);
      expect(authProvider.errorMessage, isNull);
    });
  });
}
