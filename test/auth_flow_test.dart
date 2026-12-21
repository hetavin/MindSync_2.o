import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:mindsync/state/mind_sync_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A fake server that behaves like the backend's auth endpoints.
MindSyncApi fakeServer({String validCode = '123456', String token = 'tok-1'}) {
  return MindSyncApi(
    baseUrl: 'https://example.test',
    client: MockClient((request) async {
      switch (request.url.path) {
        case '/v1/auth/signup':
          return http.Response(
            '{"account_id":"acc1","code_sent":true,'
            '"recovery_codes":["AAAA-BBBB-CCCC"]}',
            201,
          );
        case '/v1/auth/code/send':
          return http.Response('{"sent":true,"expires_in":600}', 200);
        case '/v1/auth/signin':
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (body['code'] == validCode) return http.Response('{"token":"$token"}', 200);
          return http.Response('{"detail":"invalid email, password or code"}', 401);
        case '/v1/me':
          if (request.headers['Authorization'] == 'Bearer $token') {
            return http.Response('{"account_id":"acc1","email":"a@example.com","allowed_domains":[]}', 200);
          }
          return http.Response('{"detail":"sign in required"}', 401);
        case '/v1/auth/signout':
          return http.Response('{"ok":true}', 200);
      }
      return http.Response('{"detail":"not found"}', 404);
    }),
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('sign up, wrong code, right code, restart, then sign out', () async {
    final api = fakeServer();
    final store = MindSyncStore(api: api)..authStage = AuthFlowStage.welcome;

    final signUpError = await store.beginSignUp(
      email: 'a@example.com',
      password: 'correct horse battery',
    );
    expect(signUpError, isNull);
    expect(store.recoveryCode, 'AAAA-BBBB-CCCC');
    expect(store.sessionToken, isNull);

    final wrong = await store.verifyCode('000000');
    expect(wrong, 'invalid email, password or code');
    expect(store.sessionToken, isNull);

    final right = await store.verifyCode('123456');
    expect(right, isNull);
    expect(store.sessionToken, 'tok-1');

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('mindsync.session_token'), 'tok-1');
    expect(prefs.getString('mindsync.session_email'), 'a@example.com');

    // A new app start restores the session from the saved token.
    final restarted = MindSyncStore(api: api);
    await restarted.restoreSession();
    expect(restarted.authStage, AuthFlowStage.authenticated);
    expect(restarted.userEmail, 'a@example.com');

    await restarted.signOut();
    expect(restarted.authStage, AuthFlowStage.welcome);
    expect(restarted.sessionToken, isNull);
    expect(prefs.getString('mindsync.session_token'), isNull);
  });

  test('an expired saved session returns to welcome with a notice', () async {
    SharedPreferences.setMockInitialValues({
      'mindsync.session_token': 'old-token',
      'mindsync.session_email': 'a@example.com',
    });
    final store = MindSyncStore(api: fakeServer());

    await store.restoreSession();

    expect(store.authStage, AuthFlowStage.welcome);
    expect(store.authNotice, 'Your session ended. Sign in again.');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('mindsync.session_token'), isNull);
  });

  test('with no saved session the app starts at welcome', () async {
    final store = MindSyncStore(api: fakeServer());

    await store.restoreSession();

    expect(store.authStage, AuthFlowStage.welcome);
    expect(store.authNotice, isNull);
  });

  test('an unreachable server keeps the saved token for the next start', () async {
    SharedPreferences.setMockInitialValues({'mindsync.session_token': 'tok-1'});
    final offline = MindSyncApi(
      baseUrl: 'https://example.test',
      client: MockClient((_) async => throw http.ClientException('no route')),
    );
    final store = MindSyncStore(api: offline);

    await store.restoreSession();

    expect(store.authStage, AuthFlowStage.welcome);
    expect(store.authNotice, contains('Could not reach'));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('mindsync.session_token'), 'tok-1');
  });
}
