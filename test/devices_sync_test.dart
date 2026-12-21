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
