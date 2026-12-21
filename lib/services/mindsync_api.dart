import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import '../services/app_update.dart';

/// A failure the user can read. [statusCode] is 0 when the server was not reached.
class ApiException implements Exception {
  ApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => message;
}

class SignUpResult {
  const SignUpResult({
    required this.accountId,
    required this.codeSent,
    required this.recoveryCodes,
  });

  final String accountId;
  /// False when the server could not email the first code. The user can ask for another.
  final bool codeSent;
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

  Future<SignUpResult> signUp({required String email, required String password}) async {
    final data = await _post('/v1/auth/signup', {'email': email, 'password': password});
    return SignUpResult(
      accountId: data['account_id'] as String? ?? '',
      codeSent: data['code_sent'] as bool? ?? false,
      recoveryCodes: (data['recovery_codes'] as List<dynamic>? ?? const []).cast<String>(),
    );
  }

  /// Checks the password and emails a new 6-digit sign-in code.
  Future<void> sendCode({required String email, required String password}) async {
    await _post('/v1/auth/code/send', {'email': email, 'password': password});
  }

  /// Signs in with the password and the emailed 6-digit code (or a recovery code). Returns a session token.
  /// [code] is needed only while the account's email is not yet verified (a new account);
  /// the server answers 403 when it is needed and nothing was sent.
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

  /// Returns the account behind [token]. Throws [ApiException] with status 401 when it has expired.
  Future<Map<String, dynamic>> me(String token) => _get('/v1/me', token: token);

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
        return 'That email, password or code is not right.';
      case 409:
        return 'An account with this email already exists.';
      case 422:
        return 'Check the details you entered.';
      case 429:
        return 'Too many attempts. Wait a few minutes and try again.';
      default:
        return 'Something went wrong on the server (error $status).';
    }
  }
}
