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
  final List<TextEditingController> _otpCtrls =
      List.generate(6, (_) => TextEditingController());
  final List<FocusNode> _otpFocusNodes =
      List.generate(6, (_) => FocusNode());
  bool _savedRecovery = false;
  bool _isSignUpPath = false;

  static final RegExp _emailPattern = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');
  static final RegExp _sixDigitsPattern = RegExp(r'^\d{6}$');

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _deviceNameCtrl.dispose();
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
        widget.store.setAuthStage(AuthFlowStage.signIn);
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
      case AuthFlowStage.welcome:
        content = _buildWelcome(context);
        break;
      case AuthFlowStage.createAccount:
        content = _buildCreateAccount(context);
        break;
      case AuthFlowStage.signIn:
        content = _buildSignIn(context);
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
        TextField(
          controller: _passwordCtrl,
          obscureText: true,
          decoration: const InputDecoration(hintText: 'At least 12 characters'),
        ),
        const SizedBox(height: 18),
        PrimaryButton(
          label: 'Create account',
          onPressed: () {
            final email = _emailCtrl.text.trim();
            if (!_isValidEmail(email)) {
              _showError(
                'Check your email',
                'Enter a valid email address, like name@example.com.',
              );
              return;
            }
            if (_passwordCtrl.text.length < 12) {
              _showError(
                'Password too short',
                'Your password needs at least 12 characters.',
              );
              return;
            }
            widget.store.userEmail = email;
            _isSignUpPath = true;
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
        TextField(
          controller: _passwordCtrl,
          obscureText: true,
          decoration: const InputDecoration(hintText: 'Your password'),
        ),
        const SizedBox(height: 18),
        PrimaryButton(
          label: 'Continue',
          onPressed: () {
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
            widget.store.userEmail = email;
            _isSignUpPath = false;
            widget.store.setAuthStage(
              isDesktop
                  ? AuthFlowStage.approveComputer
                  : AuthFlowStage.secondStepCode,
            );
          },
        ),
        const SizedBox(height: 14),
        if (!isDesktop) ...[
          const PrivacyNoteRow(
            icon: Icons.shield_outlined,
            text: 'Next: a code from your authenticator app.',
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
          subtitle: 'The 6 digits from your authenticator app.',
          onBack: () => widget.store.setAuthStage(
            _isSignUpPath ? AuthFlowStage.createAccount : AuthFlowStage.signIn,
          ),
        ),
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: List.generate(6, (i) {
            return Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 48),
                  child: SizedBox(
                    height: 54,
                    child: TextField(
                      controller: _otpCtrls[i],
                      focusNode: _otpFocusNodes[i],
                      textAlign: TextAlign.center,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      maxLength: 1,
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
                      onChanged: (val) {
                        if (val.isNotEmpty && i < 5) {
                          FocusScope.of(context).nextFocus();
                        }
                      },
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
          onPressed: () {
            final code = _otpCtrls.map((ctrl) => ctrl.text).join();
            if (!_sixDigitsPattern.hasMatch(code)) {
              _showError(
                'Enter all 6 digits',
                'Type the 6-digit code from your authenticator app.',
                onClosed: () {
                  for (final ctrl in _otpCtrls) {
                    ctrl.clear();
                  }
                  _otpFocusNodes.first.requestFocus();
                },
              );
              return;
            }
            widget.store.setAuthStage(
              _isSignUpPath
                  ? AuthFlowStage.recoveryCode
                  : AuthFlowStage.setupDevice,
            );
          },
        ),
        const SizedBox(height: 12),
        Center(
          child: TextButton(
            onPressed: () =>
                widget.store.setAuthStage(AuthFlowStage.recoveryCode),
            child: Text(
              'Use a recovery code',
              style: TextStyle(color: c.blue, fontWeight: FontWeight.w600),
            ),
          ),
        ),
        const SizedBox(height: 12),
        const PrivacyNoteRow(
          text:
              'If you have another device on this account, it will ask you to approve this one next.',
        ),
      ],
    );
  }

  Widget _buildRecoveryCode(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        BackHeader(
          backLabel: 'Back',
          title: 'Save your recovery code',
          onBack: () =>
              widget.store.setAuthStage(AuthFlowStage.secondStepCode),
        ),
        const SizedBox(height: 18),
        MindSyncCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Recovery code',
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
            widget.store.setAuthStage(AuthFlowStage.setupDevice);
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
        Row(
          children: [
            Expanded(
              child: SecondaryButton(
                label: 'Use a recovery code',
                onPressed: () =>
                    widget.store.setAuthStage(AuthFlowStage.recoveryCode),
              ),
            ),
            const SizedBox(width: 12),
            TextButton(
              onPressed: _confirmSignOut,
              child: Text('Sign out', style: TextStyle(color: c.blue)),
            ),
          ],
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
