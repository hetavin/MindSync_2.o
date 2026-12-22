import 'package:flutter/material.dart';
import '../widgets/app_toast.dart';
import 'package:flutter/services.dart';
import '../state/mind_sync_store.dart';
import '../theme/mindsync_theme.dart';
import '../widgets/mindsync_widgets.dart';

class AuthFlowNavigator extends StatefulWidget {
  const AuthFlowNavigator({super.key, required this.store});

  final MindSyncStore store;

  @override
  State<AuthFlowNavigator> createState() => _AuthFlowNavigatorState();
}

class _AuthFlowNavigatorState extends State<AuthFlowNavigator> {
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _deviceNameCtrl = TextEditingController();
  final _passwordConfirmCtrl = TextEditingController();
  final _recoveryInputCtrl = TextEditingController();
  final _resetCodeCtrl = TextEditingController();
  final _newPasswordCtrl = TextEditingController();
  final _newPasswordRepeatCtrl = TextEditingController();
  final List<TextEditingController> _otpCtrls =
      List.generate(6, (_) => TextEditingController());
  final List<FocusNode> _otpFocusNodes =
      List.generate(6, (_) => FocusNode());
  bool _savedRecovery = false;
  bool _isSignUpPath = false;
  /// True while a sign-up, sign-in or code check is waiting for the server.
  bool _busy = false;
  /// Sign-in with a recovery code instead of the 6-digit app code.
  bool _useRecoveryCode = false;

  static final RegExp _emailPattern = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');
  static final RegExp _sixDigitsPattern = RegExp(r'^\d{6}$');

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _deviceNameCtrl.dispose();
    _passwordConfirmCtrl.dispose();
    _recoveryInputCtrl.dispose();
    _resetCodeCtrl.dispose();
    _newPasswordCtrl.dispose();
    _newPasswordRepeatCtrl.dispose();
    for (final c in _otpCtrls) {
      c.dispose();
    }
    for (final f in _otpFocusNodes) {
      f.dispose();
    }
    super.dispose();
  }

  /// Shows a Material 3 error popup with a single OK button. When the popup
  /// closes, [onClosed] runs (only if the screen is still mounted).
  void _showError(String title, String message, {VoidCallback? onClosed}) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    ).then((_) {
      if (mounted) onClosed?.call();
    });
  }

  bool _isValidEmail(String value) => _emailPattern.hasMatch(value);

  /// The server says the sign-up is over: show why, then go to the step that fits.
  /// Returns false when the sign-up is still going, so the caller shows its normal error.
  bool _showSignUpEnded(String message) {
    if (!_isSignUpPath) return false;
    switch (widget.store.lastAuthStatus) {
      case 404:
        // Nothing is waiting for this email: start the sign-up again.
        _showError('Start again', message,
            onClosed: () => widget.store.setAuthStage(AuthFlowStage.createAccount));
        return true;
      case 409:
        // The account was already created (an earlier answer was lost): sign in instead.
        _isSignUpPath = false;
        _showError('Account already created', message,
            onClosed: () => widget.store.setAuthStage(AuthFlowStage.signIn));
        return true;
      default:
        return false;
    }
  }

  void _confirmSignOut() {
    final c = context.msColors;
    showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Sign out of this computer?'),
        content: const Text(
          'You will need to sign in again, and this computer will need approval from your other devices.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text('Sign out', style: TextStyle(color: c.red)),
          ),
        ],
      ),
    ).then((confirmed) {
      if (confirmed == true && mounted) {
        widget.store.signOut();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final isDesktop = MediaQuery.of(context).size.width >= 760;
    final stage = widget.store.authStage;

    Widget content;
    switch (stage) {
      case AuthFlowStage.restoring:
        content = const Padding(
          padding: EdgeInsets.symmetric(vertical: 48),
          child: Center(child: CircularProgressIndicator()),
        );
        break;
      case AuthFlowStage.welcome:
        content = _buildWelcome(context);
        break;
      case AuthFlowStage.createAccount:
        content = _buildCreateAccount(context);
        break;
      case AuthFlowStage.signIn:
        content = _buildSignIn(context);
        break;
      case AuthFlowStage.passwordResetRequest:
        content = _buildPasswordResetRequest(context);
        break;
      case AuthFlowStage.passwordResetCode:
        content = _buildPasswordResetCode(context);
        break;
      case AuthFlowStage.secondStepCode:
        content = _buildSecondStepCode(context);
        break;
      case AuthFlowStage.recoveryCode:
        content = _buildRecoveryCode(context);
        break;
      case AuthFlowStage.approveComputer:
        content = _buildApproveComputer(context);
        break;
      case AuthFlowStage.setupDevice:
        content = isDesktop
            ? _buildSetupComputer(context)
            : _buildSetupPhone(context);
        break;
      case AuthFlowStage.authenticated:
        content = const SizedBox.shrink();
        break;
    }

    return Scaffold(
      backgroundColor: c.scaffoldBg,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: isDesktop && stage == AuthFlowStage.setupDevice
                  ? 520
                  : 420,
            ),
            child: isDesktop
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: MindSyncCard(
                      borderRadius: 24,
                      padding: const EdgeInsets.all(26),
                      child: SingleChildScrollView(child: content),
                    ),
                  )
                : Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 16,
                    ),
                    child: SingleChildScrollView(child: content),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildWelcome(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 16),
        const MindSyncLogoBadge(size: 42, fontSize: 22),
        const SizedBox(height: 22),
        if (widget.store.authNotice != null) ...[
          PrivacyNoteRow(
            icon: Icons.info_outline_rounded,
            text: widget.store.authNotice!,
          ),
          const SizedBox(height: 16),
        ],
        Text(
          'Tell any of your\ndevices what to do',
          style: TextStyle(
            fontSize: 30,
            fontWeight: FontWeight.w700,
            color: c.label,
            height: 1.15,
            letterSpacing: -0.6,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          'Say a command on your phone. It runs on your computer.',
          style: TextStyle(
            fontSize: 15,
            color: c.secondaryLabel,
            height: 1.35,
          ),
        ),
        const SizedBox(height: 30),
        const _FeatureRow(
          icon: Icons.smartphone_rounded,
          title: 'Command from any device',
          subtitle: 'Phone, Windows, macOS or Linux.',
        ),
        const SizedBox(height: 18),
        const _FeatureRow(
          icon: Icons.shield_outlined,
          title: 'You stay in control',
          subtitle: 'Risky steps ask you first, with your face or fingerprint.',
        ),
        const SizedBox(height: 18),
        const _FeatureRow(
          icon: Icons.lock_outline_rounded,
          title: 'Your data stays yours',
          subtitle: 'Everything is kept under your own account.',
        ),
        const SizedBox(height: 28),
        PrimaryButton(
          label: 'Create an account',
          onPressed: () {
            _isSignUpPath = true;
            widget.store.setAuthStage(AuthFlowStage.createAccount);
          },
        ),
        const SizedBox(height: 10),
        SecondaryButton(
          label: 'I already have an account',
          onPressed: () {
            _isSignUpPath = false;
            widget.store.setAuthStage(AuthFlowStage.signIn);
          },
        ),
      ],
    );
  }

  Widget _buildCreateAccount(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        BackHeader(
          backLabel: 'Back',
          onBack: () => widget.store.setAuthStage(AuthFlowStage.welcome),
        ),
        const SizedBox(height: 8),
        const MindSyncLogoBadge(size: 24, fontSize: 15),
        const SizedBox(height: 12),
        Text(
          'Create an account',
          style: TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w700,
            color: c.label,
            letterSpacing: -0.6,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'One account for all your devices.',
          style: TextStyle(fontSize: 14, color: c.secondaryLabel),
        ),
        const SizedBox(height: 20),
        const SectionLabel('Email'),
        TextField(
          controller: _emailCtrl,
          decoration: const InputDecoration(hintText: 'you@example.com'),
        ),
        const SizedBox(height: 14),
        const SectionLabel('Password'),
        _PasswordField(
          controller: _passwordCtrl,
          hintText: 'At least 8 characters',
        ),
        const SizedBox(height: 14),
        const SectionLabel('Repeat password'),
        _PasswordField(
          controller: _passwordConfirmCtrl,
          hintText: 'Type the same password again',
        ),
        const SizedBox(height: 18),
        PrimaryButton(
          label: _busy ? 'Creating account...' : 'Create account',
          onPressed: _busy
              ? null
              : () async {
                  final email = _emailCtrl.text.trim();
                  if (!_isValidEmail(email)) {
                    _showError(
                      'Check your email',
                      'Enter a valid email address, like name@example.com.',
                    );
                    return;
                  }
                  if (_passwordCtrl.text.length < 8) {
                    _showError(
                      'Password too short',
                      'Your password needs at least 8 characters.',
                    );
                    return;
                  }
                  if (_passwordCtrl.text != _passwordConfirmCtrl.text) {
                    _showError(
                      'Passwords do not match',
                      'Type the same password in both boxes.',
                    );
                    return;
                  }
                  setState(() => _busy = true);
                  final error = await widget.store.beginSignUp(
                    email: email,
                    password: _passwordCtrl.text,
                  );
                  if (!mounted) return;
                  setState(() => _busy = false);
                  if (error != null) {
                    _showError('Could not create account', error);
                    return;
                  }
                  _isSignUpPath = true;
                  _useRecoveryCode = false;
                  widget.store.setAuthStage(AuthFlowStage.secondStepCode);
                },
        ),
        const SizedBox(height: 14),
        const PrivacyNoteRow(
          icon: Icons.shield_outlined,
          text: 'Next you add a second step, so a stolen password is not enough.',
        ),
        const SizedBox(height: 16),
        Center(
          child: TextButton(
            onPressed: () {
              _isSignUpPath = false;
              widget.store.setAuthStage(AuthFlowStage.signIn);
            },
            child: Text(
              'Already have an account? Sign in',
              style: TextStyle(color: c.blue, fontWeight: FontWeight.w500),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSignIn(BuildContext context) {
    final c = context.msColors;
    final isDesktop = MediaQuery.of(context).size.width >= 760;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: isDesktop ? MainAxisSize.min : MainAxisSize.max,
      children: [
        const MindSyncLogoBadge(size: 26, fontSize: 16),
        const SizedBox(height: 14),
        Text(
          'Sign in',
          style: TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w700,
            color: c.label,
            letterSpacing: -0.6,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Use the account your other devices use.',
          style: TextStyle(fontSize: 14, color: c.secondaryLabel),
        ),
        const SizedBox(height: 18),
        const SectionLabel('Email'),
        TextField(
          controller: _emailCtrl,
          decoration: const InputDecoration(hintText: 'you@example.com'),
        ),
        const SizedBox(height: 14),
        const SectionLabel('Password'),
        _PasswordField(
          controller: _passwordCtrl,
          hintText: 'Your password',
        ),
        const SizedBox(height: 18),
        PrimaryButton(
          label: _busy ? 'Sending code...' : 'Continue',
          onPressed: _busy
              ? null
              : () async {
            final email = _emailCtrl.text.trim();
            if (email.isEmpty) {
              _showError(
                'Email required',
                'Enter the email address for your account.',
              );
              return;
            }
            if (!_isValidEmail(email)) {
              _showError(
                'Check your email',
                'Enter a valid email address, like name@example.com.',
              );
              return;
            }
            if (_passwordCtrl.text.isEmpty) {
              _showError(
                'Password required',
                'Enter your password to continue.',
              );
              return;
            }
                  setState(() => _busy = true);
                  final error = await widget.store.beginSignIn(
                    email: email,
                    password: _passwordCtrl.text,
                  );
                  if (!mounted) return;
                  setState(() => _busy = false);
                  if (error != null) {
                    _showError('Could not sign in', error);
                    return;
                  }
                  // The password was right. The server has emailed a code, so the code step comes next.
                  _isSignUpPath = false;
                  widget.store.setAuthStage(AuthFlowStage.secondStepCode);
                },
        ),
        const SizedBox(height: 14),
        if (!isDesktop) ...[
          const PrivacyNoteRow(
            icon: Icons.shield_outlined,
            text: 'Next: a 6-digit code sent to your email.',
          ),
          const SizedBox(height: 14),
          const MindSyncCard(
            padding: EdgeInsets.all(14),
            child: PrivacyNoteRow(
              text:
                  'This device gets its own key, made on the device. Your other devices must approve it before it joins.',
            ),
          ),
          const SizedBox(height: 16),
        ] else
          const SizedBox(height: 14),
        Center(
          child: TextButton(
            onPressed: () {
              _isSignUpPath = false;
              widget.store.setAuthStage(AuthFlowStage.passwordResetRequest);
            },
            child: Text(
              'Forgot password?',
              style: TextStyle(color: c.blue, fontWeight: FontWeight.w500),
            ),
          ),
        ),
        Center(
          child: TextButton(
            onPressed: () {
              _isSignUpPath = true;
              widget.store.setAuthStage(AuthFlowStage.createAccount);
            },
            child: Text(
              'New here? Create an account',
              style: TextStyle(color: c.blue, fontWeight: FontWeight.w500),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSecondStepCode(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        BackHeader(
          backLabel: 'Back',
          title: 'Enter your code',
          subtitle: _isSignUpPath
              ? 'If ${widget.store.userEmail} is a new address, we emailed a 6-digit code to it.'
              : 'We emailed a 6-digit code to ${widget.store.userEmail}.',
          onBack: () => widget.store.setAuthStage(
            _isSignUpPath ? AuthFlowStage.createAccount : AuthFlowStage.signIn,
          ),
        ),
        const SizedBox(height: 20),
        if (_useRecoveryCode)
          TextField(
            controller: _recoveryInputCtrl,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(hintText: 'XXXX-XXXX-XXXX'),
          )
        else
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: List.generate(6, (i) {
            return Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 48),
                  child: SizedBox(
                    height: 54,
                    child: Focus(
                      onKeyEvent: (_, event) => _onOtpKey(i, event),
                      child: TextField(
                      controller: _otpCtrls[i],
                      focusNode: _otpFocusNodes[i],
                      textAlign: TextAlign.center,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      autofillHints: i == 0 ? const [AutofillHints.oneTimeCode] : null,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: c.label,
                      ),
                      decoration: InputDecoration(
                        counterText: '',
                        contentPadding: EdgeInsets.zero,
                        filled: true,
                        fillColor: c.surface,
                      ),
                      onChanged: (val) => _onOtpChanged(i, val),
                    ),
                    ),
                  ),
                ),
              ),
            );
          }),
        ),
        const SizedBox(height: 20),
        PrimaryButton(
          label: 'Verify',
          onPressed: _busy
              ? null
              : () async {
                  void clearCode() {
                    for (final ctrl in _otpCtrls) {
                      ctrl.clear();
                    }
                    _recoveryInputCtrl.clear();
                    if (!_useRecoveryCode) {
                      _otpFocusNodes.first.requestFocus();
                    }
                  }

                  final String code;
                  if (_useRecoveryCode) {
                    code = _recoveryInputCtrl.text.trim().toUpperCase();
                    if (code.replaceAll(RegExp(r'[^A-Z0-9]'), '').length != 12) {
                      _showError(
                        'Check the recovery code',
                        'A recovery code looks like XXXX-XXXX-XXXX.',
                        onClosed: clearCode,
                      );
                      return;
                    }
                  } else {
                    code = _otpCtrls.map((ctrl) => ctrl.text).join();
                    if (!_sixDigitsPattern.hasMatch(code)) {
                      _showError(
                        'Enter all 6 digits',
                        'Type the 6-digit code from your email.',
                        onClosed: clearCode,
                      );
                      return;
                    }
                  }

                  final desktop = MediaQuery.of(context).size.width >= 760;
                  setState(() => _busy = true);
                  final error = _isSignUpPath
                      ? await widget.store.verifySignUpCode(code)
                      : await widget.store.verifyCode(code);
                  if (!mounted) return;
                  setState(() => _busy = false);
                  if (error != null) {
                    if (!_showSignUpEnded(error)) {
                      _showError('Code not accepted', error, onClosed: clearCode);
                    }
                    return;
                  }
                  // Sign-up: show the recovery codes first. Sign-in on a computer goes
                  // straight in. Sign-in on a phone still runs its setup step.
                  widget.store.setAuthStage(
                    _isSignUpPath
                        ? AuthFlowStage.recoveryCode
                        : (desktop
                            ? AuthFlowStage.authenticated
                            : AuthFlowStage.setupDevice),
                  );
                },
        ),
        const SizedBox(height: 12),
        Center(
          child: TextButton(
            onPressed: _busy
                ? null
                : () async {
                    final messenger = ScaffoldMessenger.of(context);
                    setState(() => _busy = true);
                    final error = await widget.store.resendCode();
                    if (!mounted) return;
                    setState(() => _busy = false);
                    if (error != null) {
                      if (!_showSignUpEnded(error)) {
                        _showError('Could not send the code', error);
                      }
                    } else {
                      messenger.showSnackBar(
                        const SnackBar(content: Text('A new code was emailed to you.')),
                      );
                    }
                  },
            child: Text(
              'Resend code',
              style: TextStyle(color: c.blue, fontWeight: FontWeight.w600),
            ),
          ),
        ),
        // A recovery code cannot be used during sign-up: those codes are only made once the account exists.
        if (!_isSignUpPath)
        Center(
          child: TextButton(
            onPressed: () => setState(() {
              _useRecoveryCode = !_useRecoveryCode;
              for (final ctrl in _otpCtrls) {
                ctrl.clear();
              }
              _recoveryInputCtrl.clear();
            }),
            child: Text(
              _useRecoveryCode
                  ? 'Use the 6-digit email code instead'
                  : 'Lost access to your email? Use a recovery code',
              style: TextStyle(color: c.blue, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ],
    );
  }

  /// Moves between the six code boxes. A pasted code fills the boxes from this one on.
  void _onOtpChanged(int index, String value) {
    final digits = value.replaceAll(RegExp(r'\D'), '');
    if (digits.isEmpty) return; // a cleared box: the key handler below goes back on Backspace
    if (digits.length <= 2) {
      // One digit typed. If the box already had one, the newest digit wins.
      _otpCtrls[index].text = digits[digits.length - 1];
      _otpCtrls[index].selection = const TextSelection.collapsed(offset: 1);
      if (index < 5) _otpFocusNodes[index + 1].requestFocus();
      return;
    }
    // A pasted code: fill the boxes from this one on.
    var last = index;
    for (var k = 0; k < digits.length && index + k < 6; k++) {
      _otpCtrls[index + k].text = digits[k];
      last = index + k;
    }
    _otpFocusNodes[last < 5 ? last + 1 : 5].requestFocus();
  }

  /// Backspace in an empty box moves to the box before it.
  KeyEventResult _onOtpKey(int index, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.backspace &&
        index > 0 &&
        _otpCtrls[index].text.isEmpty) {
      _otpCtrls[index - 1].clear();
      _otpFocusNodes[index - 1].requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _buildPasswordResetRequest(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        BackHeader(
          backLabel: 'Back',
          onBack: () => widget.store.setAuthStage(AuthFlowStage.signIn),
        ),
        const SizedBox(height: 8),
        Text(
          'Reset your password',
          style: TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w700,
            color: c.label,
            letterSpacing: -0.6,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'If this address has an account, we will email a 6-digit code to it.',
          style: TextStyle(fontSize: 14, color: c.secondaryLabel),
        ),
        const SizedBox(height: 20),
        const SectionLabel('Email'),
        TextField(
          controller: _emailCtrl,
          decoration: const InputDecoration(hintText: 'you@example.com'),
        ),
        const SizedBox(height: 18),
        PrimaryButton(
          label: _busy ? 'Sending code...' : 'Send code',
          onPressed: _busy
              ? null
              : () async {
                  final email = _emailCtrl.text.trim();
                  if (!_isValidEmail(email)) {
                    _showError(
                      'Check your email',
                      'Enter a valid email address, like name@example.com.',
                    );
                    return;
                  }
                  setState(() => _busy = true);
                  final error = await widget.store.requestPasswordReset(email);
                  if (!mounted) return;
                  setState(() => _busy = false);
                  if (error != null) {
                    _showError('Could not send the code', error);
                    return;
                  }
                  widget.store.setAuthStage(AuthFlowStage.passwordResetCode);
                },
        ),
      ],
    );
  }

  Widget _buildPasswordResetCode(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        BackHeader(
          backLabel: 'Back',
          onBack: () => widget.store.setAuthStage(AuthFlowStage.passwordResetRequest),
        ),
        const SizedBox(height: 8),
        Text(
          'Enter your code',
          style: TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w700,
            color: c.label,
            letterSpacing: -0.6,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Type the 6-digit code from your email, or one of your recovery codes. Changing the password ends your sign-in on every device.',
          style: TextStyle(fontSize: 14, color: c.secondaryLabel, height: 1.35),
        ),
        const SizedBox(height: 20),
        const SectionLabel('Code'),
        TextField(
          controller: _resetCodeCtrl,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(hintText: '6-digit code or XXXX-XXXX-XXXX'),
        ),
        const SizedBox(height: 14),
        const SectionLabel('New password'),
        _PasswordField(
          controller: _newPasswordCtrl,
          hintText: 'At least 8 characters',
        ),
        const SizedBox(height: 14),
        const SectionLabel('Repeat new password'),
        _PasswordField(
          controller: _newPasswordRepeatCtrl,
          hintText: 'Type the same password again',
        ),
        const SizedBox(height: 18),
        PrimaryButton(
          label: _busy ? 'Saving...' : 'Change password',
          onPressed: _busy
              ? null
              : () async {
                  if (_resetCodeCtrl.text.trim().isEmpty) {
                    _showError('Enter the code', 'Type the code from your email, or a recovery code.');
                    return;
                  }
                  if (_newPasswordCtrl.text.length < 8) {
                    _showError('Password too short', 'Your password needs at least 8 characters.');
                    return;
                  }
                  if (_newPasswordCtrl.text != _newPasswordRepeatCtrl.text) {
                    _showError('Passwords do not match', 'Type the same password in both boxes.');
                    return;
                  }
                  final messenger = ScaffoldMessenger.of(context);
                  setState(() => _busy = true);
                  final error = await widget.store.completePasswordReset(
                    code: _resetCodeCtrl.text.trim(),
                    newPassword: _newPasswordCtrl.text,
                  );
                  if (!mounted) return;
                  setState(() => _busy = false);
                  if (error != null) {
                    _showError('Could not change the password', error);
                    return;
                  }
                  _resetCodeCtrl.clear();
                  _newPasswordCtrl.clear();
                  _newPasswordRepeatCtrl.clear();
                  _passwordCtrl.clear();
                  messenger.showSnackBar(
                    const SnackBar(content: Text('Password changed. Sign in with the new password.')),
                  );
                  widget.store.setAuthStage(AuthFlowStage.signIn);
                },
        ),
      ],
    );
  }

  Widget _buildRecoveryCode(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // No Back here: the account now exists, so going back would try to reuse a code that is already spent.
        Text(
          'Save your recovery codes',
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w700,
            color: c.label,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: 18),
        MindSyncCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Recovery codes (each works once)',
                style: TextStyle(fontSize: 13, color: c.secondaryLabel),
              ),
              const SizedBox(height: 6),
              Text(
                widget.store.recoveryCode,
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  color: c.label,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 12),
              InkWell(
                onTap: () {
                  Clipboard.setData(
                    ClipboardData(text: widget.store.recoveryCode),
                  );
                  showAppToast(
                    context,
                    'Recovery code copied',
                    icon: Icons.copy_rounded,
                  );
                },
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: c.fill,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    'Copy code',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: c.blue,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: c.orangeBanner,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: c.orangeBannerBorder, width: 1),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.warning_amber_rounded,
                color: c.isDark ? c.orange : const Color(0xFF854F0B),
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'It is shown once. If you lose every device, this code is how you get back in.',
                  style: TextStyle(
                    fontSize: 13,
                    color: c.isDark ? const Color(0xFFFFD699) : const Color(0xFF633806),
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        GestureDetector(
          onTap: () => setState(() => _savedRecovery = !_savedRecovery),
          child: Row(
            children: [
              Checkbox(
                value: _savedRecovery,
                onChanged: (v) => setState(() => _savedRecovery = v ?? false),
                activeColor: c.blue,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              Expanded(
                child: Text(
                  'I saved my recovery code somewhere safe',
                  style: TextStyle(fontSize: 14, color: c.label),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        PrimaryButton(
          label: 'Continue',
          onPressed: () {
            if (!_savedRecovery) {
              _showError(
                'Save your recovery code first',
                'Tick "I saved my recovery code somewhere safe" to confirm you have stored it. You will not see this code again.',
              );
              return;
            }
            final isDesktop = MediaQuery.of(context).size.width >= 760;
            widget.store.finishRecoveryCodes();
            widget.store.setAuthStage(
              isDesktop ? AuthFlowStage.authenticated : AuthFlowStage.setupDevice,
            );
          },
        ),
      ],
    );
  }

  Widget _buildApproveComputer(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const MindSyncLogoBadge(size: 24, fontSize: 15),
        const SizedBox(height: 14),
        Text(
          'Approve this computer',
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w700,
            color: c.label,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'You signed in as ${widget.store.userEmail}. We asked your other devices to approve this one.',
          style: TextStyle(fontSize: 14, color: c.secondaryLabel, height: 1.35),
        ),
        const SizedBox(height: 18),
        MindSyncCard(
          child: widget.store.devices.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    'No other devices yet.',
                    style: TextStyle(fontSize: 14, color: c.secondaryLabel),
                  ),
                )
              : Column(
                  children: [
                    for (final d in widget.store.devices) ...[
                      ListTile(
                        leading: Icon(d.isPhone
                            ? Icons.smartphone_rounded
                            : Icons.laptop_mac_rounded),
                        title: Text(d.name),
                        trailing: const StatusPill(
                          text: 'Request sent',
                          tone: StatusTone.orange,
                          icon: Icons.access_time_rounded,
                        ),
                        onTap: () =>
                            widget.store.setAuthStage(AuthFlowStage.setupDevice),
                      ),
                      if (d != widget.store.devices.last)
                        Divider(height: 1, color: c.divider),
                    ],
                  ],
                ),
        ),
        const SizedBox(height: 14),
        const PrivacyNoteRow(
          icon: Icons.shield_outlined,
          text:
              'Approve it on any one of them. Until then this computer cannot send or run commands.',
        ),
        const SizedBox(height: 20),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: _confirmSignOut,
            child: Text('Sign out', style: TextStyle(color: c.blue)),
          ),
        ),
      ],
    );
  }

  Widget _buildSetupPhone(BuildContext context) {
    final c = context.msColors;
    final store = widget.store;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        BackHeader(
          backLabel: 'Back',
          title: 'Set up this phone',
          onBack: () => store.setAuthStage(AuthFlowStage.recoveryCode),
        ),
        const SizedBox(height: 16),
        const SectionLabel('Device name'),
        TextField(controller: _deviceNameCtrl),
        const SizedBox(height: 16),
        MindSyncCard(
          child: Column(
            children: [
              _SwitchTile(
                title: 'Send commands from this phone',
                value: store.setupSendFromThisDevice,
                onChanged: (v) =>
                    setState(() => store.setupSendFromThisDevice = v),
              ),
              Divider(height: 1, color: c.divider),
              _SwitchTile(
                title: 'Approve steps with face or fingerprint',
                subtitle: 'Needed for risky steps.',
                value: store.setupBiometricApprove,
                onChanged: (v) =>
                    setState(() => store.setupBiometricApprove = v),
              ),
              Divider(height: 1, color: c.divider),
              _SwitchTile(
                title: 'Let my other devices command this phone',
                subtitle: 'Off. You can switch it on here later.',
                value: store.setupAllowRemoteOnThisDevice,
                onChanged: (v) =>
                    setState(() => store.setupAllowRemoteOnThisDevice = v),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        const PrivacyNoteRow(
          text: 'Your face or fingerprint never leaves this phone.',
        ),
        const SizedBox(height: 20),
        PrimaryButton(
          label: 'Finish setup',
          onPressed: () => store.setAuthStage(AuthFlowStage.authenticated),
        ),
      ],
    );
  }

  Widget _buildSetupComputer(BuildContext context) {
    final c = context.msColors;
    final store = widget.store;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const MindSyncLogoBadge(size: 24, fontSize: 15),
        const SizedBox(height: 12),
        Text(
          'Set up this computer',
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w700,
            color: c.label,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Choose what your other devices may do here. You can change this later.',
          style: TextStyle(fontSize: 14, color: c.secondaryLabel),
        ),
        const SizedBox(height: 16),
        MindSyncCard(
          child: Column(
            children: [
              _SwitchTile(
                title: 'Start when I sign in to Windows',
                subtitle: 'Needed so remote commands reach this computer.',
                value: store.startAtSignIn,
                onChanged: (v) => setState(() => store.startAtSignIn = v),
              ),
              Divider(height: 1, color: c.divider),
              _SwitchTile(
                title: 'Let my other devices command this computer',
                subtitle: 'Off. You switch it on per device later.',
                value: store.setupAllowRemoteOnThisDevice,
                onChanged: (v) =>
                    setState(() => store.setupAllowRemoteOnThisDevice = v),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const SectionLabel('Folders they may use', uppercase: true),
        MindSyncCard(
          child: Column(
            children: [
              for (var i = 0; i < 3; i++) ...[
                if (i > 0) Divider(height: 1, color: c.divider),
                ListTile(
                  dense: true,
                  leading: Icon(Icons.folder_outlined, color: c.blue),
                  title: Text(
                    const ['Documents', 'Downloads', 'Received files'][i],
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  ),
                  trailing: const StatusPill(
                    text: 'Allowed',
                    tone: StatusTone.green,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 20),
        PrimaryButton(
          label: 'Finish setup',
          onPressed: () {
            store.allowRemoteCommands = store.setupAllowRemoteOnThisDevice;
            store.setAuthStage(AuthFlowStage.authenticated);
          },
        ),
      ],
    );
  }
}

class _FeatureRow extends StatelessWidget {
  const _FeatureRow({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: c.blueSoft,
            borderRadius: BorderRadius.circular(11),
          ),
          child: Icon(icon, color: c.blue, size: 21),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: c.label,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 13.5,
                  color: c.secondaryLabel,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SwitchTile extends StatelessWidget {
  const _SwitchTile({
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                    color: c.label,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          MindSyncSwitch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

/// A password box with an eye button that shows or hides the text.
class _PasswordField extends StatefulWidget {
  const _PasswordField({required this.controller, required this.hintText});

  final TextEditingController controller;
  final String hintText;

  @override
  State<_PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<_PasswordField> {
  bool _visible = false;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: widget.controller,
      obscureText: !_visible,
      enableSuggestions: false,
      autocorrect: false,
      decoration: InputDecoration(
        hintText: widget.hintText,
        suffixIcon: IconButton(
          tooltip: _visible ? 'Hide password' : 'Show password',
          icon: Icon(_visible ? Icons.visibility_off_outlined : Icons.visibility_outlined),
          onPressed: () => setState(() => _visible = !_visible),
        ),
      ),
    );
  }
}
