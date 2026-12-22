import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:mindsync/state/mind_sync_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A fake account server. [devices] is the account's device list; registering adds to it.
class FakeDevicesServer {
  FakeDevicesServer(this.devices);

  final List<Map<String, dynamic>> devices;
  final List<http.Request> requests = [];

  MindSyncApi get api => MindSyncApi(
        baseUrl: 'https://example.test',
        client: MockClient((request) async {
          requests.add(request);
          final path = request.url.path;
          if (path == '/v1/me') {
            return http.Response('{"account_id":"acc1","email":"a@example.com","allowed_domains":[]}', 200);
          }
          if (path == '/v1/devices' && request.method == 'GET') {
            return http.Response(jsonEncode(devices), 200);
          }
          if (path == '/v1/devices' && request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final created = {
              'device_id': 'dev-${devices.length + 1}',
              'name': body['name'],
              'platform': body['platform'],
              'roles': body['roles'],
              'status': devices.where((d) => d['status'] == 'active').isEmpty ? 'active' : 'pending',
              'approved_by': null,
              'created_at': '2026-12-21T00:00:00+00:00',
            };
            devices.add(created);
            return http.Response(jsonEncode(created), 201);
          }
          if (path.endsWith('/approve') && request.method == 'POST') {
            final id = path.split('/')[3];
            final device = devices.firstWhere((d) => d['device_id'] == id);
            device['status'] = 'active';
            return http.Response(jsonEncode(device), 200);
          }
          return http.Response('{"detail":"not found"}', 404);
        }),
      );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'mindsync.session_token': 'tok-1',
      'mindsync.session_email': 'a@example.com',
    });
  });

  test('the first install registers itself and shows up as this device', () async {
    final server = FakeDevicesServer([]);
    final store = MindSyncStore(api: server.api);

    await store.restoreSession();

    expect(store.authStage, AuthFlowStage.authenticated);
    expect(store.devices, hasLength(1));
    expect(store.devices.single.isThisDevice, isTrue);
    expect(store.pendingDevices, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('mindsync.device_id'), 'dev-1');
  });

  test('a device already registered is not registered again', () async {
    final server = FakeDevicesServer([
      {'device_id': 'dev-1', 'name': 'Work PC', 'platform': 'windows', 'roles': ['controller', 'target'], 'status': 'active'},
    ]);
    SharedPreferences.setMockInitialValues({
      'mindsync.session_token': 'tok-1',
      'mindsync.session_email': 'a@example.com',
      'mindsync.device_id': 'dev-1',
    });
    final store = MindSyncStore(api: server.api);

    await store.restoreSession();

    expect(server.requests.where((r) => r.method == 'POST'), isEmpty);
    expect(store.devices.map((d) => d.name), ['Work PC']);
    expect(store.devices.single.isThisDevice, isTrue);
  });

  test('a pending device is kept out of the device list until approved', () async {
    final server = FakeDevicesServer([
      {'device_id': 'dev-1', 'name': 'Work PC', 'platform': 'windows', 'roles': ['controller', 'target'], 'status': 'active'},
      {'device_id': 'dev-2', 'name': 'Pixel 8', 'platform': 'android', 'roles': ['controller'], 'status': 'pending'},
    ]);
    SharedPreferences.setMockInitialValues({
      'mindsync.session_token': 'tok-1',
      'mindsync.session_email': 'a@example.com',
      'mindsync.device_id': 'dev-1',
    });
    final store = MindSyncStore(api: server.api);

    await store.restoreSession();

    expect(store.devices.map((d) => d.name), ['Work PC']);
    expect(store.pendingDevices.map((d) => d.name), ['Pixel 8']);
  });

  test('approving a waiting device sends this device as the approver', () async {
    final server = FakeDevicesServer([
      {'device_id': 'dev-1', 'name': 'Work PC', 'platform': 'windows', 'roles': ['controller', 'target'], 'status': 'active'},
      {'device_id': 'dev-2', 'name': 'Pixel 8', 'platform': 'android', 'roles': ['controller'], 'status': 'pending'},
    ]);
    SharedPreferences.setMockInitialValues({
      'mindsync.session_token': 'tok-1',
      'mindsync.session_email': 'a@example.com',
      'mindsync.device_id': 'dev-1',
    });
    final store = MindSyncStore(api: server.api);
    await store.restoreSession();

    final error = await store.approvePendingDevice('dev-2');

    expect(error, isNull);
    final approve = server.requests.firstWhere((r) => r.url.path.endsWith('/approve'));
    expect(jsonDecode(approve.body), {'approver_device_id': 'dev-1'});
    expect(store.pendingDevices, isEmpty);
    expect(store.devices.map((d) => d.name), containsAll(['Work PC', 'Pixel 8']));
  });

  test('a phone still waiting for approval sees the active computer and itself as pending', () async {
    final server = FakeDevicesServer([
      {'device_id': 'dev-1', 'name': 'Work PC', 'platform': 'windows', 'roles': ['controller', 'target'], 'status': 'active', 'online': true},
      {'device_id': 'dev-2', 'name': 'Android phone', 'platform': 'android', 'roles': ['controller'], 'status': 'pending'},
    ]);
    SharedPreferences.setMockInitialValues({
      'mindsync.session_token': 'tok-1',
      'mindsync.session_email': 'a@example.com',
      'mindsync.device_id': 'dev-2',
    });
    final store = MindSyncStore(api: server.api);

    await store.restoreSession();

    expect(store.devices.map((d) => d.name), ['Work PC']);
    expect(store.devices.single.online, isTrue);
    expect(store.pendingDevices.map((d) => d.id), ['dev-2']);
    expect(store.thisDeviceId, 'dev-2');
    expect(store.devicesNotice, isNull);
  });

  test('a rejected session signs the device out instead of keeping the old list', () async {
    SharedPreferences.setMockInitialValues({
      'mindsync.session_token': 'tok-1',
      'mindsync.session_email': 'a@example.com',
    });
    final store = MindSyncStore(
      api: MindSyncApi(
        baseUrl: 'https://example.test',
        client: MockClient((request) async {
          if (request.url.path == '/v1/me') {
            return http.Response('{"email":"a@example.com"}', 200);
          }
          if (request.url.path == '/v1/devices') {
            return http.Response('{"detail":"session expired or invalid"}', 401);
          }
          return http.Response('{}', 404);
        }),
      ),
    );

    await store.restoreSession();

    expect(store.sessionToken, isNull);
    expect(store.authStage, AuthFlowStage.welcome);
    expect(store.authNotice, 'Your session ended. Sign in again.');
    expect(store.devices, isEmpty);
  });

  test('removing this device signs it out and does not register it again', () async {
    SharedPreferences.setMockInitialValues({
      'mindsync.session_token': 'tok-1',
      'mindsync.session_email': 'a@example.com',
      'mindsync.device_id': 'dev-1',
    });
    var registered = false;
    final store = MindSyncStore(
      api: MindSyncApi(
        baseUrl: 'https://example.test',
        client: MockClient((request) async {
          if (request.url.path == '/v1/me') {
            return http.Response('{"email":"a@example.com"}', 200);
          }
          if (request.url.path == '/v1/devices' && request.method == 'GET') {
            return http.Response(jsonEncode([
              {
                'device_id': 'dev-1', 'name': 'This PC', 'platform': 'windows', 'roles': ['controller', 'target'],
                'status': 'active', 'approved_by': null, 'online': true, 'created_at': '2026-12-21T00:00:00+00:00',
              },
            ]), 200);
          }
          if (request.url.path == '/v1/devices/dev-1' && request.method == 'DELETE') {
            return http.Response('', 204);
          }
          if (request.url.path == '/v1/devices' && request.method == 'POST') {
            registered = true;
            return http.Response('{}', 201);
          }
          return http.Response('{}', 404);
        }),
      ),
    );

    await store.restoreSession();
    expect(store.thisDeviceId, 'dev-1');

    store.removeDevice('dev-1');
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(store.sessionToken, isNull);
    expect(store.authStage, AuthFlowStage.welcome);
    expect(store.authNotice, contains('This device was removed from your account'));
    expect(registered, isFalse);
  });

  test('a failed device list sets a notice the screens can show', () async {
    SharedPreferences.setMockInitialValues({
      'mindsync.session_token': 'tok-1',
      'mindsync.session_email': 'a@example.com',
    });
    final store = MindSyncStore(
      api: MindSyncApi(
        baseUrl: 'https://example.test',
        client: MockClient((request) async {
          if (request.url.path == '/v1/me') {
            return http.Response('{"email":"a@example.com"}', 200);
          }
          if (request.url.path == '/v1/devices') {
            return http.Response('{"detail":"database is busy"}', 500);
          }
          return http.Response('{}', 404);
        }),
      ),
    );

    await store.restoreSession();

    expect(store.devicesNotice, contains('Could not load your devices'));
    expect(store.devicesNotice, contains('database is busy'));
  });

  test('a device list pushed over the connection updates the screens without a request', () {
    final store = MindSyncStore(
      api: MindSyncApi(
        baseUrl: 'https://example.test',
        client: MockClient((request) async => http.Response('{}', 404)),
      ),
    )..thisDeviceId = 'dev-2';
    var notified = 0;
    store.addListener(() => notified++);

    store.applyDeviceSnapshot([
      {'device_id': 'dev-1', 'name': 'Work PC', 'platform': 'windows', 'roles': ['controller', 'target'], 'status': 'active', 'online': true},
      {'device_id': 'dev-2', 'name': 'Phone', 'platform': 'android', 'roles': ['controller'], 'status': 'pending', 'online': true},
    ]);

    expect(store.devices.map((d) => d.name), ['Work PC']);
    expect(store.devices.single.online, isTrue);
    expect(store.pendingDevices.map((d) => d.id), ['dev-2']);
    expect(notified, greaterThan(0));

    // The server pushes again after the phone is approved.
    store.applyDeviceSnapshot([
      {'device_id': 'dev-1', 'name': 'Work PC', 'platform': 'windows', 'roles': ['controller', 'target'], 'status': 'active', 'online': true},
      {'device_id': 'dev-2', 'name': 'Phone', 'platform': 'android', 'roles': ['controller'], 'status': 'active', 'online': false},
    ]);

    expect(store.devices.map((d) => d.name), containsAll(['Work PC', 'Phone']));
    expect(store.pendingDevices, isEmpty);
    // This device always shows as online to itself, even if the server reports otherwise.
    expect(store.devices.firstWhere((d) => d.name == 'Phone').online, isTrue);
  });

  test('when the server cannot be reached the list stays as it was', () async {
    final store = MindSyncStore(
      api: MindSyncApi(
        baseUrl: 'https://example.test',
        client: MockClient((request) async {
          if (request.url.path == '/v1/me') {
            return http.Response('{"email":"a@example.com"}', 200);
          }
          throw http.ClientException('offline');
        }),
      ),
    );

    await store.restoreSession();

    expect(store.authStage, AuthFlowStage.authenticated);
    expect(store.devices, isEmpty);
  });
}
