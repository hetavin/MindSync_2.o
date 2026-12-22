import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../engine/chat_turn.dart';
import '../engine/execution_engine.dart';
import '../engine/mind_sync_nlu.dart';
import '../engine/models.dart';
import '../services/command_routing.dart';
import '../services/mindsync_api.dart';
import '../config/app_version.dart';
import '../services/app_update.dart';
import '../services/chunked_download.dart';
import '../services/native_bridge.dart';
import '../services/notification_inbox.dart';
import '../services/remote_agent.dart';
import '../services/remote_files.dart';

enum AuthFlowStage {
  restoring,
  authenticated,
  welcome,
  createAccount,
  signIn,
  passwordResetRequest,
  passwordResetCode,
  secondStepCode,
  recoveryCode,
  approveComputer,
  setupDevice,
}

class MindSyncStore extends ChangeNotifier {
  MindSyncStore({
    MindSyncApi? api,
    bool runRemoteAgent = false,
    DownloadSink? downloadSink,
    SecurityAlertNotifier? alertNotifier,
    this.fileRequestPollInterval = const Duration(milliseconds: 300),
  })  : api = api ?? MindSyncApi(),
        _downloadSink = downloadSink {
    _alertNotifier = alertNotifier ?? (Platform.isAndroid ? NativeNotifier(onAction: _onNotificationAction) : null);
    // Only a computer answers file requests. Phones and tests leave this off.
    final localFiles = runRemoteAgent
        ? RemoteFiles(
            sharedFolders: () => allowedComputerFolders,
            paused: () => pauseAllRemote,
            wholeComputer: () => shareWholeComputer,
          )
        : null;
    _localFiles = localFiles;
    _remoteAgent = localFiles == null
        ? null
        : RemoteAgent(
            baseUrl: this.api.baseUrl,
            files: localFiles,
            onDevices: applyDeviceSnapshot,
            onRefused: _checkSessionAfterRefusal,
          );
  }

  /// Keeps this computer connected for file requests. Null on phones and in tests.
  RemoteAgent? _remoteAgent;

  /// This device's own file and desktop handler (the one [_remoteAgent] answers with). Null on phones and in tests.
  RemoteFiles? _localFiles;

  /// One engine per run, built for that run's target (see [_buildToolRegistry]). Approvals go to the run's engine.
  final Map<String, ExecutionEngine> _engines = {};
  final MindSyncNlu _nlu = MindSyncNlu();

  /// Server connection. Accounts and sessions live on the backend.
  final MindSyncApi api;

  /// How often a real download asks its computer whether the next piece is ready.
  final Duration fileRequestPollInterval;
  final DownloadSink? _downloadSink;
  SecurityAlertNotifier? _alertNotifier;

  /// Security alerts, read state and order, fed from the server (see [NotificationInbox]).
  final NotificationInbox inbox = NotificationInbox();

  /// The last real listing of each computer: the folder it showed and its entries.
  final Map<String, ({String path, List<FileEntry> entries})> _listings = {};

  // Auth & onboarding
  AuthFlowStage authStage = AuthFlowStage.restoring;
  String userEmail = '';
  /// Recovery codes, one per line. Shown once, then never again. Each works once to reset a password
  /// through Forgot password. They never sign in.
  String recoveryCode = '';
  String currentDeviceName = '';
  bool isPhoneMode = false;

  /// Set after sign-in. Sent as the bearer token on account requests.
  String? sessionToken;
  /// Set when the server has a newer build than this one. Settings shows it.
  AppUpdate? availableUpdate;
  /// Shown on the welcome screen when the saved session could not be restored.
  String? authNotice;

  /// Kept only while a code step is open. Never saved. dropPendingPassword(), leaving the code step,
  /// a new session and sign-out all clear it.
  String _pendingPassword = '';
  /// True from the sign-up password step until its code is verified. Decides which code call runs.
  bool _signingUp = false;
  /// The address a password reset was requested for.
  String _resetEmail = '';
  /// HTTP status of the last sign-up, sign-in or password-reset call, when that call failed. 0 means no
  /// usable answer came back (timeout, dropped connection, or an unreadable reply). Each call resets it to 0
  /// first, so read it only after an error. The sign-up screens use it to choose their message.
  int lastAuthStatus = 0;

  static const _tokenKey = 'mindsync.session_token';
  /// The id the server gave this install. Kept so the install is not registered twice.
  static const _deviceIdKey = 'mindsync.device_id';
  static const _emailKey = 'mindsync.session_email';

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  /// Runs once at startup. Restores the saved session if the server still accepts it.
  Future<void> restoreSession() async {
    try {
      final prefs = await _prefs;
      final token = prefs.getString(_tokenKey);
      if (token == null || token.isEmpty) {
        authStage = AuthFlowStage.welcome;
        return;
      }
      try {
        final me = await api.me(token);
        sessionToken = token;
        userEmail = (me['email'] as String?) ?? prefs.getString(_emailKey) ?? '';
        authNotice = null;
        authStage = AuthFlowStage.authenticated;
        await syncDevices();
      } on ApiException catch (e) {
        if (e.statusCode == 401) {
          await _clearSavedSession();
          authNotice = 'Your session ended. Sign in again.';
        } else {
          // Keep the saved token: the server may just be waking up.
          authNotice = e.message;
        }
        authStage = AuthFlowStage.welcome;
      }
    } catch (_) {
      authNotice = 'Could not reach the MindSync server. Check your internet connection.';
      authStage = AuthFlowStage.welcome;
    } finally {
      notifyListeners();
    }
  }

  Future<void> _saveSession(String token) async {
    final prefs = await _prefs;
    await prefs.setString(_tokenKey, token);
    await prefs.setString(_emailKey, userEmail);
  }

  /// Best effort: a storage problem must not keep the user signed in on screen.
  Future<void> _clearSavedSession() async {
    try {
      final prefs = await _prefs;
      await prefs.remove(_tokenKey);
      await prefs.remove(_emailKey);
    } catch (_) {
      // Nothing else to do here.
    }
  }

  /// Step 1 of sign-up: the server emails a code if the address is new. No account exists yet.
  /// Returns an error message to show, or null when the code step can start.
  Future<String?> beginSignUp({required String email, required String password}) async {
    lastAuthStatus = 0;
    try {
      await api.signUp(email: email, password: password);
      userEmail = email;
      _pendingPassword = password;
      _signingUp = true;
      notifyListeners();
      return null;
    } on ApiException catch (e) {
      lastAuthStatus = e.statusCode;
      return e.message;
    } catch (_) {
      return 'Could not reach the MindSync server. Check your internet connection.';
    }
  }

  /// Step 2 of sign-up: the emailed code creates the account and signs in.
  /// Returns an error message to show, or null. On success [recoveryCode] holds the codes to show once.
  Future<String?> verifySignUpCode(String code) async {
    lastAuthStatus = 0;
    try {
      final session = await api.verifySignUp(email: userEmail, password: _pendingPassword, code: code);
      recoveryCode = session.recoveryCodes.join('\n');
      _signingUp = false;
      await _adoptSession(session.token);
      return null;
    } on ApiException catch (e) {
      lastAuthStatus = e.statusCode;
      if (e.statusCode == 0) {
        // No usable answer: the account may have been created with this code, and its recovery codes
        // never reached the app. Keep the server's text and say how to carry on.
        return '${e.message} If your account was created, sign in with your password '
            'and make new recovery codes in Settings.';
      }
      return e.message;
    } catch (_) {
      return 'Could not reach the MindSync server. Check your internet connection.';
    }
  }

  /// Sign-in, step 1: checks the password. A verified email gets its session here. An email that is
  /// not verified yet gets a code by email and a 403, which moves the app to the code step.
  /// Returns an error message to show, or null when the password was right (signed in, or code step next).
  Future<String?> beginSignIn({required String email, required String password}) async {
    userEmail = email;
    _pendingPassword = '';
    _signingUp = false;
    lastAuthStatus = 0;
    try {
      final token = await api.signIn(email: email, password: password);
      await _adoptSession(token);
      return null;
    } on ApiException catch (e) {
      lastAuthStatus = e.statusCode;
      if (e.statusCode == 403) {
        // The code was emailed, so the code step is next. It needs the password until the code is checked.
        _pendingPassword = password;
        return null;
      }
      return e.message;
    } catch (_) {
      return 'Could not reach the MindSync server. Check your internet connection.';
    }
  }

  /// Emails a new code on the code step, for the sign-up or the sign-in in progress.
  /// Returns an error message, or null.
  Future<String?> resendCode() async {
    lastAuthStatus = 0;
    try {
      if (_signingUp) {
        await api.resendSignUpCode(email: userEmail, password: _pendingPassword);
      } else {
        await api.sendCode(email: userEmail, password: _pendingPassword);
      }
      return null;
    } on ApiException catch (e) {
      lastAuthStatus = e.statusCode;
      return e.message;
    } catch (_) {
      return 'Could not reach the MindSync server. Check your internet connection.';
    }
  }

  /// Last step of sign-in for an email that is not verified yet: checks the 6-digit code emailed to it and
  /// starts a session. Recovery codes are not accepted here.
  /// Returns an error message to show, or null when signed in.
  Future<String?> verifyCode(String code) async {
    lastAuthStatus = 0;
    try {
      final token = await api.signIn(email: userEmail, password: _pendingPassword, code: code);
      await _adoptSession(token);
      return null;
    } on ApiException catch (e) {
      lastAuthStatus = e.statusCode;
      return e.message;
    } catch (_) {
      return 'Could not reach the MindSync server. Check your internet connection.';
    }
  }

  /// Forgot password, step 1: emails a reset code if the address has an account.
  /// Returns an error message, or null when the code step can start (the answer is the same either way).
  Future<String?> requestPasswordReset(String email) async {
    lastAuthStatus = 0;
    try {
      await api.requestPasswordReset(email: email);
      _resetEmail = email;
      return null;
    } on ApiException catch (e) {
      lastAuthStatus = e.statusCode;
      return e.message;
    } catch (_) {
      return 'Could not reach the MindSync server. Check your internet connection.';
    }
  }

  /// Forgot password, asked again on the reset code step: emails another code to the address being reset.
  /// The server answers the same way when it skips a code asked for within the last minute, so the screen
  /// does not promise one. Does not change the stage. Returns an error message, or null.
  Future<String?> resendPasswordResetCode() => requestPasswordReset(_resetEmail);

  /// Forgot password, step 2: sets the new password with the emailed code (or a recovery code).
  /// Returns an error message, or null when the password was changed.
  Future<String?> completePasswordReset({required String code, required String newPassword}) async {
    lastAuthStatus = 0;
    try {
      await api.resetPassword(email: _resetEmail, code: code, newPassword: newPassword);
      return null;
    } on ApiException catch (e) {
      lastAuthStatus = e.statusCode;
      return e.message;
    } catch (_) {
      return 'Could not reach the MindSync server. Check your internet connection.';
    }
  }

  /// The recovery codes were saved by the user: remove them from memory.
  void finishRecoveryCodes() {
    recoveryCode = '';
    notifyListeners();
  }

  /// Replaces the recovery codes of the signed-in account. Needs the password. Returns an error message, or null;
  /// on success [recoveryCode] holds the new codes until [finishRecoveryCodes] is called.
  Future<String?> regenerateRecoveryCodes(String password) async {
    final token = sessionToken;
    if (token == null) return 'Sign in again to make new recovery codes.';
    try {
      final codes = await api.regenerateRecoveryCodes(token: token, password: password);
      recoveryCode = codes.join('\n');
      notifyListeners();
      return null;
    } on ApiException catch (e) {
      return e.message;
    } catch (_) {
      return 'Could not reach the MindSync server. Check your internet connection.';
    }
  }

  /// Forgets the password typed for a sign-up or sign-in that is no longer in progress.
  void dropPendingPassword() {
    _pendingPassword = '';
  }

  /// Keeps a new session: saves it, loads the devices and starts the live connection.
  Future<void> _adoptSession(String token) async {
    sessionToken = token;
    _pendingPassword = '';
    authNotice = null;
    await _saveSession(token);
    await syncDevices();
    notifyListeners();
  }

  /// Clears the signed-in state and shows the welcome screen. [notice] says why, when that needs saying.
  void _showWelcome({String? notice}) {
    sessionToken = null;
    inbox.clearSecurity();
    _remoteAgent?.stop();
    devices.clear();
    pendingDevices = [];
    thisDeviceId = null;
    devicesNotice = null;
    _pendingPassword = '';
    _signingUp = false;
    recoveryCode = '';
    authNotice = notice;
    authStage = AuthFlowStage.welcome;
    notifyListeners();
  }

  /// The server no longer accepts this session: it was signed out or removed, or this device was removed.
  /// The saved session is cleared as well, so the next start does not try it again.
  void _sessionEnded() {
    if (sessionToken == null) return;
    _showWelcome(notice: 'Your session ended. Sign in again.');
    unawaited(_clearSavedSession());
  }

  /// The live connection was refused. That happens once this device's login or device has been removed,
  /// so ask the server whether the login still works, and end the session if it does not.
  Future<void> _checkSessionAfterRefusal() async {
    final token = sessionToken;
    if (token == null) return;
    try {
      await api.me(token);
    } on ApiException catch (e) {
      if (e.statusCode == 401 && sessionToken == token) _sessionEnded();
    } catch (_) {
      // No answer from the server: keep the session. The next connection attempt asks again.
    }
  }

  /// Ends the session on the server and returns to the welcome screen.
  Future<void> signOut() async {
    final token = sessionToken;
    // The screen changes first, so a slow or failed server call never keeps the user signed in.
    _showWelcome();

    if (token != null) {
      try {
        await api.signOut(token);
      } catch (_) {
        // The server session expires on its own; the local one is already cleared.
      }
    }
    await _clearSavedSession();
  }

  /// Ends every session of the account on the server (all devices), then signs this one out.
  /// Returns an error message when the server could not be reached; this device is signed out either way.
  Future<String?> signOutEverywhere() async {
    final token = sessionToken;
    String? error;
    if (token != null) {
      try {
        await api.signOutEverywhere(token);
      } catch (_) {
        error = 'Could not reach the MindSync server. This computer is signed out, but other devices may still be signed in.';
      }
    }
    await signOut();
    return error;
  }

  // Theme & Settings
  ThemeMode themeMode = ThemeMode.system;
  bool startAtSignIn = true;
  bool keepRunningInTray = true;
  String quickCommandShortcut = 'Ctrl  Space';

  // Notifications
  bool notifyRunFinished = true;
  bool notifyRunFailed = true;
  bool notifyFileTransferFinished = true;
  bool notifyAnswers = false;
  bool quietHours = false;

  // Security & Privacy
  bool approveWithBiometric = true;
  String lockAppAfter = '1 minute';
  bool webLookupsEnabled = true;
  bool helpImproveSharedModel = false;
  String keepCommandHistory = '90 days';

  // Search and lookups (Google-only mode)
  bool searchWithGoogle = true;
  bool searchEncyclopedias = true;
  bool searchGovernmentSites = true;
  bool searchNewsSites = true;
  int dailySearchLimit = 100;

  // Remote commands on this computer (Screen 42)
  bool allowRemoteCommands = true;
  bool pauseAllRemote = false;

  /// When true, the phone can browse every drive and folder on this computer, not only the shared ones.
  bool shareWholeComputer = true;
  bool allowFilesSeeNames = true;
  bool allowFilesTake = false;
  final Map<String, bool> controllerAllowSwitches = {};
  final List<String> allowedComputerFolders = [];
  bool allowScripts = false;

  // Setup toggles (Screen 6 & 51)
  bool setupSendFromThisDevice = true;
  bool setupBiometricApprove = true;
  bool setupAllowRemoteOnThisDevice = false;

  // Active target
  String selectedTargetDeviceId = '';

  // Domain Collections
  final List<DeviceInfo> devices = [];
  /// Devices on the account waiting for an active device to approve them.
  /// They are not in [devices] until approved, so no command can target them.
  List<RemoteDevice> pendingDevices = [];
  /// The id the server gave this install, once it has one.
  String? thisDeviceId;
  /// Shown on the devices screens when the list could not be loaded from the server.
  String? devicesNotice;
  final List<RunRecord> runs = [];
  final List<FileTransferJob> transfers = [];
  final List<TaughtPhrase> phrases = [];
  final List<TaughtAlias> aliases = [];
  final List<TaughtRoutine> routines = [];
  final List<DeviceDefault> defaults = [];
  final List<AlwaysAllowRule> alwaysAllowRules = [];
  final List<Map<String, String>> recentRemoteCommands = [];

  // Live overlay / small window toggles
  bool showQuickCommand = false;
  bool showTrayPopover = false;
  ApprovalRequest? pendingComputerApproval;

  final Set<String> _cancelledRunIds = {};

  /// The tools one run may use, for its [target]. A real computer or this computer runs the desktop tools
  /// (see [_toolFn]); every other target keeps the simulated functions.
  Map<String, ToolDef> _buildToolRegistry(DeviceInfo target) {
    return {
      'fs.find': ToolDef(
        name: 'fs.find',
        requiredArgs: const ['folder'],
        allowedArgs: const {'folder', 'older_than_days', 'name'},
        effect: ToolEffect.read,
        timeoutSeconds: _desktopTimeoutSeconds,
        fn: _toolFn(target, 'fs.find', (args) async {
          await Future<void>.delayed(const Duration(milliseconds: 550));
          // Real file listings come from the backend; nothing is invented here.
          return {'files': <String>[], 'count': 0};
        }),
      ),
      'fs.trash': ToolDef(
        name: 'fs.trash',
        requiredArgs: const ['folder'],
        allowedArgs: const {'folder', 'files', 'count', 'size'},
        effect: ToolEffect.destructive,
        timeoutSeconds: _desktopTimeoutSeconds,
        fn: _toolFn(target, 'fs.trash', (args) async {
          await Future<void>.delayed(const Duration(milliseconds: 650));
          return {'count': args['count'] ?? 0, 'moved_to': 'Trash'};
        }),
      ),
      'app.open': ToolDef(
        name: 'app.open',
        requiredArgs: const ['name'],
        allowedArgs: const {'name', 'file'},
        effect: ToolEffect.write,
        timeoutSeconds: _desktopTimeoutSeconds,
        fn: _toolFn(target, 'app.open', (args) async {
          await Future<void>.delayed(const Duration(milliseconds: 600));
          final file = args['file']?.toString() ?? '';
          return {'opened': args['name'], 'file': file};
        }),
      ),
      'app.close': ToolDef(
        name: 'app.close',
        requiredArgs: const ['name'],
        allowedArgs: const {'name'},
        effect: ToolEffect.write,
        timeoutSeconds: _desktopTimeoutSeconds,
        fn: _toolFn(target, 'app.close', (args) async {
          await Future<void>.delayed(const Duration(milliseconds: 400));
          return {'closed': args['name']};
        }),
      ),
      'system.lock': ToolDef(
        name: 'system.lock',
        requiredArgs: const ['confirm'],
        allowedArgs: const {'confirm'},
        effect: ToolEffect.write,
        timeoutSeconds: _desktopTimeoutSeconds,
        fn: _toolFn(target, 'system.lock', (args) async {
          await Future<void>.delayed(const Duration(milliseconds: 350));
          return {'locked': true};
        }),
      ),
      'phone.call': ToolDef(
        name: 'phone.call',
        requiredArgs: const ['name'],
        allowedArgs: const {'name'},
        effect: ToolEffect.write,
        fn: (args) async {
          await Future<void>.delayed(const Duration(milliseconds: 450));
          return {'calling': args['name']};
        },
      ),
      'web.search': ToolDef(
        name: 'web.search',
        requiredArgs: const ['query'],
        allowedArgs: const {'query', 'max_results'},
        effect: ToolEffect.read,
        fn: (args) async {
          await Future<void>.delayed(const Duration(milliseconds: 350));
          return {'snippets': <String>[]};
        },
      ),
      'answer.extract': ToolDef(
        name: 'answer.extract',
        requiredArgs: const ['question'],
        allowedArgs: const {'question', 'passages'},
        effect: ToolEffect.read,
        fn: (args) async {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          return {'answer': ''};
        },
      ),
      'respond': ToolDef(
        name: 'respond',
        requiredArgs: const ['summary'],
        allowedArgs: const {'summary', 'answer', 'sources'},
        effect: ToolEffect.read,
        fn: (args) async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return {'shown': true};
        },
      ),
    };
  }

  /// A computer answers a desktop request only after it polls for it, so the step waits longer than a simulated one.
  static const double _desktopTimeoutSeconds = 200;

  /// The function a desktop tool runs for [target]: this computer runs it on itself, a real remote computer
  /// (online, not a phone) answers it through a file request. Any other target keeps [simulated].
  Future<Map<String, dynamic>> Function(Map<String, dynamic> args) _toolFn(
    DeviceInfo target,
    String tool,
    Future<Map<String, dynamic>> Function(Map<String, dynamic> args) simulated,
  ) {
    if (target.isThisDevice) return (args) => _runOnThisDevice(target, tool, args);
    if (target.online && !target.isPhone) return (args) => _runOnComputer(target.id, tool, args);
    return simulated;
  }

  /// Runs a desktop tool on a real remote computer through a file request. A refusal comes back as a
  /// [RemoteFileError] with the reason, which the run shows on the step.
  Future<Map<String, dynamic>> _runOnComputer(String deviceId, String tool, Map<String, dynamic> args) async {
    final call = _desktopCall(tool, args);
    if (sessionToken == null) throw RemoteFileError('Sign in again to run commands.');
    return _runFileRequest(deviceId, call.op, call.payload);
  }

  /// Runs a desktop tool on this device. Only a computer with a local handler (Windows) can; a phone refuses.
  Future<Map<String, dynamic>> _runOnThisDevice(DeviceInfo target, String tool, Map<String, dynamic> args) async {
    final files = _localFiles;
    if (files == null || !Platform.isWindows) {
      throw RemoteFileError(target.isPhone
          ? "This phone can't do that."
          : "This computer can't do that from the command bar yet.");
    }
    final call = _desktopCall(tool, args);
    return files.handle(call.op, call.payload);
  }

  static DesktopCall _desktopCall(String tool, Map<String, dynamic> args) {
    final call = desktopCallFor(tool, args);
    if (call == null) throw RemoteFileError("This computer can't do that from the command bar yet.");
    return call;
  }

  /// Null when no devices are signed in yet.
  DeviceInfo? get selectedTargetDevice {
    if (devices.isEmpty) return null;
    return devices.firstWhere(
      (d) => d.id == selectedTargetDeviceId,
      orElse: () => devices.first,
    );
  }

  String get _thisComputerLabel =>
      currentDeviceName.isEmpty ? 'This computer' : currentDeviceName;

  bool get hasNeedsYou => runs.any((r) => r.status == RunBadgeStatus.needsYou);

  String get themeLabel {
    switch (themeMode) {
      case ThemeMode.system:
        return 'Match device';
      case ThemeMode.light:
        return 'Light';
      case ThemeMode.dark:
        return 'Dark';
    }
  }

  void refresh() => notifyListeners();

  void setThemeMode(ThemeMode mode) {
    themeMode = mode;
    notifyListeners();
  }

  void setSelectedTargetDevice(String id) {
    selectedTargetDeviceId = id;
    notifyListeners();
  }

  void setAuthStage(AuthFlowStage stage) {
    authStage = stage;
    notifyListeners();
  }

  void toggleQuickCommand([bool? value]) {
    showQuickCommand = value ?? !showQuickCommand;
    notifyListeners();
  }

  void toggleTrayPopover([bool? value]) {
    showTrayPopover = value ?? !showTrayPopover;
    notifyListeners();
  }

  /// Evaluate a natural language command using the overlay-first NLU.
  NluResult evaluateCommand(String text, {String? forcedDeviceId}) {
    final sites = <String>[
      if (searchEncyclopedias) 'Encyclopedias',
      if (searchGovernmentSites) 'Government sites',
      if (searchNewsSites) 'News sites',
    ];
    final scope = sites.isEmpty
        ? 'chosen sites'
        : 'Google, chosen sites';
    return _nlu.understand(
      text: text,
      defaultDeviceId: selectedTargetDeviceId,
      devices: devices,
      phrases: phrases,
      aliases: aliases,
      routines: routines,
      defaults: defaults,
      webLookupsEnabled: webLookupsEnabled,
      searchScopeLabel: scope,
      forcedDeviceId: forcedDeviceId,
    );
  }

  // ---- chat ------------------------------------------------------------------------------

  /// The chat transcript for this session. It lives in the store so it survives switching tabs.
  final List<ChatMessage> chatMessages = [];
  bool chatBusy = false;

  /// The only tools chat may run. Each step is checked against this list and the argument shape it needs.
  static const _chatTools = {'app.open', 'system.lock'};

  void clearChat() {
    chatMessages.clear();
    notifyListeners();
  }

  /// Send one chat message. Every command gets a PLAN message: the plan JSON with its status. The answer follows it.
  /// A desktop plan runs through the same path as the command bar, so the policy gate and the Runs list apply.
  Future<void> sendChat(String text) async {
    final message = text.trim();
    if (message.isEmpty || chatBusy) return;
    chatMessages.add(ChatMessage(role: ChatRole.user, text: message));
    chatBusy = true;
    notifyListeners();
    try {
      final token = sessionToken;
      if (token == null) throw ApiException(401, 'Sign in again to use chat.');
      final reply = await api.chat(message, token: token);
      chatMessages.addAll(_chatAnswers(message, reply));
    } on ApiException catch (e) {
      chatMessages.add(_planMessage(_noPlan(message), 'error'));
      chatMessages.add(ChatMessage(role: ChatRole.assistant, text: e.message));
    } finally {
      chatBusy = false;
      notifyListeners();
    }
  }

  /// The plan JSON for display: the plan, plus the status that says what happened to it.
  ChatMessage _planMessage(Map<String, dynamic> plan, String status) => ChatMessage(
        role: ChatRole.assistant,
        text: 'Plan',
        planJson: prettyPlanJson({...plan, 'status': status}),
      );

  /// A plan with no steps, for a command that did not become one. Its status says why.
  Map<String, dynamic> _noPlan(String text, {String? device}) => {
        'plan_version': '1',
        'goal': text,
        'steps': <Map<String, dynamic>>[],
        if (device != null) 'target_device': device,
      };

  List<ChatMessage> _chatAnswers(String text, ChatReply reply) {
    ChatMessage say(String value, {List<ChatResult> results = const [], String? query}) =>
        ChatMessage(role: ChatRole.assistant, text: value, results: results, query: query);

    switch (reply.kind) {
      case 'plan':
        // SerpAPI is not connected to chat: the chat shows the command's plan JSON only.
        return [
          _planMessage(reply.plan ?? _noPlan(text), 'display_only'),
          say(reply.text),
        ];
      case 'local_time':
        final now = DateTime.now();
        final hh = now.hour.toString().padLeft(2, '0');
        final mm = now.minute.toString().padLeft(2, '0');
        return [
          _planMessage(_noPlan(text), 'answered_on_device'),
          say('It is $hh:$mm on this device.'),
        ];
      case 'desktop':
        final run = _runChatPlan(reply.text, reply.plan);
        return [_planMessage(reply.plan ?? _noPlan(text), run.status), say(run.text)];
      case 'help':
        // Without the model on the server, the command bar's rules can still read an app or lock command.
        if (!reply.nluAvailable) {
          final fallback = _chatRulesFallback(text, reply.text);
          return [_planMessage(fallback.plan, fallback.status), say(fallback.text)];
        }
        return [_planMessage(_noPlan(text), 'not_understood'), say(reply.text)];
      case 'refused':
        return [_planMessage(_noPlan(text), 'not_available'), say(reply.text)];
      case 'ask':
        return [_planMessage(_noPlan(text), 'needs_input'), say(reply.text)];
      default:
        return [_planMessage(_noPlan(text), 'not_run'), say(reply.text)];
    }
  }

  /// Checks a server plan before anything runs: one step, an allowed tool, and the argument shape that tool needs.
  /// Returns the normalised step, or null when the plan is refused.
  ({String goal, String tool, Map<String, dynamic> args})? _checkChatPlan(Map<String, dynamic>? plan) {
    if (plan == null || plan['plan_version'] != '1') return null;
    final steps = plan['steps'];
    if (steps is! List || steps.length != 1 || steps.first is! Map) return null;
    final step = Map<String, dynamic>.from(steps.first as Map);
    final tool = step['tool'];
    if (tool is! String || !_chatTools.contains(tool)) return null;
    final rawArgs = step['args'];
    final args = rawArgs is Map ? Map<String, dynamic>.from(rawArgs) : <String, dynamic>{};
    final Map<String, dynamic> checked;
    if (tool == 'system.lock') {
      checked = {'confirm': true};
    } else {
      final name = args['name'];
      if (name is! String || name.trim().isEmpty) return null;
      checked = {'name': name.trim()};
    }
    final goal = plan['goal'] is String ? plan['goal'] as String : tool;
    return (goal: goal, tool: tool, args: checked);
  }

  ({String status, String text}) _runChatPlan(String replyText, Map<String, dynamic>? plan) {
    final step = _checkChatPlan(plan);
    if (step == null) return (status: 'not_available_in_chat', text: 'That action is not available from chat.');
    final target = selectedTargetDevice;
    if (target == null) return (status: 'needs_device', text: 'Pick a computer in Devices first, then ask again.');
    final runnable = ExecutionPlan(
      goal: step.goal,
      targetDeviceId: target.id,
      steps: [PlanStep(id: 's1', tool: step.tool, title: step.goal, args: step.args)],
    );
    try {
      startPlanRun(NluResult(
        kind: NluOutcomeKind.readyPlan,
        commandText: step.goal,
        plan: runnable,
        targetDevice: target,
        understoodAs: 'Chat · ${step.goal}',
      ));
    } on StateError catch (e) {
      return (status: 'failed', text: e.message);
    }
    return (status: 'started', text: '$replyText It runs on ${target.name}. You can follow it in Runs.');
  }

  /// The command bar's rules, for a request the server could not read because the model is not installed.
  /// Always returns a plan and a status. A plan runs only when it is made of the same two safe actions.
  ({Map<String, dynamic> plan, String status, String text}) _chatRulesFallback(String text, String serverText) {
    final nlu = evaluateCommand(text);
    final plan = nlu.plan;
    if (plan != null && nlu.kind == NluOutcomeKind.readyPlan) {
      final json = planToJson(plan);
      if (!plan.steps.every((s) => _chatTools.contains(s.tool))) {
        return (plan: json, status: 'not_available_in_chat', text: 'That action is not available from chat.');
      }
      try {
        startPlanRun(nlu);
      } on StateError catch (e) {
        return (plan: json, status: 'failed', text: e.message);
      }
      return (
        plan: json,
        status: 'started',
        text: 'Done with the built-in rules: ${nlu.understoodAs ?? plan.goal}. '
            'The language model is not on this server.',
      );
    }
    if (plan != null && nlu.kind == NluOutcomeKind.needsReviewBeforeSending) {
      return (
        plan: planToJson(plan),
        status: 'needs_review',
        text: 'This needs your review before it runs, so chat will not run it.',
      );
    }
    final device = nlu.targetDevice?.name;
    switch (nlu.kind) {
      case NluOutcomeKind.targetOffline:
        final name = device ?? 'That computer';
        return (
          plan: _noPlan(text, device: name),
          status: 'target_offline',
          text: '$name is offline, so it cannot run this now.',
        );
      case NluOutcomeKind.needsDeviceChoice:
        return (
          plan: _noPlan(text),
          status: 'needs_device_choice',
          text: 'Pick a computer in Devices first, then ask again.',
        );
      default:
        return (plan: _noPlan(text), status: 'not_understood', text: serverText);
    }
  }

  /// Launch an ExecutionPlan through the real Dart ExecutionEngine DAG scheduler.
  RunRecord startPlanRun(NluResult nlu) {
    final plan = nlu.plan!;
    final target = nlu.targetDevice ?? selectedTargetDevice;
    if (target == null) {
      throw StateError('No device is signed in to run this command on.');
    }
    final runId = 'r_${(runs.length + 414).toString().padLeft(4, '0')}';

    final stepStates = plan.steps
        .map((s) => EngineStepState(
              id: s.id,
              title: s.title,
              tool: s.tool,
              subtitle: 'Not started',
            ))
        .toList();

    final trashSteps = plan.steps
        .where((s) => s.tool == 'fs.trash' || s.tool == 'fs.delete')
        .toList();
    final trashStep = trashSteps.isEmpty ? null : trashSteps.first;
    final trashFolder = trashStep?.args['folder']?.toString() ?? '';

    final record = RunRecord(
      runId: runId,
      commandText: nlu.commandText,
      deviceId: target.id,
      deviceName: target.name,
      sentFrom: isPhoneMode ? 'This phone' : _thisComputerLabel,
      startedLabel: 'Just now',
      timeAgo: 'now',
      groupDay: 'TODAY',
      status: RunBadgeStatus.running,
      steps: stepStates,
      understoodAs: nlu.understoodAs,
      progress: 0.1,
      isRemote: !target.isThisDevice,
      signedNote: 'Started just now. Signed by this device.',
      expiresNote: 'Run $runId · expires in 5 min',
      approval: trashStep != null
          ? ApprovalRequest(
              approvalId: 'apr_$runId',
              runId: runId,
              stepId: trashStep.id,
              tool: 'fs.trash',
              deviceName: target.name,
              headline: '${target.name} wants to move files to the Trash',
              folder: trashFolder,
              sizeSummary: '',
              fromSummary: 'Your command, just now',
              includes: const [],
              extraCount: 0,
              expiresAt: DateTime.now().add(const Duration(minutes: 5)),
              argsHash: ExecutionEngine.computeArgsHash({'folder': trashFolder}),
            )
          : null,
    );

    runs.insert(0, record);
    final engine = ExecutionEngine(registry: _buildToolRegistry(target));
    _engines[runId] = engine;
    notifyListeners();

    unawaited(_executeRecord(record, plan, target, engine));
    return record;
  }

  Future<void> _executeRecord(
    RunRecord record,
    ExecutionPlan plan,
    DeviceInfo target,
    ExecutionEngine engine,
  ) async {
    final ok = await engine.runPlan(
      runId: record.runId,
      plan: plan,
      stepStates: record.steps,
      remoteCommandsAllowed:
          target.isThisDevice ? true : (target.acceptsRemoteCommands && !pauseAllRemote),
      allowAlwaysOpenApps: alwaysAllowRules.isNotEmpty,
      allowedFolders: target.allowedFolders,
      isCancelled: () => _cancelledRunIds.contains(record.runId),
      onStepUpdate: () {
        final total = record.steps.length;
        final doneCount = record.steps
            .where((s) =>
                s.status == StepStatus.succeeded ||
                s.status == StepStatus.failed ||
                s.status == StepStatus.skipped)
            .length;
        record.progress = total == 0 ? 1.0 : (doneCount / total).clamp(0.15, 1.0);

        if (record.steps.any((s) => s.status == StepStatus.waitingApproval)) {
          record.status = RunBadgeStatus.needsYou;
          record.timeAgo = 'now';
        } else if (record.steps.any((s) => s.status == StepStatus.failed)) {
          record.status = RunBadgeStatus.failed;
        } else if (record.steps.every((s) =>
            s.status == StepStatus.succeeded || s.status == StepStatus.skipped)) {
          final anySkippedDenied = record.steps.any(
            (s) => s.error == 'approval denied',
          );
          record.status =
              anySkippedDenied ? RunBadgeStatus.denied : RunBadgeStatus.done;
          record.progress = 1.0;
        } else {
          record.status = RunBadgeStatus.running;
        }
        notifyListeners();
      },
    );

    if (ok) {
      record.status = RunBadgeStatus.done;
      record.progress = 1.0;
    } else if (record.steps.any((s) => s.error == 'approval denied')) {
      record.status = RunBadgeStatus.denied;
    } else if (_cancelledRunIds.contains(record.runId)) {
      record.status = RunBadgeStatus.failed;
    }
    notifyListeners();
  }

  RunRecord recordAnswerRun(NluResult nlu) {
    final runId = 'r_${(runs.length + 414).toString().padLeft(4, '0')}';
    final record = RunRecord(
      runId: runId,
      commandText: nlu.commandText,
      deviceId: 'backend',
      deviceName: 'Answer from a search',
      sentFrom: isPhoneMode ? 'This phone' : _thisComputerLabel,
      startedLabel: 'Just now',
      timeAgo: 'now',
      groupDay: 'TODAY',
      status: RunBadgeStatus.answer,
      answer: nlu.answerPayload,
      understoodAs: nlu.understoodAs,
      steps: [
        EngineStepState(
          id: 's1',
          title: 'Search chosen sites',
          tool: 'web.search',
          status: StepStatus.succeeded,
          subtitle: 'Done in 0.4 s',
        ),
        EngineStepState(
          id: 's2',
          title: 'Extract answer',
          tool: 'answer.extract',
          status: StepStatus.succeeded,
          subtitle: nlu.answerPayload?.answer,
        ),
      ],
    );
    runs.insert(0, record);
    notifyListeners();
    return record;
  }

  void approveRunStep(String runId, String stepId) {
    final idx = runs.indexWhere((r) => r.runId == runId);
    if (idx == -1) return;
    final r = runs[idx];
    // If this run was a seeded static run (not currently suspended in engine), update directly:
    final step = r.steps.firstWhere((s) => s.id == stepId);
    _engines[runId]?.resolveApproval(runId, stepId, true);
    if (step.status == StepStatus.waitingApproval) {
      step.status = StepStatus.succeeded;
      step.subtitle = 'Approved & done in 0.6 s';
      for (final s in r.steps) {
        if (s.status == StepStatus.pending) {
          s.status = StepStatus.succeeded;
          s.subtitle = 'Done in 0.2 s';
        }
      }
      r.status = RunBadgeStatus.done;
      r.progress = 1.0;
    }
    pendingComputerApproval = null;
    notifyListeners();
  }

  void denyRunStep(String runId, String stepId) {
    final idx = runs.indexWhere((r) => r.runId == runId);
    if (idx == -1) return;
    final r = runs[idx];
    _engines[runId]?.resolveApproval(runId, stepId, false);
    final step = r.steps.firstWhere((s) => s.id == stepId);
    step.status = StepStatus.skipped;
    step.subtitle = 'Denied by you';
    step.error = 'approval denied';
    for (final s in r.steps) {
      if (s.status == StepStatus.pending) {
        s.status = StepStatus.skipped;
        s.subtitle = 'Skipped';
      }
    }
    r.status = RunBadgeStatus.denied;
    pendingComputerApproval = null;
    notifyListeners();
  }

  void stopRun(String runId) {
    _cancelledRunIds.add(runId);
    final idx = runs.indexWhere((r) => r.runId == runId);
    if (idx != -1) {
      final r = runs[idx];
      for (final s in r.steps) {
        if (s.status == StepStatus.running ||
            s.status == StepStatus.pending ||
            s.status == StepStatus.waitingApproval) {
          s.status = StepStatus.cancelled;
          s.subtitle = 'Stopped by user';
        }
      }
      r.status = RunBadgeStatus.failed;
      _engines[runId]?.resolveApproval(runId, r.approval?.stepId ?? 's2', false);
    }
    notifyListeners();
  }

  // Device management
  void addAliasToDevice(String deviceId, String alias) {
    final clean = alias.trim();
    if (clean.isEmpty) return;
    final d = devices.firstWhere((e) => e.id == deviceId);
    if (!d.aliases.contains(clean)) {
      d.aliases = [...d.aliases, clean];
      notifyListeners();
    }
  }

  void removeDevice(String deviceId) {
    devices.removeWhere((d) => d.id == deviceId);
    notifyListeners();
    final token = sessionToken;
    if (token != null) {
      unawaited(_removeOnServer(token, deviceId));
    }
  }

  Future<void> _removeOnServer(String token, String deviceId) async {
    try {
      await api.removeDevice(token: token, deviceId: deviceId);
      if (deviceId == thisDeviceId && sessionToken == token) {
        // This device removed itself, which ended its own login. Sign out here and do not register again.
        _showWelcome(notice: 'This device was removed from your account. Sign in again to use MindSync here.');
        unawaited(_clearSavedSession());
        return;
      }
    } catch (_) {
      // Bring back what the server still has, so the list matches it.
    }
    await syncDevices();
  }

  /// Asks the server for the newest build. Quiet on failure: a missing notice is better than an error.
  /// Asks the server for the newest version. A failed check (the server may still be waking up)
  /// is retried a few times, and Settings checks again each time it opens.
  Future<void> checkForUpdate() async {
    if (_checkingUpdate) return;
    _checkingUpdate = true;
    _updateRetry?.cancel();
    var failed = false;
    try {
      final latest = await api.checkAppUpdate(updatePlatformName());
      availableUpdate =
          (latest != null && isNewerVersion(latest.version, kAppVersion)) ? latest : null;
      _updateAttempts = 0;
    } catch (_) {
      availableUpdate = null;
      failed = true;
    } finally {
      _checkingUpdate = false;
    }
    notifyListeners();
    if (failed && ++_updateAttempts <= 3) {
      _updateRetry = Timer(const Duration(seconds: 30), () => unawaited(checkForUpdate()));
    }
  }

  bool _checkingUpdate = false;
  int _updateAttempts = 0;
  Timer? _updateRetry;
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _updateRetry?.cancel();
    super.dispose();
  }

  /// Lists the drives of a computer on this account ([op] "drives") or one folder on it.
  /// Errors come back as ApiException with the reason to show.
  Future<Map<String, dynamic>> remoteFiles({
    required String deviceId,
    required String op,
    String path = '',
  }) async {
    final token = sessionToken;
    if (token == null) throw ApiException(401, 'Sign in again to browse files.');
    final reply = await api.deviceFiles(token: token, deviceId: deviceId, op: op, path: path);
    if (op == 'list') {
      final folder = reply['path'] is String ? reply['path'] as String : path;
      _listings[deviceId] = (path: folder, entries: _fileRowsFrom(reply['entries'], folder));
    }
    return reply;
  }

  /// The listed entries as rows for the Files screen. An entry's id is its full path on the computer,
  /// which is how a download finds the file.
  static List<FileEntry> _fileRowsFrom(Object? raw, String folder) {
    final base = folder.replaceAll(RegExp(r'[\\/]+$'), '');
    return [
      for (final e in raw is List ? raw.whereType<Map>() : const <Map>[])
        () {
          final name = '${e['name'] ?? ''}';
          final isFolder = e['is_dir'] == true;
          final size = (e['size'] as num?)?.toInt() ?? 0;
          final modified = '${e['modified'] ?? ''}';
          final date = modified.length >= 10 ? modified.substring(0, 10) : modified;
          return FileEntry(
            id: '$base\\$name',
            name: name,
            isFolder: isFolder,
            metaText: isFolder ? 'Folder · $date' : '${_sizeLabel(size)} · $date',
            dateLabel: date,
            sizeBytes: isFolder ? 0 : size,
          );
        }(),
    ];
  }

  static String _sizeLabel(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  /// Applies a device list pushed by the server over the live connection.
  void applyDeviceSnapshot(List<dynamic> raw) {
    final remote = [
      for (final item in raw)
        if (item is Map<String, dynamic>) RemoteDevice.fromJson(item),
    ];
    _applyRemoteDevices(remote, thisDeviceId ?? '');
    devicesNotice = null;
    notifyListeners();
  }

  /// Registers this install on the account if needed, then loads every device on the account.
  /// A failure does not throw. It is kept in [devicesNotice] for the devices screens to show, and the list
  /// stays as it was. The next sign-in, or opening the devices screen, tries again.
  Future<void> syncDevices() async {
    final token = sessionToken;
    if (token == null) return;
    try {
      final prefs = await _prefs;
      var myId = prefs.getString(_deviceIdKey);
      var remote = await api.listDevices(token);
      if (myId == null || !remote.any((d) => d.id == myId)) {
        final phone = Platform.isAndroid || Platform.isIOS;
        final mine = await api.registerDevice(
          token: token,
          name: _thisDeviceName(),
          platform: _platformKey(),
          roles: phone ? const ['controller'] : const ['controller', 'target'],
        );
        myId = mine.id;
        await prefs.setString(_deviceIdKey, myId);
        remote = await api.listDevices(token);
      }
      thisDeviceId = myId;
      _applyRemoteDevices(remote, myId);
      devicesNotice = null;
      // Every device keeps its connection open: the server shows it online and pushes device changes.
      _remoteAgent?.start(token, myId);
    } on ApiException catch (e) {
      if (e.statusCode == 401) {
        // The server no longer accepts this login: it was signed out or removed.
        _sessionEnded();
        return;
      }
      devicesNotice = 'Could not load your devices: ${e.message}';
    } catch (_) {
      devicesNotice = 'Could not load your devices. Check your internet connection.';
    }
    notifyListeners();
  }

  /// Approves a waiting device. Only an active device of this account can do it.
  /// Returns an error message to show, or null when it is approved.
  Future<String?> approvePendingDevice(String deviceId) async {
    final token = sessionToken;
    final prefs = await _prefs;
    final myId = prefs.getString(_deviceIdKey);
    if (token == null || myId == null) return 'This computer is not signed in yet.';
    try {
      await api.approveDevice(token: token, deviceId: deviceId, approverDeviceId: myId);
      await syncDevices();
      return null;
    } on ApiException catch (e) {
      return e.message;
    } catch (_) {
      return 'Could not reach the MindSync server. Check your internet connection.';
    }
  }

  void _applyRemoteDevices(List<RemoteDevice> remote, String myId) {
    final before = {for (final d in devices) d.id: d};
    pendingDevices = remote.where((d) => d.status == 'pending').toList();
    devices
      ..clear()
      ..addAll(remote.where((d) => d.status == 'active').map((d) {
        final old = before[d.id];
        final mine = d.id == myId;
        return DeviceInfo(
          id: d.id,
          name: d.name,
          platformLabel: _platformLabel(d.platform),
          kind: _deviceKindFor(d.platform),
          online: d.online || mine,
          lastSeen: mine ? 'This device' : (d.online ? 'Online' : 'Offline'),
          isThisDevice: mine,
          acceptsRemoteCommands: mine || (old?.acceptsRemoteCommands ?? false),
          aliases: old?.aliases ?? const [],
          allowedFolders: mine
              ? List.from(allowedComputerFolders)
              : (old?.allowedFolders ?? const ['Documents']),
          openAppsPolicy: old?.openAppsPolicy ?? 'Allowed',
          deleteFilesPolicy: old?.deleteFilesPolicy ?? 'Asks you',
          canSeeFileNames: old?.canSeeFileNames ?? true,
          canTakeFiles: old?.canTakeFiles ?? false,
          canReceiveFiles: old?.canReceiveFiles ?? true,
        );
      }));
  }

  String _thisDeviceName() {
    if (currentDeviceName.trim().isNotEmpty) {
      final name = currentDeviceName.trim();
      return name.length > 60 ? name.substring(0, 60) : name;
    }
    // Phones report "localhost" as their host name, which says nothing useful.
    if (Platform.isAndroid) return 'Android phone';
    if (Platform.isIOS) return 'iPhone';
    final host = Platform.localHostname.trim();
    if (host.isEmpty) return 'This computer';
    return host.length > 60 ? host.substring(0, 60) : host;
  }

  static String _platformKey() {
    if (Platform.isWindows) return 'windows';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS) return 'ios';
    return 'linux';
  }

  static String _platformLabel(String platform) => switch (platform) {
        'windows' => 'Windows',
        'macos' => 'macOS',
        'linux' => 'Linux',
        'android' => 'Android',
        'ios' => 'iPhone',
        _ => 'Device',
      };

  static DeviceKind _deviceKindFor(String platform) => switch (platform) {
        'android' || 'ios' => DeviceKind.phone,
        'macos' => DeviceKind.macos,
        'linux' => DeviceKind.linux,
        _ => DeviceKind.windows,
      };

  void addAllowedFolder(String folder) {
    final clean = folder.trim();
    if (clean.isNotEmpty && !allowedComputerFolders.contains(clean)) {
      allowedComputerFolders.add(clean);
      for (final d in devices) {
        if (d.isThisDevice) {
          d.allowedFolders = List.from(allowedComputerFolders);
        }
      }
      notifyListeners();
    }
  }

  // Teach Once mutations
  void saveTaughtPhrase({
    String? existingId,
    required String phrase,
    required String actionId,
    required String actionLabel,
    required String entityLabel,
    required String entityValue,
  }) {
    final summary = actionId == 'call_contact'
        ? 'Call $entityValue'
        : actionId == 'send_message'
            ? 'Send a message to $entityValue'
            : 'Open $entityValue';
    if (existingId != null) {
      final idx = phrases.indexWhere((p) => p.id == existingId);
      if (idx != -1) {
        phrases[idx]
          ..phrase = phrase
          ..actionId = actionId
          ..actionSummary = summary
          ..entityLabel = entityLabel
          ..entityValue = entityValue;
        notifyListeners();
        return;
      }
    }
    phrases.insert(
      0,
      TaughtPhrase(
        id: 'tp_${DateTime.now().millisecondsSinceEpoch}',
        phrase: phrase,
        actionId: actionId,
        actionSummary: summary,
        entityLabel: entityLabel,
        entityValue: entityValue,
        addedLabel: 'Today',
      ),
    );
    notifyListeners();
  }

  void forgetPhrase(String id) {
    phrases.removeWhere((p) => p.id == id);
    notifyListeners();
  }

  void saveRoutine({
    String? existingId,
    required String name,
    required List<String> steps,
    required String runsOn,
  }) {
    if (existingId != null) {
      final idx = routines.indexWhere((r) => r.id == existingId);
      if (idx != -1) {
        routines[idx]
          ..name = name
          ..steps = List.from(steps)
          ..runsOn = runsOn;
      }
    } else {
      routines.add(
        TaughtRoutine(
          id: 'rt_${DateTime.now().millisecondsSinceEpoch}',
          name: name,
          steps: List.from(steps),
          runsOn: runsOn,
        ),
      );
    }
    final pIdx = phrases.indexWhere((p) => p.isRoutine && p.phrase == name);
    if (pIdx != -1) {
      phrases[pIdx].stepsCount = steps.length;
      phrases[pIdx].actionSummary = 'Routine · ${steps.length} steps';
    }
    notifyListeners();
  }

  void setDeviceDefault(String actionType, String deviceName) {
    final idx = defaults.indexWhere((d) => d.actionType == actionType);
    if (idx != -1) {
      defaults[idx].deviceName = deviceName;
    } else {
      defaults.add(DeviceDefault(
        id: 'df_${DateTime.now().millisecondsSinceEpoch}',
        actionType: actionType,
        deviceName: deviceName,
      ));
    }
    notifyListeners();
  }

  void removeAlwaysAllowRule(String id) {
    alwaysAllowRules.removeWhere((r) => r.id == id);
    notifyListeners();
  }

  // Files & Transfers
  /// How to start each real download again (see [retryTransfer]). Keyed by job; simulated jobs have none.
  final Map<FileTransferJob, Future<void> Function()> _restarts = {};

  /// The rows the Files screen shows for a computer's folder. Only a folder that was really listed
  /// (from the remote files screen) is shown, and only when its path ends with [path]; nothing is invented.
  List<FileEntry> getFilesForDevice(String deviceId, List<String> path) {
    final listing = _listings[deviceId];
    if (listing == null || path.isEmpty) return const [];
    final folder = listing.path.replaceAll(RegExp(r'[\\/]+$'), '').toLowerCase();
    final wanted = '\\${path.join('\\')}'.toLowerCase();
    return folder.endsWith(wanted) ? listing.entries : const [];
  }

  /// Starts one transfer per file. Without [chunkFetcher] and [downloadSink] a transfer shows the
  /// simulated progress it always has. With both, each file is really downloaded in pieces from
  /// the computer (see [downloadInChunks]). The returned future completes once those real
  /// downloads have finished, failed or been cancelled; it completes at once for simulated ones.
  Future<void> startFileTransfers({
    required List<FileEntry> files,
    required String sourceDeviceName,
    required String destDeviceName,
    ChunkFetcher Function(FileEntry file)? chunkFetcher,
    DownloadSink? downloadSink,
  }) async {
    final source = _remoteComputerNamed(sourceDeviceName);
    final toThisDevice = _isThisDeviceName(destDeviceName);
    final running = <Future<void>>[];
    for (final f in files) {
      // A file on a real computer that is online, sent to this device, is downloaded for real.
      // Anything else (a demo entry, an offline computer, another device) keeps the simulated progress.
      final ChunkFetcher? fetch = chunkFetcher != null
          ? chunkFetcher(f)
          : (source != null && source.online && toThisDevice && _isComputerPath(f.id)
              ? _remoteChunkFetcher(source.id, f.id)
              : null);
      final job = FileTransferJob(
        id: 'tx_${DateTime.now().millisecondsSinceEpoch}_${f.id}',
        fileName: f.name,
        sourceDeviceName: sourceDeviceName,
        destDeviceName: destDeviceName,
        totalLabel: f.metaText.split(' · ').first,
        transferredLabel: '0%',
        progress: fetch != null ? 0 : 0.12,
      );
      transfers.insert(0, job);
      if (fetch != null) {
        final sink = downloadSink ?? _downloadSink ?? defaultDownloadSink();
        _restarts[job] = () => _runRealTransfer(job, f.name, fetch, sink);
        running.add(_runRealTransfer(job, f.name, fetch, sink));
        continue;
      }
      Timer.periodic(const Duration(milliseconds: 350), (timer) {
        if (job.cancelled || job.completed) {
          timer.cancel();
          return;
        }
        job.progress = (job.progress + 0.22).clamp(0.0, 1.0);
        if (job.progress >= 1.0) {
          job.completed = true;
          job.transferredLabel = 'done';
          timer.cancel();
        } else {
          final pct = (job.progress * 100).round();
          job.transferredLabel = '$pct%';
        }
        notifyListeners();
      });
    }
    notifyListeners();
    await Future.wait(running);
  }

  /// Downloads one file in pieces into [sink]. Cancelling the job stops it at the next piece.
  Future<void> _runRealTransfer(FileTransferJob job, String name, ChunkFetcher fetch, DownloadSink sink) async {
    try {
      final where = await downloadInChunks(
        name: name,
        fetchChunk: (offset) {
          if (job.cancelled) throw const DownloadCancelled();
          return fetch(offset);
        },
        sink: sink,
        isCancelled: () => job.cancelled,
        onProgress: (done, total) {
          job.progress = total <= 0 ? 1.0 : (done / total).clamp(0.0, 1.0).toDouble();
          job.transferredLabel = '${(job.progress * 100).round()}%';
          _notifyIfAlive();
        },
      );
      job.savedPath = where;
      job.progress = 1.0;
      job.completed = true;
      job.transferredLabel = 'done';
    } on DownloadCancelled {
      // cancelActiveTransfers has already removed the job; its temp file is discarded.
    } catch (e) {
      job.error = e.toString();
      job.transferredLabel = 'failed';
    }
    _notifyIfAlive();
  }

  void _notifyIfAlive() {
    if (!_disposed) notifyListeners();
  }

  /// The computer with this name on the account, when it is a real one (not this device, not a phone).
  DeviceInfo? _remoteComputerNamed(String name) {
    for (final d in devices) {
      if (d.name == name && !d.isThisDevice && !d.isPhone) return d;
    }
    return null;
  }

  /// The Download button names this device "This phone"; a computer's own name also means this device.
  bool _isThisDeviceName(String name) =>
      name == 'This phone' || (currentDeviceName.isNotEmpty && name == currentDeviceName);

  static final RegExp _windowsPath = RegExp(r'^[A-Za-z]:[\\/]');

  /// A file listed from a computer has its full path (for example C:\Users\me\Documents\a.pdf) as its id.
  static bool _isComputerPath(String id) => _windowsPath.hasMatch(id);

  /// Downloads one piece of [path] from [deviceId] through a file request. The computer answers its own piece.
  ChunkFetcher _remoteChunkFetcher(String deviceId, String path) =>
      (offset) => _runFileRequest(deviceId, 'read', {'path': path, 'offset': offset, 'length': chunkBytes});

  /// Asks [deviceId] to run [op] and waits for the answer. A refused or failed request throws a
  /// [RemoteFileError] with the reason to show; an offline computer is refused by the server (409).
  Future<Map<String, dynamic>> _runFileRequest(String deviceId, String op, Map<String, dynamic> payload) async {
    final token = sessionToken;
    if (token == null) throw RemoteFileError('Sign in again to download files.');
    final ticket = await api.createFileRequest(token: token, deviceId: deviceId, op: op, payload: payload);
    final deadline = DateTime.now().add(const Duration(minutes: 3));
    while (true) {
      await Future<void>.delayed(fileRequestPollInterval);
      final status = await api.fileRequestStatus(token: token, requestId: ticket.requestId);
      if (status.status == 'completed') return status.result ?? const <String, dynamic>{};
      if (status.status == 'failed') {
        throw RemoteFileError(status.error ?? 'The computer could not send that.');
      }
      if (DateTime.now().isAfter(deadline)) {
        throw RemoteFileError('The computer did not answer in time.');
      }
    }
  }

  // Security alerts. The server's list and queue feed [inbox]; read and "That was me" go back to the server.

  /// Loads the account's security alerts into [inbox], newest first.
  Future<void> syncSecurityNotifications() async {
    final token = sessionToken;
    if (token == null) return;
    final page = await api.securityNotifications(token: token);
    inbox.loadSecurityHistory(page.items);
    notifyListeners();
  }

  /// Takes what the server queued for this device, and any "That was me" tapped on a system notification
  /// while the app was closed. A new alert is kept as it arrives, and the server is told it was delivered.
  /// With [appInForeground] false it is also raised as a system notification.
  Future<void> checkPendingSecurityNotifications({bool appInForeground = true}) async {
    final token = sessionToken;
    if (token == null) return;
    for (final id in await _alertNotifier?.takePendingAcks() ?? const <String>[]) {
      try {
        await acknowledgeSecurityNotification(id);
      } catch (_) {
        // The alert stays unconfirmed on the server; the next sync can show it again.
      }
    }
    final items = await api.pendingSecurityNotifications(token: token);
    for (final item in items) {
      final arrival = inbox.receive(item, appInForeground: appInForeground);
      if (arrival == SecurityArrival.inApp || arrival == SecurityArrival.background) {
        try {
          await api.deliverSecurityNotification(token: token, id: item.id);
        } catch (_) {}
      }
      if (arrival == SecurityArrival.background) await _alertNotifier?.show(item);
    }
    notifyListeners();
  }

  /// Marks one alert read here at once, then on the server.
  Future<void> markSecurityNotificationRead(String id) async {
    inbox.markSecurityRead(id, DateTime.now());
    notifyListeners();
    final token = sessionToken;
    if (token == null) return;
    inbox.upsertSecurity(await api.readSecurityNotification(token: token, id: id));
    notifyListeners();
  }

  Future<void> markAllSecurityNotificationsRead() async {
    inbox.markAllSecurityRead(DateTime.now());
    notifyListeners();
    final token = sessionToken;
    if (token == null) return;
    await api.readAllSecurityNotifications(token);
  }

  /// "That was me": clears the system notification and confirms the alert on the server.
  Future<void> acknowledgeSecurityNotification(String id) async {
    final token = sessionToken;
    if (token == null) return;
    await _alertNotifier?.cancel(id);
    inbox.upsertSecurity(await api.acknowledgeSecurityNotification(token: token, id: id));
    notifyListeners();
  }

  /// A notification button tapped while the app is open.
  Future<void> _onNotificationAction(String id, String action) async {
    if (action != 'ack') return;
    try {
      await acknowledgeSecurityNotification(id);
    } catch (_) {
      // Still unconfirmed on the server; the next sync can confirm it.
    }
  }

  void cancelActiveTransfers() {
    for (final t in transfers) {
      if (!t.completed) {
        t.cancelled = true;
      }
    }
    transfers.removeWhere((t) => t.cancelled);
    notifyListeners();
  }

  /// Stops one transfer that is still running. Its row stays, marked cancelled; nothing is kept.
  void cancelTransfer(FileTransferJob job) {
    if (job.completed || job.cancelled || job.error != null) return;
    job.cancelled = true;
    notifyListeners();
  }

  /// Starts a failed real download again from the beginning, on the same row. Does nothing for other jobs.
  Future<void> retryTransfer(FileTransferJob job) async {
    final restart = _restarts[job];
    if (restart == null || job.error == null || job.completed || job.cancelled) return;
    job.error = null;
    job.progress = 0;
    job.transferredLabel = '0%';
    notifyListeners();
    await restart();
  }
}
