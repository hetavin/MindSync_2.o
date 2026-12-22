import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import '../engine/chat_turn.dart';
import '../services/app_update.dart';
import 'notification_inbox.dart';

/// A failure the user can read. [statusCode] is 0 when no usable answer came back: a timeout, a dropped
/// connection, or a reply that could not be read.
class ApiException implements Exception {
  ApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => message;
}

/// What the server returns once a new account's email code is entered: the first session and
/// the recovery codes. The codes are shown once and never again.
class SignUpSession {
  const SignUpSession({
    required this.token,
    required this.recoveryCodes,
  });

  final String token;
  final List<String> recoveryCodes;
}

/// A device on the account, as the server reports it.
class RemoteDevice {
  const RemoteDevice({
    required this.id,
    required this.name,
    required this.platform,
    required this.roles,
    required this.status,
    this.online = false,
  });

  factory RemoteDevice.fromJson(Map<String, dynamic> json) => RemoteDevice(
        id: json['device_id'] as String? ?? '',
        name: json['name'] as String? ?? 'Device',
        platform: json['platform'] as String? ?? '',
        roles: (json['roles'] as List<dynamic>? ?? const []).cast<String>(),
        status: json['status'] as String? ?? 'pending',
        online: json['online'] as bool? ?? false,
      );

  final String id;
  final String name;
  /// windows, macos, linux, android or ios.
  final String platform;
  /// controller and/or target.
  final List<String> roles;
  /// active, or pending until an active device approves it.
  final String status;
  /// True while the computer has MindSync open and connected.
  final bool online;
}

/// Where one file request stands. [status] is pending, processing, completed or failed.
class FileRequestStatus {
  const FileRequestStatus({
    required this.requestId,
    required this.status,
    this.op = '',
    this.result,
    this.error,
  });

  factory FileRequestStatus.fromJson(Map<String, dynamic> json) => FileRequestStatus(
        requestId: json['request_id'] as String? ?? '',
        status: json['status'] as String? ?? 'pending',
        op: json['op'] as String? ?? '',
        result: json['result'] is Map ? Map<String, dynamic>.from(json['result'] as Map) : null,
        error: json['error'] as String?,
      );

  final String requestId;
  final String status;
  final String op;

  /// The answer of a completed request (for "read": one piece of the file).
  final Map<String, dynamic>? result;

  /// Why a failed request failed, as the computer or the server put it.
  final String? error;

  bool get isFinished => status == 'completed' || status == 'failed';
}

/// A request a polling computer has been handed to answer.
class ClaimedFileRequest {
  const ClaimedFileRequest({
    required this.requestId,
    required this.requesterDeviceId,
    required this.op,
    required this.payload,
  });

  factory ClaimedFileRequest.fromJson(Map<String, dynamic> json) => ClaimedFileRequest(
        requestId: json['request_id'] as String? ?? '',
        requesterDeviceId: json['requester_device_id'] as String? ?? '',
        op: json['op'] as String? ?? '',
        payload: json['payload'] is Map ? Map<String, dynamic>.from(json['payload'] as Map) : const {},
      );

  final String requestId;
  final String requesterDeviceId;
  final String op;
  final Map<String, dynamic> payload;
}

/// One page of the account's security alerts, newest first.
class SecurityNotificationPage {
  const SecurityNotificationPage({
    required this.items,
    required this.total,
    required this.unreadCount,
  });

  factory SecurityNotificationPage.fromJson(Map<String, dynamic> json) => SecurityNotificationPage(
        items: _notificationsFrom(json['notifications']),
        total: (json['total'] as num?)?.toInt() ?? 0,
        unreadCount: (json['unread_count'] as num?)?.toInt() ?? 0,
      );

  final List<SecurityNotificationItem> items;
  final int total;
  final int unreadCount;
}

List<SecurityNotificationItem> _notificationsFrom(Object? value) => value is List
    ? [
        for (final item in value)
          if (item is Map) SecurityNotificationItem.fromJson(Map<String, dynamic>.from(item)),
      ]
    : const [];

SecurityNotificationItem _notificationOf(Object? wrapped) {
  final raw = wrapped is Map ? wrapped['notification'] : null;
  if (raw is! Map) throw ApiException(0, 'The server sent an unreadable security alert.');
  return SecurityNotificationItem.fromJson(Map<String, dynamic>.from(raw));
}

List<Map<String, dynamic>> _mapsFrom(Object? value) =>
    value is List ? value.whereType<Map<String, dynamic>>().toList() : const [];

/// Client for the MindSync backend.
///
/// The base URL comes from `--dart-define=MINDSYNC_API_URL=...` and defaults to
/// the hosted server. Point it at a local server for development.
class MindSyncApi {
  MindSyncApi({http.Client? client, String? baseUrl})
      : _client = client ?? http.Client(),
        baseUrl = baseUrl ??
            const String.fromEnvironment(
              'MINDSYNC_API_URL',
              defaultValue: 'https://mindsync-2-o.onrender.com',
            );

  final http.Client _client;
  final String baseUrl;

  /// Free hosting puts the server to sleep when idle. Waking it can take about a minute.
  static const Duration _timeout = Duration(seconds: 90);

  /// Step 1 of sign-up. The server emails a code if the address is new. It answers the same way either
  /// way, so the app cannot tell whether the address already has an account.
  Future<void> signUp({required String email, required String password}) async {
    await _post('/v1/auth/signup', {'email': email, 'password': password});
  }

  /// Step 2 of sign-up: the password from step 1 and the emailed code. Creates the account and signs in.
  Future<SignUpSession> verifySignUp({
    required String email,
    required String password,
    required String code,
  }) async {
    final data = await _post('/v1/auth/signup/verify', {'email': email, 'password': password, 'code': code});
    final token = data['token'];
    if (token is! String || token.isEmpty) {
      throw ApiException(0, 'The server did not return a session. Try again.');
    }
    return SignUpSession(
      token: token,
      recoveryCodes: (data['recovery_codes'] as List<dynamic>? ?? const []).cast<String>(),
    );
  }

  /// Emails the sign-up code again. Needs the password from step 1.
  Future<void> resendSignUpCode({required String email, required String password}) async {
    await _post('/v1/auth/signup/resend', {'email': email, 'password': password});
  }

  /// For an account whose email is not verified yet: checks the password and emails a new 6-digit code.
  Future<void> sendCode({required String email, required String password}) async {
    await _post('/v1/auth/code/send', {'email': email, 'password': password});
  }

  /// Emails a password reset code if the address has an account. The answer is the same either way.
  Future<void> requestPasswordReset({required String email}) async {
    await _post('/v1/auth/password/forgot', {'email': email});
  }

  /// Sets a new password with the emailed code (or a recovery code). Ends every session of the account.
  Future<void> resetPassword({
    required String email,
    required String code,
    required String newPassword,
  }) async {
    await _post('/v1/auth/password/reset', {'email': email, 'code': code, 'new_password': newPassword});
  }

  /// Signs in with the password. A verified email signs in with the password alone. An email that is not
  /// verified yet gets a 403 and a 6-digit code by email; call again with the password and that code to finish.
  /// Recovery codes are not accepted for sign-in. Returns a session token.
  Future<String> signIn({
    required String email,
    required String password,
    String code = '',
  }) async {
    final data = await _post('/v1/auth/signin', {
      'email': email,
      'password': password,
      'code': code,
    });
    final token = data['token'];
    if (token is! String || token.isEmpty) {
      throw ApiException(0, 'The server did not return a session. Try again.');
    }
    return token;
  }

  /// The newest released build for [platform], or null when the server has none set.
  Future<AppUpdate?> checkAppUpdate(String platform) async {
    final data = await _get('/v1/app/update?platform=${Uri.encodeQueryComponent(platform)}');
    final latest = data['latest'] as String?;
    if (latest == null || latest.isEmpty) return null;
    return AppUpdate(version: latest, downloadUrl: data['download_url'] as String?);
  }

  /// Every device on the account, active and pending.
  Future<List<RemoteDevice>> listDevices(String token) async {
    final response = await _send(
      () => _client.get(
        Uri.parse('$baseUrl/v1/devices'),
        headers: {'Authorization': 'Bearer $token'},
      ),
    );
    final data = _decodeAny(response);
    if (data is! List) return const [];
    return data
        .whereType<Map<String, dynamic>>()
        .map(RemoteDevice.fromJson)
        .toList();
  }

  /// Adds this install to the account. The first device is active at once; later ones wait for approval.
  Future<RemoteDevice> registerDevice({
    required String token,
    required String name,
    required String platform,
    required List<String> roles,
  }) async {
    final data = await _post(
      '/v1/devices',
      {'name': name, 'platform': platform, 'roles': roles},
      token: token,
    );
    return RemoteDevice.fromJson(data);
  }

  /// Approves a pending device. [approverDeviceId] must be an active device of this account.
  Future<RemoteDevice> approveDevice({
    required String token,
    required String deviceId,
    required String approverDeviceId,
  }) async {
    final data = await _post(
      '/v1/devices/$deviceId/approve',
      {'approver_device_id': approverDeviceId},
      token: token,
    );
    return RemoteDevice.fromJson(data);
  }

  /// Lists the drives of a computer ([op] "drives") or one folder on it ([op] "list" with [path]).
  Future<Map<String, dynamic>> deviceFiles({
    required String token,
    required String deviceId,
    required String op,
    String path = '',
  }) =>
      _post('/v1/devices/$deviceId/files', {'op': op, 'path': path}, token: token);

  Future<void> removeDevice({required String token, required String deviceId}) async {
    final response = await _send(
      () => _client.delete(
        Uri.parse('$baseUrl/v1/devices/$deviceId'),
        headers: {'Authorization': 'Bearer $token'},
      ),
    );
    _decodeAny(response);
  }

  Future<void> signOut(String token) async {
    await _post('/v1/auth/signout', const {}, token: token);
  }

  /// Replaces every recovery code with new ones. Needs the password. Returns the new codes, shown once.
  Future<List<String>> regenerateRecoveryCodes({required String token, required String password}) async {
    final data = await _post('/v1/auth/recovery-codes', {'password': password}, token: token);
    return (data['recovery_codes'] as List<dynamic>? ?? const []).cast<String>();
  }

  /// Ends every session of the account, on every device.
  Future<void> signOutEverywhere(String token) async {
    await _post('/v1/auth/signout-all', const {}, token: token);
  }

  /// Returns the account behind [token]. Throws [ApiException] with status 401 when it has expired.
  Future<Map<String, dynamic>> me(String token) => _get('/v1/me', token: token);

  // ---- Remote file requests: a phone asks one computer to run one file operation ----

  /// Asks [deviceId] to run [op] (for example "read" with path, offset and length). The answer is pending;
  /// poll [fileRequestStatus]. The server refuses with 409 when that computer is offline.
  Future<FileRequestStatus> createFileRequest({
    required String token,
    required String deviceId,
    required String op,
    Map<String, dynamic> payload = const <String, dynamic>{},
  }) async {
    final data = await _post('/v1/devices/$deviceId/file-requests', {'op': op, 'payload': payload}, token: token);
    return FileRequestStatus.fromJson(data);
  }

  /// Where a file request stands. The server gives up on a request after about two minutes.
  Future<FileRequestStatus> fileRequestStatus({required String token, required String requestId}) async {
    final data = await _get('/v1/file-requests/$requestId', token: token);
    return FileRequestStatus.fromJson(data);
  }

  /// The requests waiting for this computer, for one that polls instead of keeping its connection open.
  Future<List<ClaimedFileRequest>> pendingFileRequests(String token) async {
    final data = await _get('/v1/file-requests/pending', token: token);
    return [
      for (final item in _mapsFrom(data['requests'])) ClaimedFileRequest.fromJson(item),
    ];
  }

  /// This computer's answer to a request it was given. Returns the request's status afterwards.
  Future<String> respondFileRequest({
    required String token,
    required String requestId,
    required bool ok,
    Map<String, dynamic>? result,
    String? error,
  }) async {
    final data = await _post(
      '/v1/file-requests/$requestId/respond',
      {'ok': ok, 'result': result, 'error': error},
      token: token,
    );
    return data['status'] as String? ?? '';
  }

  /// Reports a file operation this computer did on its own, for the activity log. Never file contents.
  Future<void> logFileActivity({
    required String token,
    required String op,
    Map<String, dynamic> payload = const <String, dynamic>{},
    bool ok = true,
    String? error,
  }) async {
    await _post('/v1/file-activity', {'op': op, 'payload': payload, 'ok': ok, 'error': error}, token: token);
  }

  /// Where the live connection is: the relay path and how to authenticate on it.
  Future<Map<String, dynamic>> relayInfo(String token) => _get('/v1/relay/info', token: token);

  // ---- Security notifications, push tokens and security settings ----

  /// One page of the account's security alerts, newest first.
  Future<SecurityNotificationPage> securityNotifications({
    required String token,
    String? eventType,
    bool unreadOnly = false,
    int limit = 50,
    int offset = 0,
  }) async {
    final query = Uri(queryParameters: {
      if (eventType != null) 'event_type': eventType,
      if (unreadOnly) 'unread_only': 'true',
      'limit': '$limit',
      'offset': '$offset',
    }).query;
    final data = await _get('/v1/security-notifications?$query', token: token);
    return SecurityNotificationPage.fromJson(data);
  }

  /// Alerts queued for this device while it was offline. With [markDelivered] the server also marks them delivered.
  Future<List<SecurityNotificationItem>> pendingSecurityNotifications({
    required String token,
    bool markDelivered = false,
  }) async {
    final suffix = markDelivered ? '?mark_delivered=true' : '';
    final data = await _get('/v1/security-notifications/pending$suffix', token: token);
    return _notificationsFrom(data['notifications']);
  }

  Future<SecurityNotificationItem> securityNotification({required String token, required String id}) async =>
      _notificationOf(await _get('/v1/security-notifications/$id', token: token));

  /// Marks an alert as delivered to this device, so it is not queued again.
  Future<void> deliverSecurityNotification({required String token, required String id}) async {
    await _post('/v1/security-notifications/$id/deliver', const <String, dynamic>{}, token: token);
  }

  /// Marks one alert read. Returns the server's copy of it.
  Future<SecurityNotificationItem> readSecurityNotification({required String token, required String id}) async =>
      _notificationOf(await _post('/v1/security-notifications/$id/read', const <String, dynamic>{}, token: token));

  Future<void> readAllSecurityNotifications(String token) async {
    await _post('/v1/security-notifications/read-all', const <String, dynamic>{}, token: token);
  }

  /// "That was me": confirms an alert. Returns the server's copy of it.
  Future<SecurityNotificationItem> acknowledgeSecurityNotification({required String token, required String id}) async =>
      _notificationOf(await _post('/v1/security-notifications/$id/acknowledge', const <String, dynamic>{}, token: token));

  /// Registers this install's Android push token (FCM). The install must already be on the account.
  Future<void> registerPushToken({required String token, required String pushToken}) async {
    await _post('/v1/push-tokens', {'token': pushToken, 'platform': 'android', 'provider': 'fcm'}, token: token);
  }

  /// Removes one push token, or every token of this install when [pushToken] is null. Sent on sign-out.
  Future<void> unregisterPushToken({required String token, String? pushToken}) async {
    await _delete('/v1/push-tokens', body: pushToken == null ? null : {'token': pushToken}, token: token);
  }

  Future<({bool loginAlerts, bool securityAlerts})> securitySettings(String token) async {
    final data = await _get('/v1/security-settings', token: token);
    return _settingsFrom(data);
  }

  /// Turns the sign-in and security alerts on or off. Only the settings given are changed.
  Future<({bool loginAlerts, bool securityAlerts})> updateSecuritySettings({
    required String token,
    bool? loginAlerts,
    bool? securityAlerts,
  }) async {
    final data = await _patch(
      '/v1/security-settings',
      {
        if (loginAlerts != null) 'login_alerts_enabled': loginAlerts,
        if (securityAlerts != null) 'security_alerts_enabled': securityAlerts,
      },
      token: token,
    );
    return _settingsFrom(data);
  }

  // ---- Sessions, activity and password ----

  /// The app's presence check. [status] is online, offline, reconnect or last_seen.
  Future<Map<String, dynamic>> sessionHeartbeat({
    required String token,
    String status = 'online',
    Map<String, dynamic>? device,
  }) =>
      _post('/v1/sessions/heartbeat', {'status': status, if (device != null) 'device': device}, token: token);

  /// Where the account is signed in right now, one entry per session, newest first.
  Future<List<Map<String, dynamic>>> listSessions(String token) async {
    final data = await _get('/v1/sessions', token: token);
    return _mapsFrom(data['sessions']);
  }

  /// Signs one other session out. The server refuses the current session (use sign out for that).
  Future<Map<String, dynamic>> revokeSession({required String token, required String sessionId}) =>
      _post('/v1/sessions/$sessionId/revoke', const <String, dynamic>{}, token: token);

  /// The device activity log, newest first. [type] is a comma list or "all"; [sessionIds] filters by sign-in.
  Future<Map<String, dynamic>> deviceActivity({
    required String token,
    String type = 'all',
    String? from,
    String? to,
    List<String> sessionIds = const [],
    String query = '',
    int limit = 25,
    int offset = 0,
    String? beforeId,
  }) async {
    final qs = Uri(queryParameters: {
      'type': type,
      if (from != null) 'from': from,
      if (to != null) 'to': to,
      if (sessionIds.isNotEmpty) 'device_id': sessionIds.join(','),
      if (query.isNotEmpty) 'q': query,
      'limit': '$limit',
      'offset': '$offset',
      if (beforeId != null && beforeId.isNotEmpty) 'before_id': beforeId,
    }).query;
    return _get('/v1/devices/activity?$qs', token: token);
  }

  /// The last 20 sign-ins of the account, newest first.
  Future<List<Map<String, dynamic>>> loginActivity(String token) async {
    final data = await _get('/v1/activity', token: token);
    return _mapsFrom(data['events']);
  }

  /// Changes the password while signed in. [currentPassword] is needed unless the account has none yet.
  Future<void> changePassword({
    required String token,
    required String currentPassword,
    required String newPassword,
    bool revokeOtherSessions = false,
  }) async {
    await _post(
      '/v1/auth/password/change',
      {
        'current_password': currentPassword,
        'new_password': newPassword,
        'revoke_other_sessions': revokeOtherSessions,
      },
      token: token,
    );
  }

  ({bool loginAlerts, bool securityAlerts}) _settingsFrom(Map<String, dynamic> data) {
    final s = data['settings'] is Map ? data['settings'] as Map : const {};
    return (
      loginAlerts: s['login_alerts_enabled'] == true,
      securityAlerts: s['security_alerts_enabled'] == true,
    );
  }

  /// One chat message. The server replies with a fixed sentence, search results, or one desktop action.
  Future<ChatReply> chat(String text, {required String token}) async =>
      ChatReply.fromJson(await _post('/v1/chat', {'text': text}, token: token));

  Future<Map<String, dynamic>> _patch(String path, Map<String, dynamic> body, {String? token}) async =>
      _decode(await _sendWithBody('PATCH', path, body: body, token: token));

  /// DELETE that may carry a body (the push-token removal names the token). Returns the parsed reply, or null.
  Future<dynamic> _delete(String path, {Map<String, dynamic>? body, String? token}) async =>
      _decodeAny(await _sendWithBody('DELETE', path, body: body, token: token));

  Future<http.Response> _sendWithBody(String method, String path, {Map<String, dynamic>? body, String? token}) =>
      _send(() async {
        final request = http.Request(method, Uri.parse('$baseUrl$path'));
        if (body != null) {
          request.headers['Content-Type'] = 'application/json';
          request.body = jsonEncode(body);
        }
        if (token != null) request.headers['Authorization'] = 'Bearer $token';
        return http.Response.fromStream(await _client.send(request));
      });

  Future<Map<String, dynamic>> _get(String path, {String? token}) async {
    final response = await _send(
      () => _client.get(
        Uri.parse('$baseUrl$path'),
        headers: {if (token != null) 'Authorization': 'Bearer $token'},
      ),
    );
    return _decode(response);
  }

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> body, {
    String? token,
  }) async {
    final response = await _send(
      () => _client.post(
        Uri.parse('$baseUrl$path'),
        headers: {
          'Content-Type': 'application/json',
          if (token != null) 'Authorization': 'Bearer $token',
        },
        body: jsonEncode(body),
      ),
    );
    return _decode(response);
  }

  Future<http.Response> _send(Future<http.Response> Function() request) async {
    try {
      return await request().timeout(_timeout);
    } on TimeoutException {
      throw ApiException(
        0,
        'The MindSync server is waking up. Wait a minute and try again.',
      );
    } on http.ClientException {
      throw ApiException(0, 'Could not reach the MindSync server. Check your internet connection.');
    }
  }

  Map<String, dynamic> _decode(http.Response response) {
    final decoded = _decodeAny(response);
    return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
  }

  /// Returns the parsed JSON (a map or a list), or null when there is no body.
  dynamic _decodeAny(http.Response response) {
    dynamic data;
    if (response.body.isNotEmpty) {
      try {
        data = jsonDecode(response.body);
      } on FormatException {
        // Not JSON; the status code below decides the message.
      }
    }
    if (response.statusCode >= 200 && response.statusCode < 300) return data;
    final errors = data is Map<String, dynamic> ? data : <String, dynamic>{};
    throw ApiException(response.statusCode, _messageFor(response.statusCode, errors));
  }

  String _messageFor(int status, Map<String, dynamic> data) {
    final detail = data['detail'];
    if (detail is String && detail.isNotEmpty) return detail;
    switch (status) {
      case 401:
        return 'That email or password is not right.';
      case 409:
        return 'We could not start this sign-up. Sign in instead if you already have an account.';
      case 422:
        return 'Check the details you entered.';
      case 429:
        return 'Too many attempts. Wait a few minutes and try again.';
      default:
        return 'Something went wrong on the server (error $status).';
    }
  }
}
