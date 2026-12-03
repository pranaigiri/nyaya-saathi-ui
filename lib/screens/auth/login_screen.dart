import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/utils/phone_utils.dart';
import '../../providers/auth_provider.dart';
import '../citizen/citizen_dashboard_shell.dart';
import 'register_screen.dart';
import '../../widgets/bottom_padding.dart';
import '../../core/utils/haptics.dart';
import '../../core/localization/app_localizations.dart';
import '../../widgets/language_switcher_button.dart';

class LoginScreen extends StatefulWidget {
  final String? initialEmail;
  final bool openForgotPasswordOnStart;
  final WidgetBuilder? authenticatedHomeBuilder;

  const LoginScreen({
    super.key,
    this.initialEmail,
    this.openForgotPasswordOnStart = false,
    this.authenticatedHomeBuilder,
  });

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _phoneController = TextEditingController();
  final _otpController = TextEditingController();
  bool _obscurePassword = true;
  bool _isLoading = false;
  bool _usePhoneOtp = false;
  bool _otpSent = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialEmail != null && widget.initialEmail!.trim().isNotEmpty) {
      _emailController.text = widget.initialEmail!.trim();
    }
    if (widget.openForgotPasswordOnStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _showForgotPasswordDialog();
        }
      });
    }
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _phoneController.dispose();
    _otpController.dispose();
    super.dispose();
  }

  void _showSnackBar(String message, {Color? backgroundColor}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), backgroundColor: backgroundColor),
      );
  }

  void _handleAuthResult(
    String result,
    AuthProvider authProvider,
    String fallbackError,
  ) {
    if (result == 'citizen') {
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(
          builder:
              widget.authenticatedHomeBuilder ??
              (_) => const CitizenDashboardShell(),
        ),
        (route) => false,
      );
    } else {
      _showSnackBar(
        authProvider.errorMessage ?? fallbackError,
        backgroundColor: AppColors.dangerRed,
      );
    }
  }

  Future<void> _handleLogin() async {
    final email = _emailController.text.trim();
    final password = _passwordController.text.trim();

    if (email.isEmpty || password.isEmpty) {
      _showSnackBar(context.tr("enter_both_email_password"));
      return;
    }

    setState(() => _isLoading = true);
    final authProvider = Provider.of<AuthProvider>(context, listen: false);

    final result = await authProvider.signInWithEmail(email, password);

    if (!mounted) return;
    setState(() => _isLoading = false);

    _handleAuthResult(result, authProvider, 'Login failed. Please try again.');
  }

  Future<void> _handleSendOtp() async {
    final phone = _phoneController.text.trim();
    final validation = PhoneUtils.validate(phone);
    if (!validation.isValid) {
      _showSnackBar(
        validation.reason ?? context.tr("error_invalid_input"),
        backgroundColor: AppColors.dangerRed,
      );
      return;
    }

    setState(() => _isLoading = true);
    final authProvider = Provider.of<AuthProvider>(context, listen: false);
    final ok = await authProvider.sendPhoneOtp(phone);
    if (!mounted) return;
    setState(() {
      _isLoading = false;
      if (ok) _otpSent = true;
    });

    if (ok) {
      final formatted = PhoneUtils.formatForDisplay(phone);
      _showSnackBar(
        context.tr("otp_sent_to", args: {'phone': formatted}),
        backgroundColor: AppColors.successGreen,
      );
    } else {
      _showSnackBar(
        authProvider.errorMessage ?? 'Failed to send OTP. Please try again.',
        backgroundColor: AppColors.dangerRed,
      );
    }
  }

  Future<void> _handleVerifyOtp() async {
    final phone = _phoneController.text.trim();
    final otp = _otpController.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(otp)) {
      _showSnackBar(
        context.tr(
          "enter_valid_otp",
          fallback: 'Please enter a valid 6-digit OTP.',
        ),
        backgroundColor: AppColors.dangerRed,
      );
      return;
    }

    setState(() => _isLoading = true);
    final authProvider = Provider.of<AuthProvider>(context, listen: false);
    final result = await authProvider.verifyPhoneOtp(phone, otp);
    if (!mounted) return;
    setState(() => _isLoading = false);

    _handleAuthResult(
      result,
      authProvider,
      'Verification failed. Please try again.',
    );
  }

  Widget _buildPrimaryActionButton({
    Key? key,
    required String label,
    required VoidCallback onPressed,
  }) {
    return SizedBox(
      width: double.infinity,
      height: 50,
      child: ElevatedButton(
        key: key,
        onPressed: _isLoading
            ? null
            : () {
                Haptics.medium();
                onPressed();
              },
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.primaryBlue,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          elevation: 2,
        ),
        child: _isLoading
            ? const SizedBox(
                height: 20,
                width: 20,
                child: CircularProgressIndicator(
                  color: Colors.white,
                  strokeWidth: 2,
                ),
              )
            : Text(
                label,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
      ),
    );
  }

  Future<void> _showForgotPasswordDialog() {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          _ForgotPasswordDialog(initialEmail: _emailController.text.trim()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr("citizen_sign_in")),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.pop(context),
        ),
        actions: const [LanguageSwitcherButton(), SizedBox(width: 8)],
      ),
      body: SingleChildScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(
          24,
          24,
          24,
          BottomPadding.of(context, minimum: 24),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 10),
            Center(
              child: Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.primaryBlue.withValues(alpha: 0.2),
                      blurRadius: 16,
                      spreadRadius: 2,
                    ),
                  ],
                ),
                child: ClipOval(
                  child: Image.asset(
                    'assets/images/app_logo.png',
                    width: 80,
                    height: 80,
                    fit: BoxFit.cover,
                    cacheWidth: 240,
                    errorBuilder: (context, error, stackTrace) => const Icon(
                      Icons.lock_outline_rounded,
                      color: AppColors.primaryBlue,
                      size: 40,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 20),
            Center(
              child: Text(
                context.tr("welcome_to_nyaya_saathi"),
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Center(
              child: Text(
                context.tr("sign_in_sub"),
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.textSecondaryLight,
                ),
              ),
            ),
            const SizedBox(height: 28),

            if (!_usePhoneOtp) ...[
              TextField(
                controller: _emailController,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: context.tr("email_address_required"),
                  hintText: context.tr("email_hint"),
                  prefixIcon: const Icon(Icons.email_outlined),
                ),
              ),
              const SizedBox(height: 16),

              TextField(
                controller: _passwordController,
                obscureText: _obscurePassword,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _handleLogin(),
                decoration: InputDecoration(
                  labelText: context.tr("password_required"),
                  hintText: context.tr("password_hint"),
                  prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscurePassword ? Icons.visibility_off : Icons.visibility,
                    ),
                    onPressed: () =>
                        setState(() => _obscurePassword = !_obscurePassword),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  key: const Key('forgot_password_button'),
                  onPressed: _isLoading ? null : _showForgotPasswordDialog,
                  child: Text(
                    context.tr("forgot_password"),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.primaryBlue,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),

              _buildPrimaryActionButton(
                label: context.tr("sign_in"),
                onPressed: _handleLogin,
              ),

              const SizedBox(height: 18),
              Row(
                children: [
                  const Expanded(child: Divider()),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Text(
                      context.tr("or"),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: isDark
                            ? AppColors.textSecondaryDark
                            : AppColors.textSecondaryLight,
                      ),
                    ),
                  ),
                  const Expanded(child: Divider()),
                ],
              ),
              const SizedBox(height: 18),

              SizedBox(
                width: double.infinity,
                height: 48,
                child: OutlinedButton.icon(
                  key: const Key('switch_to_phone_otp_button'),
                  onPressed: _isLoading
                      ? null
                      : () => setState(() {
                            _usePhoneOtp = true;
                            _otpSent = false;
                            _otpController.clear();
                          }),
                  icon: const Icon(Icons.sms_outlined),
                  label: Text(context.tr("sign_in_with_phone_otp")),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.primaryBlue,
                    side: const BorderSide(color: AppColors.primaryBlue),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ] else ...[
              TextField(
                key: const Key('phone_otp_number_field'),
                controller: _phoneController,
                enabled: !_otpSent && !_isLoading,
                keyboardType: TextInputType.phone,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(10),
                ],
                textInputAction: _otpSent ? TextInputAction.next : TextInputAction.done,
                onSubmitted: (_) {
                  if (!_otpSent) _handleSendOtp();
                },
                decoration: InputDecoration(
                  labelText: context.tr("mobile_number_india"),
                  hintText: context.tr("phone_hint"),
                  prefixIcon: const Icon(Icons.phone_android_outlined),
                  prefixText: '+91 ',
                  suffixIcon: _otpSent
                      ? TextButton(
                          key: const Key('change_phone_number_button'),
                          onPressed: _isLoading
                              ? null
                              : () => setState(() {
                                    _otpSent = false;
                                    _otpController.clear();
                                  }),
                          child: Text(context.tr("change_number")),
                        )
                      : null,
                ),
              ),
              const SizedBox(height: 16),

              if (_otpSent) ...[
                TextField(
                  key: const Key('phone_otp_code_field'),
                  controller: _otpController,
                  enabled: !_isLoading,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(6),
                  ],
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _handleVerifyOtp(),
                  decoration: InputDecoration(
                    labelText: context.tr("enter_6_digit_otp"),
                    hintText: context.tr("otp_hint"),
                    prefixIcon: const Icon(Icons.pin_outlined),
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    key: const Key('resend_otp_button'),
                    onPressed: _isLoading ? null : _handleSendOtp,
                    child: Text(
                      context.tr("resend_otp"),
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.primaryBlue,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                _buildPrimaryActionButton(
                  key: const Key('verify_otp_button'),
                  label: context.tr("verify_and_sign_in"),
                  onPressed: _handleVerifyOtp,
                ),
              ] else ...[
                _buildPrimaryActionButton(
                  key: const Key('send_otp_button'),
                  label: context.tr("send_otp"),
                  onPressed: _handleSendOtp,
                ),
              ],

              const SizedBox(height: 12),
              Center(
                child: TextButton(
                  key: const Key('switch_to_email_login_button'),
                  onPressed: _isLoading
                      ? null
                      : () => setState(() {
                            _usePhoneOtp = false;
                            _otpSent = false;
                            _otpController.clear();
                          }),
                  child: Text(
                    context.tr("sign_in_with_email_instead"),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.primaryBlue,
                    ),
                  ),
                ),
              ),
            ],

            const SizedBox(height: 24),

            // Register Account Navigation Link
            Center(
              child: Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    context.tr("dont_have_account"),
                    style: TextStyle(
                      fontSize: 14,
                      color: isDark
                          ? AppColors.textSecondaryDark
                          : AppColors.textSecondaryLight,
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      Navigator.pushReplacement(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const RegisterScreen(),
                        ),
                      );
                    },
                    child: Text(
                      context.tr("register_as_citizen"),
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: AppColors.primaryBlue,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),
            Center(
              child: Text(
                context.tr("slsa_full_title"),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondaryLight,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ForgotPasswordDialog extends StatefulWidget {
  final String initialEmail;

  const _ForgotPasswordDialog({required this.initialEmail});

  @override
  State<_ForgotPasswordDialog> createState() => _ForgotPasswordDialogState();
}

class _ForgotPasswordDialogState extends State<_ForgotPasswordDialog> {
  static final _emailRegex = RegExp(r'^[\w.+-]+@([\w-]+\.)+[a-zA-Z]{2,}$');

  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _emailController;
  bool _isSending = false;
  bool _isSent = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _emailController = TextEditingController(text: widget.initialEmail);
  }

  @override
  void dispose() {
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }

    setState(() {
      _isSending = true;
      _errorText = null;
    });

    final authProvider = Provider.of<AuthProvider>(context, listen: false);
    final success = await authProvider.sendPasswordResetEmail(
      _emailController.text.trim(),
    );

    if (!mounted) return;
    setState(() {
      _isSending = false;
      if (success) {
        _isSent = true;
      } else {
        _errorText =
            authProvider.errorMessage ??
            context.tr("forgot_password_error_fallback");
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_isSent) {
      return AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(
              Icons.mark_email_read_rounded,
              color: AppColors.successGreen,
              size: 28,
            ),
            const SizedBox(width: 10),
            Expanded(child: Text(context.tr("forgot_password_sent_title"))),
          ],
        ),
        content: Text(
          context.tr("forgot_password_sent_body"),
          style: const TextStyle(fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr("close")),
          ),
        ],
      );
    }

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text(context.tr("forgot_password_title")),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.tr("forgot_password_subtitle"),
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 16),
            TextFormField(
              key: const Key('forgot_password_email_field'),
              controller: _emailController,
              enabled: !_isSending,
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => _isSending ? null : _submit(),
              decoration: InputDecoration(
                labelText: context.tr("email_address_required"),
                hintText: context.tr("email_hint"),
                prefixIcon: const Icon(Icons.email_outlined),
              ),
              validator: (value) {
                final trimmed = value?.trim() ?? '';
                if (trimmed.isEmpty) {
                  return context.tr("please_enter_email");
                }
                if (!_emailRegex.hasMatch(trimmed)) {
                  return context.tr("please_enter_valid_email");
                }
                return null;
              },
            ),
            if (_errorText != null) ...[
              const SizedBox(height: 12),
              Text(
                _errorText!,
                style: const TextStyle(
                  color: AppColors.dangerRed,
                  fontSize: 13,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('forgot_password_cancel_button'),
          onPressed: _isSending ? null : () => Navigator.pop(context),
          child: Text(context.tr("cancel")),
        ),
        ElevatedButton(
          key: const Key('forgot_password_submit_button'),
          onPressed: _isSending ? null : _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primaryBlue,
            foregroundColor: Colors.white,
          ),
          child: _isSending
              ? const SizedBox(
                  height: 18,
                  width: 18,
                  child: CircularProgressIndicator(
                    color: Colors.white,
                    strokeWidth: 2,
                  ),
                )
              : Text(context.tr("send_reset_link")),
        ),
      ],
    );
  }
}
