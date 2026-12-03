import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/services/device_id_service.dart';
import '../core/services/notification_service.dart';
import '../core/utils/phone_utils.dart';
import '../models/profile.dart';

typedef ResetPasswordFn = Future<void> Function(String email);
typedef ResolvePhoneSigninFn = Future<void> Function(String e164Phone);
typedef LinkGuestApplicationsFn = Future<int> Function();
typedef SendPhoneOtpFn = Future<void> Function(String e164Phone);
typedef VerifyPhoneOtpFn =
    Future<AuthResponse> Function({
      required String phone,
      required String token,
    });
typedef SignUpFn =
    Future<AuthResponse> Function({
      required String email,
      required String password,
      Map<String, dynamic>? data,
    });
typedef CheckSignupEligibilityFn =
    Future<SignupPrecheckResult> Function({
      required String email,
      String? phoneNumber,
    });

enum SignupPrecheckStatus {
  eligible,
  conflict,
  invalidPhone,
  rateLimited,
  networkError,
  unavailable,
}

class SignupPrecheckResult {
  final SignupPrecheckStatus status;
  final String? message;

  const SignupPrecheckResult({required this.status, this.message});
}

class AuthProvider extends ChangeNotifier {
  static const String duplicateRegistrationMessage =
      'Unable to complete registration with these details. If you already have an account, please sign in or recover access to your existing account.';
  static const String networkErrorMessage =
      'Unable to connect. Please check your internet connection.';
  static const String genericAuthErrorMessage =
      'Unable to complete authentication. Please try again.';

  final ResetPasswordFn? resetPasswordFn;
  final ResolvePhoneSigninFn? resolvePhoneSigninFn;
  final LinkGuestApplicationsFn? linkGuestApplicationsFn;
  final SendPhoneOtpFn? sendPhoneOtpFn;
  final VerifyPhoneOtpFn? verifyPhoneOtpFn;
  final SignUpFn? signUpFn;
  final CheckSignupEligibilityFn? checkSignupEligibilityFn;
  final Future<String> Function()? fetchProfileFn;
  final VoidCallback? syncNotificationTokenFn;

  AuthProvider({
    this.resetPasswordFn,
    this.resolvePhoneSigninFn,
    this.linkGuestApplicationsFn,
    this.sendPhoneOtpFn,
    this.verifyPhoneOtpFn,
    this.signUpFn,
    this.checkSignupEligibilityFn,
    this.fetchProfileFn,
    this.syncNotificationTokenFn,
  });

  Profile? _profile;
  bool _isLoading = false;
  String? _errorMessage;
  bool _hasDuplicateRegistrationError = false;
  StreamSubscription<AuthState>? _authSubscription;

  Profile? get profile => _profile;
  bool get isAuthenticated =>
      Supabase.instance.client.auth.currentUser != null && _profile != null;
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  bool get hasDuplicateRegistrationError => _hasDuplicateRegistrationError;
  String get userName => _profile?.fullName ?? 'Citizen User';
  String get userEmail => _profile?.email ?? currentUser?.email ?? '';
  String get userPhoneOrEmail =>
      _profile?.phoneNumber ?? _profile?.email ?? currentUser?.email ?? '';
  User? get currentUser => Supabase.instance.client.auth.currentUser;

  @override
  void notifyListeners() {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        super.notifyListeners();
      });
    } else {
      super.notifyListeners();
    }
  }

  void listenToAuthChanges() {
    _authSubscription = Supabase.instance.client.auth.onAuthStateChange.listen((
      data,
    ) {
      final event = data.event;
      if (event == AuthChangeEvent.signedOut) {
        _profile = null;
        notifyListeners();
      } else if (event == AuthChangeEvent.signedIn ||
          event == AuthChangeEvent.tokenRefreshed) {
        NotificationService.instance.syncTokenWithBackend();
      }
    });
  }

  /// Attempt to restore existing session on app startup.
  /// Returns: 'citizen' if valid citizen session, 'non_citizen' if non-citizen, 'none' if no session.
  Future<String> restoreSession() async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final session = Supabase.instance.client.auth.currentSession;
      if (session == null) {
        _isLoading = false;
        notifyListeners();
        return 'none';
      }

      // Fetch profile to validate role
      final result = await (fetchProfileFn ?? _fetchProfile)();
      if (result == 'citizen') {
        await _onCitizenAuthenticated();
      }
      _isLoading = false;
      notifyListeners();
      return result;
    } catch (e) {
      _isLoading = false;
      _errorMessage = 'Failed to restore session';
      notifyListeners();
      return 'none';
    }
  }

  /// Sign in with email and password
  Future<String> signInWithEmail(String email, String password) async {
    _isLoading = true;
    _errorMessage = null;
    _hasDuplicateRegistrationError = false;
    notifyListeners();

    try {
      await Supabase.instance.client.auth.signInWithPassword(
        email: email.trim(),
        password: password.trim(),
      );

      // Fetch and validate profile
      final result = await (fetchProfileFn ?? _fetchProfile)();
      _isLoading = false;

      if (result == 'citizen') {
        await _onCitizenAuthenticated();
      } else if (result == 'non_citizen') {
        _errorMessage =
            'Access denied. Only citizens may use this application.';
        await signOut(silent: true);
      }

      notifyListeners();
      return result;
    } on AuthException catch (e) {
      _isLoading = false;
      _errorMessage = _mapAuthError(e);
      notifyListeners();
      return 'error';
    } catch (e) {
      _isLoading = false;
      _errorMessage = networkErrorMessage;
      notifyListeners();
      return 'error';
    }
  }

  /// Register a new citizen user with email, password, full name, and optional phone
  /// Returns: 'citizen' if logged in immediately, 'confirmation_required' if email confirmation is required, 'error' on failure
  Future<String> registerCitizen({
    required String email,
    required String password,
    required String fullName,
    String? phoneNumber,
  }) async {
    _isLoading = true;
    _errorMessage = null;
    _hasDuplicateRegistrationError = false;
    notifyListeners();

    try {
      final trimmedEmail = email.trim();
      final data = <String, dynamic>{'full_name': fullName.trim()};

      String? normalizedPhone;
      if (phoneNumber != null && phoneNumber.trim().isNotEmpty) {
        final phoneValidation = PhoneUtils.validate(phoneNumber);
        if (!phoneValidation.isValid || phoneValidation.normalized == null) {
          _isLoading = false;
          _errorMessage =
              phoneValidation.reason ??
              'Please enter a valid 10-digit mobile number.';
          notifyListeners();
          return 'error';
        }
        normalizedPhone = phoneValidation.normalized!;
        data['phone_number'] = normalizedPhone;

        final precheck = await (checkSignupEligibilityFn ??
            _defaultCheckSignupEligibility)(
          email: trimmedEmail,
          phoneNumber: normalizedPhone,
        );

        if (precheck.status == SignupPrecheckStatus.conflict) {
          _isLoading = false;
          _hasDuplicateRegistrationError = true;
          _errorMessage = duplicateRegistrationMessage;
          notifyListeners();
          return 'error';
        }
        if (precheck.status == SignupPrecheckStatus.invalidPhone) {
          _isLoading = false;
          _errorMessage =
              precheck.message ?? 'Please enter a valid 10-digit mobile number.';
          notifyListeners();
          return 'error';
        }
        if (precheck.status == SignupPrecheckStatus.rateLimited) {
          _isLoading = false;
          _errorMessage =
              precheck.message ??
              'Too many attempts. Please wait a moment and try again.';
          notifyListeners();
          return 'error';
        }
        if (precheck.status == SignupPrecheckStatus.networkError) {
          _isLoading = false;
          _errorMessage = networkErrorMessage;
          notifyListeners();
          return 'error';
        }
      }

      final signUp =
          signUpFn ??
          ({
            required String email,
            required String password,
            Map<String, dynamic>? data,
          }) => Supabase.instance.client.auth.signUp(
            email: email,
            password: password,
            data: data,
          );

      final response = await signUp(
        email: trimmedEmail,
        password: password.trim(),
        data: data,
      );

      if (response.session != null) {
        // User is immediately authenticated
        final result = await (fetchProfileFn ?? _fetchProfile)();
        _isLoading = false;
        if (result == 'citizen') {
          await _onCitizenAuthenticated();
        }
        notifyListeners();
        return result == 'citizen' ? 'citizen' : 'error';
      } else if (response.user != null) {
        // User created, confirmation email sent
        _isLoading = false;
        notifyListeners();
        return 'confirmation_required';
      } else {
        _isLoading = false;
        _errorMessage =
            'Registration could not be completed. Please try again.';
        notifyListeners();
        return 'error';
      }
    } on AuthException catch (e) {
      _isLoading = false;
      _errorMessage = _mapAuthError(e);
      notifyListeners();
      return 'error';
    } catch (e) {
      _isLoading = false;
      _errorMessage = _isNetworkError(e)
          ? networkErrorMessage
          : 'Registration could not be completed. Please try again.';
      notifyListeners();
      return 'error';
    }
  }

  Future<SignupPrecheckResult> _defaultCheckSignupEligibility({
    required String email,
    String? phoneNumber,
  }) async {
    try {
      final deviceId = await DeviceIdService.getDeviceId();
      final response = await Supabase.instance.client.functions.invoke(
        'validate-signup',
        body: {
          'email': email,
          'phone_number': ?phoneNumber,
        },
        headers: {'x-device-id': deviceId},
      );

      final data = response.data;
      if (data is Map<String, dynamic>) {
        final eligible = data['eligible'];
        final code = (data['code'] ?? '').toString();
        final message = data['message']?.toString();

        if (eligible == true) {
          return const SignupPrecheckResult(
            status: SignupPrecheckStatus.eligible,
          );
        }
        if (code == 'REGISTRATION_CONFLICT') {
          return const SignupPrecheckResult(
            status: SignupPrecheckStatus.conflict,
          );
        }
        if (code == 'INVALID_PHONE') {
          return SignupPrecheckResult(
            status: SignupPrecheckStatus.invalidPhone,
            message: message,
          );
        }
        if (code == 'RATE_LIMITED') {
          return SignupPrecheckResult(
            status: SignupPrecheckStatus.rateLimited,
            message: message,
          );
        }
      }

      return const SignupPrecheckResult(
        status: SignupPrecheckStatus.unavailable,
      );
    } on FunctionException catch (e) {
      if (e.status == 429) {
        return const SignupPrecheckResult(
          status: SignupPrecheckStatus.rateLimited,
          message: 'Too many attempts. Please wait a moment and try again.',
        );
      }
      if (e.status == 400) {
        final details = e.details;
        final msg = details is Map ? details['message']?.toString() : null;
        return SignupPrecheckResult(
          status: SignupPrecheckStatus.invalidPhone,
          message: msg,
        );
      }
      return const SignupPrecheckResult(
        status: SignupPrecheckStatus.unavailable,
      );
    } catch (e) {
      if (_isNetworkError(e)) {
        return const SignupPrecheckResult(
          status: SignupPrecheckStatus.networkError,
        );
      }
      return const SignupPrecheckResult(
        status: SignupPrecheckStatus.unavailable,
      );
    }
  }

  String? _validateIndianE164(String phone) {
    final validation = PhoneUtils.validate(phone);
    if (!validation.isValid || validation.normalized == null) {
      _errorMessage =
          validation.reason ?? 'Please enter a valid 10-digit mobile number.';
      notifyListeners();
      return null;
    }
    return '+91${validation.normalized!}';
  }

  Future<void> _defaultResolvePhoneSignin(String e164Phone) async {
    await Supabase.instance.client.functions.invoke(
      'resolve-phone-signin',
      body: {'phone': e164Phone},
    );
  }

  Future<int> _defaultLinkGuestApplications() async {
    final res = await Supabase.instance.client.rpc(
      'link_my_guest_applications',
    );
    if (res is int) return res;
    return int.tryParse(res?.toString() ?? '') ?? 0;
  }

  Future<void> _onCitizenAuthenticated() async {
    await _linkGuestApplicationsSafely();
    (syncNotificationTokenFn ??
        NotificationService.instance.syncTokenWithBackend)();
  }

  Future<void> _linkGuestApplicationsSafely() async {
    try {
      await (linkGuestApplicationsFn ?? _defaultLinkGuestApplications)();
    } catch (_) {
      // Best-effort post-login linking; do not block sign-in on transient RPC errors.
    }
  }

  /// Send an SMS OTP to a valid Indian (+91) mobile number via Supabase Phone Auth.
  Future<bool> sendPhoneOtp(String phone) async {
    final e164Phone = _validateIndianE164(phone);
    if (e164Phone == null) return false;

    _isLoading = true;
    _errorMessage = null;
    _hasDuplicateRegistrationError = false;
    notifyListeners();

    try {
      try {
        await (resolvePhoneSigninFn ?? _defaultResolvePhoneSignin)(e164Phone);
      } catch (_) {
        // Fail-open so transient Edge Function unavailability does not block OTP dispatch.
      }
      final sendOtp =
          sendPhoneOtpFn ??
          (targetPhone) =>
              Supabase.instance.client.auth.signInWithOtp(phone: targetPhone);
      await sendOtp(e164Phone);
      _isLoading = false;
      notifyListeners();
      return true;
    } on AuthException catch (e) {
      _isLoading = false;
      _errorMessage = _mapAuthError(e);
      notifyListeners();
      return false;
    } catch (e) {
      _isLoading = false;
      _errorMessage = _isNetworkError(e)
          ? networkErrorMessage
          : genericAuthErrorMessage;
      notifyListeners();
      return false;
    }
  }

  /// Verify an SMS OTP for an Indian (+91) mobile number and load the citizen profile.
  /// Returns `'citizen'`, `'non_citizen'`, or `'error'`.
  Future<String> verifyPhoneOtp(String phone, String otp) async {
    final e164Phone = _validateIndianE164(phone);
    if (e164Phone == null) return 'error';

    final cleanOtp = otp.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(cleanOtp)) {
      _errorMessage = 'Please enter a valid 6-digit OTP.';
      notifyListeners();
      return 'error';
    }

    _isLoading = true;
    _errorMessage = null;
    _hasDuplicateRegistrationError = false;
    notifyListeners();

    try {
      final verifyOtp =
          verifyPhoneOtpFn ??
          ({required String phone, required String token}) =>
              Supabase.instance.client.auth.verifyOTP(
                phone: phone,
                token: token,
                type: OtpType.sms,
              );
      await verifyOtp(phone: e164Phone, token: cleanOtp);

      final result = await (fetchProfileFn ?? _fetchProfile)();
      _isLoading = false;

      if (result == 'citizen') {
        await _onCitizenAuthenticated();
      } else {
        final failureMessage = result == 'non_citizen'
            ? 'Access denied. Only citizens may use this application.'
            : (_errorMessage ?? genericAuthErrorMessage);
        await signOut(silent: true);
        _errorMessage = failureMessage;
      }

      notifyListeners();
      return result;
    } on AuthException catch (e) {
      _isLoading = false;
      _errorMessage = _mapAuthError(e);
      notifyListeners();
      return 'error';
    } catch (e) {
      _isLoading = false;
      _errorMessage = _isNetworkError(e)
          ? networkErrorMessage
          : genericAuthErrorMessage;
      notifyListeners();
      return 'error';
    }
  }

  /// Send a password-reset email via Supabase Auth.
  Future<bool> sendPasswordResetEmail(String email) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final resetPassword =
          resetPasswordFn ??
          (targetEmail) =>
              Supabase.instance.client.auth.resetPasswordForEmail(targetEmail);
      await resetPassword(email.trim());
      _isLoading = false;
      notifyListeners();
      return true;
    } on AuthException catch (e) {
      _isLoading = false;
      _errorMessage = _mapAuthError(e);
      notifyListeners();
      return false;
    } catch (e) {
      _isLoading = false;
      _errorMessage =
          'Unable to connect. Please check your internet connection.';
      notifyListeners();
      return false;
    }
  }

  /// Fetch profile from DB using get_my_profile() RPC
  Future<String> _fetchProfile() async {
    try {
      final response = await Supabase.instance.client.rpc('get_my_profile');

      if (response == null) {
        _profile = null;
        return 'none';
      }

      final profile = Profile.fromJson(response as Map<String, dynamic>);

      if (!profile.isCitizen) {
        _profile = null;
        return 'non_citizen';
      }

      if (!profile.isActive) {
        _profile = null;
        _errorMessage = 'Your account has been suspended. Please contact SLSA.';
        return 'error';
      }

      _profile = profile;
      return 'citizen';
    } catch (e) {
      // If RPC fails, try direct table query
      try {
        final userId = Supabase.instance.client.auth.currentUser?.id;
        if (userId == null) return 'none';

        final response = await Supabase.instance.client
            .from('profiles')
            .select()
            .eq('id', userId)
            .maybeSingle();

        if (response == null) return 'none';

        final profile = Profile.fromJson(response);
        if (!profile.isCitizen) return 'non_citizen';
        if (!profile.isActive) {
          _errorMessage =
              'Your account has been suspended. Please contact SLSA.';
          return 'error';
        }

        _profile = profile;
        return 'citizen';
      } catch (_) {
        return 'error';
      }
    }
  }

  /// Sign out / logout
  Future<void> signOut({bool silent = false}) async {
    try {
      await Supabase.instance.client.auth.signOut();
    } catch (_) {
      // Ignore sign out errors
    }
    _profile = null;
    _errorMessage = null;
    if (!silent) {
      notifyListeners();
    }
  }

  Future<void> logout() => signOut();

  /// Update profile fields
  Future<bool> updateProfile({
    String? fullName,
    String? phoneNumber,
    String? email,
    String? dob,
    String? gender,
    String? villageOrTown,
    String? districtId,
  }) async {
    final userId = currentUser?.id;
    if (userId == null) return false;

    try {
      final updates = <String, dynamic>{};
      if (fullName != null) updates['full_name'] = fullName.trim();
      if (phoneNumber != null) {
        final normalized = PhoneUtils.normalize(phoneNumber);
        updates['phone_number'] = normalized.isEmpty ? null : normalized;
      }
      if (email != null) updates['email'] = email.trim();
      if (dob != null) updates['dob'] = dob.trim();
      if (gender != null) updates['gender'] = gender.trim();
      if (villageOrTown != null) {
        updates['village_or_town'] = villageOrTown.trim();
      }
      if (districtId != null) updates['district_id'] = districtId;
      updates['updated_at'] = DateTime.now().toIso8601String();

      if (updates.isEmpty) return true;

      await Supabase.instance.client
          .from('profiles')
          .update(updates)
          .eq('id', userId);

      // Refresh profile
      await _fetchProfile();
      notifyListeners();
      return true;
    } catch (e) {
      _errorMessage = 'Failed to update profile. Please try again.';
      notifyListeners();
      return false;
    }
  }

  bool _isNetworkError(Object error) {
    if (error is TimeoutException) return true;
    final raw = '${error.runtimeType} $error'.toLowerCase();
    return raw.contains('socketexception') ||
        raw.contains('clientexception') ||
        raw.contains('failed host lookup') ||
        raw.contains('connection refused') ||
        raw.contains('connection reset') ||
        raw.contains('connection closed') ||
        raw.contains('network is unreachable') ||
        raw.contains('handshakeexception') ||
        raw.contains('xmlhttprequest') ||
        raw.contains('timed out');
  }

  String _mapAuthError(AuthException e) {
    final msg = e.message.toLowerCase();
    final code = (e.code ?? '').toLowerCase();

    if (_isNetworkError(e) ||
        msg.contains('network') ||
        msg.contains('connection')) {
      return networkErrorMessage;
    }

    if (code == 'unexpected_failure' ||
        msg.contains('database error saving new user') ||
        msg.contains('profiles_phone_number_key') ||
        msg.contains('23505') ||
        msg.contains('duplicate key') ||
        msg.contains('phone number is already associated') ||
        msg.contains('already registered') ||
        msg.contains('user already exists') ||
        msg.contains('email already in use')) {
      _hasDuplicateRegistrationError = true;
      return duplicateRegistrationMessage;
    }

    if (msg.contains('invalid login credentials') ||
        msg.contains('invalid_credentials')) {
      return 'Invalid email or password. Please try again.';
    }
    if (msg.contains('token has expired') ||
        msg.contains('otp_expired') ||
        (msg.contains('otp') && msg.contains('invalid'))) {
      return 'Invalid or expired OTP. Please request a new code and try again.';
    }
    if (msg.contains('email not confirmed')) {
      return 'Please confirm your email address first.';
    }
    if (msg.contains('password') &&
        (msg.contains('least 6') ||
            msg.contains('weak') ||
            msg.contains('short'))) {
      return 'Password should be at least 6 characters long.';
    }
    if (msg.contains('invalid email') ||
        msg.contains('unable to validate email')) {
      return 'Please enter a valid email address.';
    }
    if (msg.contains('too many requests') ||
        msg.contains('rate_limit') ||
        msg.contains('rate limit')) {
      return 'Too many attempts. Please wait a moment and try again.';
    }
    if (msg.contains('{') ||
        msg.contains('sqlstate') ||
        msg.contains('postgres') ||
        msg.contains('database error') ||
        msg.contains('select ') ||
        msg.contains('insert ') ||
        msg.contains('exception')) {
      return genericAuthErrorMessage;
    }
    return 'Authentication error: ${e.message}';
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    super.dispose();
  }
}
