import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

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
  Future<String> signIn({
    required String email,
    required String password,
    required String code,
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
    var data = <String, dynamic>{};
    if (response.body.isNotEmpty) {
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic>) data = decoded;
      } on FormatException {
        // Not JSON; the status code below decides the message.
      }
    }
    if (response.statusCode >= 200 && response.statusCode < 300) return data;
    throw ApiException(response.statusCode, _messageFor(response.statusCode, data));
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
