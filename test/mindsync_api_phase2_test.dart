import 'dart:convert';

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

  group('remote file requests', () {
    test('creating a request posts the op and payload to the computer, with the session token', () async {
      final api = apiWith((request) {
        expect(request.method, 'POST');
        expect(request.url.path, '/v1/devices/dev-pc/file-requests');
        expect(request.headers['Authorization'], 'Bearer tok');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['op'], 'read');
        expect(body['payload'], {'path': r'C:\Users\me\a.bin', 'offset': 2097152, 'length': 2097152});
        return http.Response('{"request_id":"r1","status":"processing"}', 201);
      });

      final ticket = await api.createFileRequest(
        token: 'tok',
        deviceId: 'dev-pc',
        op: 'read',
        payload: {'path': r'C:\Users\me\a.bin', 'offset': 2097152, 'length': 2097152},
      );
      expect(ticket.requestId, 'r1');
      expect(ticket.status, 'processing');
      expect(ticket.isFinished, isFalse);
    });

    test('an offline computer is refused with the server message', () async {
      final api = apiWith((_) => http.Response('{"detail":"This computer is offline. Open MindSync on it and try again."}', 409));
      await expectLater(
        api.createFileRequest(token: 'tok', deviceId: 'dev-pc', op: 'read'),
        throwsA(isA<ApiException>()
            .having((e) => e.statusCode, 'status', 409)
            .having((e) => e.message, 'message', contains('offline'))),
      );
    });

    test('polling reads a completed answer with its result', () async {
      final api = apiWith((request) {
        expect(request.method, 'GET');
        expect(request.url.path, '/v1/file-requests/r1');
        return http.Response(
          '{"request_id":"r1","status":"completed","op":"read","result":{"size":5,"eof":true,"content_b64":"aGVsbG8="},"error":null}',
          200,
        );
      });
      final status = await api.fileRequestStatus(token: 'tok', requestId: 'r1');
      expect(status.isFinished, isTrue);
      expect(status.result!['size'], 5);
      expect(status.result!['content_b64'], 'aGVsbG8=');
    });

    test('a failed request carries the reason', () async {
      final api = apiWith((_) => http.Response(
            '{"request_id":"r2","status":"failed","op":"read","result":null,"error":"Remote access is paused on this computer."}',
            200,
          ));
      final status = await api.fileRequestStatus(token: 'tok', requestId: 'r2');
      expect(status.status, 'failed');
      expect(status.result, isNull);
      expect(status.error, contains('paused'));
    });

    test('a polling computer lists the requests waiting for it', () async {
      final api = apiWith((request) {
        expect(request.url.path, '/v1/file-requests/pending');
        return http.Response(
          '{"requests":[{"request_id":"r3","requester_device_id":"phone-1","op":"read","payload":{"path":"C:\\\\a.txt","offset":0}}]}',
          200,
        );
      });
      final claimed = await api.pendingFileRequests('tok');
      expect(claimed, hasLength(1));
      expect(claimed.single.requestId, 'r3');
      expect(claimed.single.requesterDeviceId, 'phone-1');
      expect(claimed.single.payload['offset'], 0);
    });

    test('a computer answers a request it was given', () async {
      final api = apiWith((request) {
        expect(request.url.path, '/v1/file-requests/r3/respond');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['ok'], isTrue);
        expect(body['result'], {'size': 1});
        return http.Response('{"status":"completed"}', 200);
      });
      final status = await api.respondFileRequest(token: 'tok', requestId: 'r3', ok: true, result: {'size': 1});
      expect(status, 'completed');
    });

    test('logging a local file action sends only the operation, not contents', () async {
      final api = apiWith((request) {
        expect(request.url.path, '/v1/file-activity');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['op'], 'delete');
        expect(body['payload'], {'path': r'C:\old.txt'});
        return http.Response('', 204);
      });
      await api.logFileActivity(token: 'tok', op: 'delete', payload: {'path': r'C:\old.txt'});
    });

    test('the relay info is read as a map', () async {
      final api = apiWith((request) {
        expect(request.url.path, '/v1/relay/info');
        return http.Response('{"relay_path":"/v1/relay","device_param":"device_id"}', 200);
      });
      final info = await api.relayInfo('tok');
      expect(info['relay_path'], '/v1/relay');
    });
  });

  group('security notifications, push tokens and settings', () {
    const alert = '{"id":"sec-1","event_type":"new_device_login","severity":"critical","title":"New Device Login",'
        '"message":"New sign-in","device_name":"HOME-PC","device_type":"Windows","platform":"windows",'
        '"location":"Bengaluru","read":false,"acknowledged":false,"created_at":"2026-12-01T09:30:00Z"}';

    test('the list sends the filters and reads the page', () async {
      final api = apiWith((request) {
        expect(request.url.path, '/v1/security-notifications');
        expect(request.url.queryParameters, {'event_type': 'new_device_login', 'unread_only': 'true', 'limit': '20', 'offset': '40'});
        return http.Response('{"notifications":[$alert],"total":41,"unread_count":3,"limit":20,"offset":40}', 200);
      });
      final page = await api.securityNotifications(
        token: 'tok',
        eventType: 'new_device_login',
        unreadOnly: true,
        limit: 20,
        offset: 40,
      );
      expect(page.total, 41);
      expect(page.unreadCount, 3);
      expect(page.items.single.id, 'sec-1');
      expect(page.items.single.location, 'Bengaluru');
    });

    test('pending alerts can be asked to mark themselves delivered', () async {
      final api = apiWith((request) {
        expect(request.url.path, '/v1/security-notifications/pending');
        expect(request.url.queryParameters['mark_delivered'], 'true');
        return http.Response('{"notifications":[$alert]}', 200);
      });
      final items = await api.pendingSecurityNotifications(token: 'tok', markDelivered: true);
      expect(items.single.id, 'sec-1');
    });

    test('deliver, read, read-all and acknowledge hit their own paths', () async {
      final paths = <String>[];
      final api = apiWith((request) {
        paths.add('${request.method} ${request.url.path}');
        if (request.url.path.endsWith('/read') || request.url.path.endsWith('/acknowledge')) {
          return http.Response('{"notification":$alert}', 200);
        }
        return http.Response('{"status":"ok"}', 200);
      });
      await api.deliverSecurityNotification(token: 'tok', id: 'sec-1');
      final read = await api.readSecurityNotification(token: 'tok', id: 'sec-1');
      await api.readAllSecurityNotifications('tok');
      final acked = await api.acknowledgeSecurityNotification(token: 'tok', id: 'sec-1');

      expect(paths, [
        'POST /v1/security-notifications/sec-1/deliver',
        'POST /v1/security-notifications/sec-1/read',
        'POST /v1/security-notifications/read-all',
        'POST /v1/security-notifications/sec-1/acknowledge',
      ]);
      expect(read.id, 'sec-1');
      expect(acked.id, 'sec-1');
    });

    test('an answer without a notification is refused as unreadable', () async {
      final api = apiWith((_) => http.Response('{"status":"ok"}', 200));
      await expectLater(
        api.readSecurityNotification(token: 'tok', id: 'sec-1'),
        throwsA(isA<ApiException>()),
      );
    });

    test('a push token is registered as an Android FCM token', () async {
      final api = apiWith((request) {
        expect(request.url.path, '/v1/push-tokens');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body, {'token': 'fcm-token-value-0123456789', 'platform': 'android', 'provider': 'fcm'});
        return http.Response('{"status":"registered"}', 200);
      });
      await api.registerPushToken(token: 'tok', pushToken: 'fcm-token-value-0123456789');
    });

    test('removing a push token names it in the body; without one the request has no body', () async {
      var calls = 0;
      final api = apiWith((request) {
        calls++;
        expect(request.method, 'DELETE');
        expect(request.url.path, '/v1/push-tokens');
        if (calls == 1) {
          expect(jsonDecode(request.body), {'token': 'fcm-token-value-0123456789'});
        } else {
          expect(request.body, isEmpty);
        }
        return http.Response('', 204);
      });
      await api.unregisterPushToken(token: 'tok', pushToken: 'fcm-token-value-0123456789');
      await api.unregisterPushToken(token: 'tok');
      expect(calls, 2);
    });

    test('security settings are read and only the changed ones are patched', () async {
      final api = apiWith((request) {
        if (request.method == 'GET') {
          return http.Response('{"settings":{"login_alerts_enabled":true,"security_alerts_enabled":false}}', 200);
        }
        expect(request.method, 'PATCH');
        expect(jsonDecode(request.body), {'security_alerts_enabled': true});
        return http.Response('{"settings":{"login_alerts_enabled":true,"security_alerts_enabled":true}}', 200);
      });
      final before = await api.securitySettings('tok');
      expect(before.loginAlerts, isTrue);
      expect(before.securityAlerts, isFalse);

      final after = await api.updateSecuritySettings(token: 'tok', securityAlerts: true);
      expect(after.securityAlerts, isTrue);
    });
  });

  group('sessions, activity and password', () {
    test('the heartbeat sends the status and the device', () async {
      final api = apiWith((request) {
        expect(request.url.path, '/v1/sessions/heartbeat');
        expect(jsonDecode(request.body), {'status': 'online', 'device': {'name': 'Phone'}});
        return http.Response('{"status":"ok","online":true,"session_id":"s1","last_seen_at":"2026-12-01T09:30:00Z"}', 200);
      });
      final reply = await api.sessionHeartbeat(token: 'tok', device: {'name': 'Phone'});
      expect(reply['session_id'], 's1');
    });

    test('sessions, revoke and login activity read their lists and paths', () async {
      final paths = <String>[];
      final api = apiWith((request) {
        paths.add('${request.method} ${request.url.path}');
        if (request.url.path == '/v1/sessions') return http.Response('{"sessions":[{"session_id":"s2"}]}', 200);
        if (request.url.path == '/v1/activity') return http.Response('{"events":[{"id":"e1"}]}', 200);
        return http.Response('{"status":"revoked","revoked_session_id":"s2"}', 200);
      });
      final sessions = await api.listSessions('tok');
      final revoked = await api.revokeSession(token: 'tok', sessionId: 's2');
      final logins = await api.loginActivity('tok');

      expect(sessions.single['session_id'], 's2');
      expect(revoked['status'], 'revoked');
      expect(logins.single['id'], 'e1');
      expect(paths, ['GET /v1/sessions', 'POST /v1/sessions/s2/revoke', 'GET /v1/activity']);
    });

    test('device activity encodes its filters', () async {
      final api = apiWith((request) {
        expect(request.url.path, '/v1/devices/activity');
        expect(request.url.queryParameters, {
          'type': 'jobs,auth',
          'from': '2026-12-01',
          'device_id': 's1,s2',
          'q': 'login',
          'limit': '25',
          'offset': '0',
          'before_id': 'a9',
        });
        return http.Response('{"events":[],"total":0,"limit":25,"offset":0}', 200);
      });
      final page = await api.deviceActivity(
        token: 'tok',
        type: 'jobs,auth',
        from: '2026-12-01',
        sessionIds: const ['s1', 's2'],
        query: 'login',
        beforeId: 'a9',
      );
      expect(page['total'], 0);
    });

    test('changing the password sends both passwords and the session choice', () async {
      final api = apiWith((request) {
        expect(request.url.path, '/v1/auth/password/change');
        expect(jsonDecode(request.body), {
          'current_password': 'old-password-1',
          'new_password': 'new-password-2',
          'revoke_other_sessions': true,
        });
        return http.Response('{"status":"ok"}', 200);
      });
      await api.changePassword(
        token: 'tok',
        currentPassword: 'old-password-1',
        newPassword: 'new-password-2',
        revokeOtherSessions: true,
      );
    });
  });
}
