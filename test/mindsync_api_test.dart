import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mindsync/services/mindsync_api.dart';

void main() {
  MindSyncApi apiWith(http.Response Function(http.Request) handler) {
    return MindSyncApi(
      baseUrl: 'https://example.test',
      client: MockClient((request) async => handler(request)),
    );
  }

  test('sign up sends the password and reports nothing about the account', () async {
    final api = apiWith((request) {
      expect(request.url.path, '/v1/auth/signup');
      expect(request.body, contains('"email":"a@example.com"'));
      return http.Response('{"email":"a@example.com","code_sent":true,"expires_in":600,"note":"..."}', 201);
    });

    await api.signUp(email: 'a@example.com', password: 'correct horse battery');
  });

  test('verifying the sign-up code returns the session and the recovery codes', () async {
    final api = apiWith((request) {
      expect(request.url.path, '/v1/auth/signup/verify');
      expect(request.body, contains('"code":"123456"'));
      return http.Response(
        '{"account_id":"acc1","token":"tok-1","recovery_codes":["AAAA-BBBB-CCCC","DDDD-EEEE-FFFF"]}',
        201,
      );
    });

    final session = await api.verifySignUp(
      email: 'a@example.com',
      password: 'correct horse battery',
      code: '123456',
    );

    expect(session.token, 'tok-1');
    expect(session.recoveryCodes, ['AAAA-BBBB-CCCC', 'DDDD-EEEE-FFFF']);
  });

  test('sign in returns the session token', () async {
    final api = apiWith((request) {
      expect(request.url.path, '/v1/auth/signin');
      expect(request.body, contains('"code":"123456"'));
      return http.Response('{"token":"tok-1"}', 200);
    });

    final token = await api.signIn(email: 'a@example.com', password: 'pw-long-enough', code: '123456');

    expect(token, 'tok-1');
  });

  test('an email that is not verified yet is answered with 403, so the app asks for the code', () async {
    final api = apiWith((_) => http.Response('{"detail":"this email is not verified yet"}', 403));

    await expectLater(
      api.signIn(email: 'a@example.com', password: 'pw-long-enough'),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 403)),
    );
  });

  test('a rejected code shows the server message', () async {
    final api = apiWith((_) => http.Response('{"detail":"invalid code"}', 401));

    await expectLater(
      api.signIn(email: 'a@example.com', password: 'pw', code: '000000'),
      throwsA(isA<ApiException>()
          .having((e) => e.statusCode, 'status', 401)
          .having((e) => e.message, 'message', 'invalid code')),
    );
  });

  test('a rate limit shows the server message', () async {
    final api = apiWith((_) => http.Response('{"detail":"too many failed attempts; try again later"}', 429));

    await expectLater(
      api.resetPassword(email: 'a@example.com', code: '123456', newPassword: 'a brand new passphrase'),
      throwsA(isA<ApiException>()
          .having((e) => e.statusCode, 'status', 429)
          .having((e) => e.message, 'message', 'too many failed attempts; try again later')),
    );
  });

  test('regenerating recovery codes sends the password with the session token', () async {
    final api = apiWith((request) {
      expect(request.url.path, '/v1/auth/recovery-codes');
      expect(request.headers['Authorization'], 'Bearer tok-1');
      expect(request.body, contains('"password":"correct horse battery"'));
      return http.Response('{"recovery_codes":["NEW1-AAAA-BBBB"],"note":"..."}', 200);
    });

    expect(
      await api.regenerateRecoveryCodes(token: 'tok-1', password: 'correct horse battery'),
      ['NEW1-AAAA-BBBB'],
    );
  });

  test('a wrong password for regenerating recovery codes shows the server message', () async {
    final api = apiWith((_) => http.Response('{"detail":"invalid password"}', 401));

    await expectLater(
      api.regenerateRecoveryCodes(token: 'tok-1', password: 'nope'),
      throwsA(isA<ApiException>()
          .having((e) => e.statusCode, 'status', 401)
          .having((e) => e.message, 'message', 'invalid password')),
    );
  });

  test('a 401 with no message says the email or password is wrong, not the code', () async {
    final api = apiWith((_) => http.Response('', 401));

    await expectLater(
      api.signIn(email: 'a@example.com', password: 'pw-long-enough', code: '000000'),
      throwsA(isA<ApiException>().having((e) => e.message, 'message', 'That email or password is not right.')),
    );
  });

  test('a 409 with no message says the sign-up did not start and points to sign-in', () async {
    final api = apiWith((_) => http.Response('', 409));

    await expectLater(
      api.signUp(email: 'a@example.com', password: 'correct horse battery'),
      throwsA(isA<ApiException>()
          .having((e) => e.statusCode, 'status', 409)
          .having((e) => e.message, 'message',
              'We could not start this sign-up. Sign in instead if you already have an account.')),
    );
  });

  test('a 404 with no message is a plain server error, not the sign-up text', () async {
    final api = apiWith((_) => http.Response('', 404));

    await expectLater(
      api.signUp(email: 'a@example.com', password: 'correct horse battery'),
      throwsA(isA<ApiException>()
          .having((e) => e.statusCode, 'status', 404)
          .having((e) => e.message, 'message', 'Something went wrong on the server (error 404).')),
    );
  });

  test('an unreachable server gives a readable message with status 0', () async {
    final api = MindSyncApi(
      baseUrl: 'https://example.test',
      client: MockClient((_) async => throw http.ClientException('no route to host')),
    );

    await expectLater(
      api.signOut('tok-1'),
      throwsA(isA<ApiException>()
          .having((e) => e.statusCode, 'status', 0)
          .having((e) => e.message, 'message', contains('Could not reach'))),
    );
  });
}
