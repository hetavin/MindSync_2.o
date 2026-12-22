import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:mindsync/state/mind_sync_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A fake server that behaves like the backend's auth endpoints.
///
/// [signUpEndedStatus] makes the sign-up verify and resend calls answer like a finished or missing sign-up
/// (404 = nothing waiting, 409 = account already created). [unverified] makes sign-in ask for the email code
/// first, as it does for an account whose email is not verified yet.
MindSyncApi fakeServer({
  String validCode = '123456',
  String token = 'tok-1',
  int? signUpEndedStatus,
  bool unverified = false,
}) {
  return MindSyncApi(
    baseUrl: 'https://example.test',
    client: MockClient((request) async {
      final body = request.body.isEmpty ? <String, dynamic>{} : jsonDecode(request.body) as Map<String, dynamic>;
      switch (request.url.path) {
        case '/v1/auth/signup':
          return http.Response(
            '{"email":"a@example.com","code_sent":true,"expires_in":600,"note":"..."}',
            201,
          );
        case '/v1/auth/signup/verify':
          if (signUpEndedStatus != null) {
            return http.Response('{"detail":"ended"}', signUpEndedStatus);
          }
          if (body['code'] == validCode && body['password'] == 'correct horse battery') {
            return http.Response(
              '{"account_id":"acc1","email":"a@example.com","token":"$token",'
              '"recovery_codes":["AAAA-BBBB-CCCC"]}',
              201,
            );
          }
          return http.Response('{"detail":"invalid email, password or code"}', 401);
        case '/v1/auth/signup/resend':
          if (signUpEndedStatus != null) {
            return http.Response('{"detail":"ended"}', signUpEndedStatus);
          }
          return http.Response('{"sent":true,"expires_in":600}', 200);
        case '/v1/auth/recovery-codes':
          if (request.headers['Authorization'] != 'Bearer $token') {
            return http.Response('{"detail":"sign in required"}', 401);
          }
          if (body['password'] != 'correct horse battery') {
            return http.Response('{"detail":"invalid password"}', 401);
          }
          return http.Response('{"recovery_codes":["NEW1-AAAA-BBBB","NEW2-CCCC-DDDD"],"note":"..."}', 200);
        case '/v1/auth/code/send':
          return http.Response('{"sent":true,"expires_in":600}', 200);
        case '/v1/auth/signin':
          if (!unverified) return http.Response('{"token":"$token"}', 200);
          if (body['code'] == '' || body['code'] == null) {
            return http.Response('{"detail":"this email is not verified yet"}', 403);
          }
          if (body['code'] == validCode) return http.Response('{"token":"$token"}', 200);
          return http.Response('{"detail":"invalid code"}', 401);
        case '/v1/auth/password/forgot':
          return http.Response('{"sent":true,"expires_in":600}', 200);
        case '/v1/auth/password/reset':
          if (body['code'] == validCode) return http.Response('{"changed":true}', 200);
          return http.Response('{"detail":"invalid code"}', 401);
        case '/v1/me':
          if (request.headers['Authorization'] == 'Bearer $token') {
            return http.Response('{"account_id":"acc1","email":"a@example.com","allowed_domains":[]}', 200);
          }
          return http.Response('{"detail":"sign in required"}', 401);
        case '/v1/auth/signout':
          return http.Response('', 204);
        case '/v1/auth/signout-all':
          return http.Response('', 204);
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
    // No account and no recovery codes until the code is entered.
    expect(store.recoveryCode, '');
    expect(store.sessionToken, isNull);

    final wrong = await store.verifySignUpCode('000000');
    expect(wrong, 'invalid email, password or code');
    expect(store.sessionToken, isNull);

    final right = await store.verifySignUpCode('123456');
    expect(right, isNull);
    expect(store.sessionToken, 'tok-1');
    expect(store.recoveryCode, 'AAAA-BBBB-CCCC');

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

  test('a verified email signs in with the password alone', () async {
    SharedPreferences.setMockInitialValues({});
    final store = MindSyncStore(api: fakeServer())..authStage = AuthFlowStage.signIn;

    expect(await store.beginSignIn(email: 'a@example.com', password: 'correct horse battery'), isNull);
    expect(store.sessionToken, 'tok-1');  // no code step and no code email
  });

  test('an email that is not verified yet gets a code before it gets a session', () async {
    SharedPreferences.setMockInitialValues({});
    final store = MindSyncStore(api: fakeServer(unverified: true))..authStage = AuthFlowStage.signIn;

    // The password is right, but the email must be verified first: the code step comes next.
    expect(await store.beginSignIn(email: 'a@example.com', password: 'correct horse battery'), isNull);
    expect(store.sessionToken, isNull);

    expect(await store.verifyCode('000000'), 'invalid code');
    expect(store.sessionToken, isNull);

    expect(await store.verifyCode('123456'), isNull);
    expect(store.sessionToken, 'tok-1');
  });

  test('resending a sign-up code uses the sign-up resend, not the sign-in one', () async {
    final seen = <String>[];
    final api = MindSyncApi(
      baseUrl: 'https://example.test',
      client: MockClient((request) async {
        seen.add(request.url.path);
        return http.Response('{"sent":true,"expires_in":600}', 200);
      }),
    );
    final store = MindSyncStore(api: api);
    await store.beginSignUp(email: 'a@example.com', password: 'correct horse battery');

    expect(await store.resendCode(), isNull);
    expect(seen.last, '/v1/auth/signup/resend');
  });

  test('a sign-up verify answered 404 is reported with its status', () async {
    final store = MindSyncStore(api: fakeServer(signUpEndedStatus: 404));
    await store.beginSignUp(email: 'a@example.com', password: 'correct horse battery');

    final error = await store.verifySignUpCode('123456');
    expect(error, 'ended');
    expect(store.lastAuthStatus, 404);
    expect(store.sessionToken, isNull);
  });

  test('a sign-up verify answered 409 is reported with its status', () async {
    final store = MindSyncStore(api: fakeServer(signUpEndedStatus: 409));
    await store.beginSignUp(email: 'a@example.com', password: 'correct horse battery');

    expect(await store.verifySignUpCode('123456'), 'ended');
    expect(store.lastAuthStatus, 409);
    expect(store.sessionToken, isNull);
  });

  test('a resend answered 404 is reported with its status', () async {
    final store = MindSyncStore(api: fakeServer(signUpEndedStatus: 404));
    await store.beginSignUp(email: 'a@example.com', password: 'correct horse battery');

    expect(await store.resendCode(), 'ended');
    expect(store.lastAuthStatus, 404);
  });

  test('a lost verify answer says the account may have been created', () async {
    final api = MindSyncApi(
      baseUrl: 'https://example.test',
      client: MockClient((request) async {
        if (request.url.path == '/v1/auth/signup') {
          return http.Response('{"email":"a@example.com","code_sent":true,"expires_in":600,"note":"..."}', 201);
        }
        throw http.ClientException('connection reset');
      }),
    );
    final store = MindSyncStore(api: api);
    await store.beginSignUp(email: 'a@example.com', password: 'correct horse battery');

    final error = await store.verifySignUpCode('123456');
    expect(store.lastAuthStatus, 0);
    expect(error, contains('If your account was created'));
    expect(error, contains('Settings'));
  });

  test('a verify answer that cannot be read keeps the server text and adds how to carry on', () async {
    final api = MindSyncApi(
      baseUrl: 'https://example.test',
      client: MockClient((request) async {
        if (request.url.path == '/v1/auth/signup') {
          return http.Response('{"email":"a@example.com","code_sent":true,"expires_in":600,"note":"..."}', 201);
        }
        // A success status with no session in it: the app cannot read one, so there is no usable answer.
        return http.Response('{}', 201);
      }),
    );
    final store = MindSyncStore(api: api);
    await store.beginSignUp(email: 'a@example.com', password: 'correct horse battery');

    final error = await store.verifySignUpCode('123456');

    expect(store.lastAuthStatus, 0);
    expect(
      error,
      'The server did not return a session. Try again. '
      'If your account was created, sign in with your password and make new recovery codes in Settings.',
    );
  });

  test('new recovery codes need the password and are shown once', () async {
    SharedPreferences.setMockInitialValues({});
    final store = MindSyncStore(api: fakeServer())..authStage = AuthFlowStage.signIn;
    await store.beginSignIn(email: 'a@example.com', password: 'correct horse battery');
    expect(await store.verifyCode('123456'), isNull);

    expect(await store.regenerateRecoveryCodes('wrong password'), 'invalid password');
    expect(store.recoveryCode, isEmpty);

    expect(await store.regenerateRecoveryCodes('correct horse battery'), isNull);
    expect(store.recoveryCode, 'NEW1-AAAA-BBBB\nNEW2-CCCC-DDDD');
    store.finishRecoveryCodes();
    expect(store.recoveryCode, isEmpty);
  });

  test('sign out everywhere ends the sessions on the server and on this computer', () async {
    final api = fakeServer();
    final store = MindSyncStore(api: api);
    await store.beginSignUp(email: 'a@example.com', password: 'correct horse battery');
    await store.verifySignUpCode('123456');
    expect(store.sessionToken, 'tok-1');

    final error = await store.signOutEverywhere();

    expect(error, isNull);
    expect(store.sessionToken, isNull);
    expect(store.authStage, AuthFlowStage.welcome);
  });

  test('signing out everywhere still signs this computer out when the server cannot be reached', () async {
    SharedPreferences.setMockInitialValues({});
    final online = fakeServer();
    final store = MindSyncStore(api: online);
    await store.beginSignUp(email: 'a@example.com', password: 'correct horse battery');
    await store.verifySignUpCode('123456');

    final offlineStore = MindSyncStore(
      api: MindSyncApi(
        baseUrl: 'https://example.test',
        client: MockClient((_) async => throw http.ClientException('no route')),
      ),
    )..sessionToken = 'tok-1';

    final error = await offlineStore.signOutEverywhere();

    expect(error, contains('Could not reach'));
    expect(offlineStore.sessionToken, isNull);
    expect(offlineStore.authStage, AuthFlowStage.welcome);
  });

  test('a password reset sends the code and the new password', () async {
    final store = MindSyncStore(api: fakeServer());

    expect(await store.requestPasswordReset('a@example.com'), isNull);
    expect(await store.completePasswordReset(code: '000000', newPassword: 'a brand new passphrase'),
        'invalid code');
    expect(await store.completePasswordReset(code: '123456', newPassword: 'a brand new passphrase'), isNull);
  });

  test('resending a password reset code asks for the same address again and keeps the stage', () async {
    final sent = <String>[];
    final api = MindSyncApi(
      baseUrl: 'https://example.test',
      client: MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        sent.add('${request.url.path} ${body['email']}');
        return http.Response('{"sent":true,"expires_in":600}', 200);
      }),
    );
    final store = MindSyncStore(api: api)..authStage = AuthFlowStage.passwordResetCode;

    expect(await store.requestPasswordReset('a@example.com'), isNull);
    expect(await store.resendPasswordResetCode(), isNull);

    expect(sent, ['/v1/auth/password/forgot a@example.com', '/v1/auth/password/forgot a@example.com']);
    expect(store.authStage, AuthFlowStage.passwordResetCode);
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
