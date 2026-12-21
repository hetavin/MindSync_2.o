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

  test('sign up returns the recovery codes and whether the code was emailed', () async {
    final api = apiWith((request) {
      expect(request.url.path, '/v1/auth/signup');
      return http.Response(
        '{"account_id":"acc1","code_sent":true,'
        '"recovery_codes":["AAAA-BBBB-CCCC","DDDD-EEEE-FFFF"]}',
        201,
      );
    });

    final result = await api.signUp(email: 'a@example.com', password: 'correct horse battery');

    expect(result.codeSent, isTrue);
    expect(result.recoveryCodes, ['AAAA-BBBB-CCCC', 'DDDD-EEEE-FFFF']);
  });

  test('sign in returns the session token and sends the code', () async {
    final api = apiWith((request) {
      expect(request.url.path, '/v1/auth/signin');
      expect(request.body, contains('"code":"123456"'));
      return http.Response('{"token":"tok-1"}', 200);
    });

    final token = await api.signIn(email: 'a@example.com', password: 'pw-long-enough', code: '123456');

    expect(token, 'tok-1');
  });

  test('a rejected code shows the server message', () async {
    final api = apiWith((_) => http.Response('{"detail":"invalid email, password or code"}', 401));

    expect(
      () => api.signIn(email: 'a@example.com', password: 'pw', code: '000000'),
      throwsA(isA<ApiException>()
          .having((e) => e.statusCode, 'status', 401)
          .having((e) => e.message, 'message', 'invalid email, password or code')),
    );
  });

  test('a duplicate email gets a readable message', () async {
    final api = apiWith((_) => http.Response('{"detail":"email already registered"}', 409));

    expect(
      () => api.signUp(email: 'a@example.com', password: 'correct horse battery'),
      throwsA(isA<ApiException>().having((e) => e.message, 'message', 'email already registered')),
    );
  });

  test('an unreachable server gives a readable message with status 0', () async {
    final api = MindSyncApi(
      baseUrl: 'https://example.test',
      client: MockClient((_) async => throw http.ClientException('no route to host')),
    );

    expect(
      () => api.signOut('tok-1'),
      throwsA(isA<ApiException>()
          .having((e) => e.statusCode, 'status', 0)
          .having((e) => e.message, 'message', contains('Could not reach'))),
    );
  });
}
