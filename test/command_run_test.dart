import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/engine/models.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:mindsync/state/mind_sync_store.dart';

/// A fake account API. It records each file request a real computer is sent and answers it at once:
/// completed, or failed with [failure] as the computer's reason.
class _FakeApi extends MindSyncApi {
  _FakeApi({this.failure}) : super(baseUrl: 'https://example.test');

  final String? failure;
  final List<({String deviceId, String op, Map<String, dynamic> payload})> requests = [];

  @override
  Future<FileRequestStatus> createFileRequest({
    required String token,
    required String deviceId,
    required String op,
    Map<String, dynamic> payload = const <String, dynamic>{},
  }) async {
    requests.add((deviceId: deviceId, op: op, payload: Map<String, dynamic>.from(payload)));
    return FileRequestStatus(requestId: 'req-${requests.length}', status: 'processing');
  }

  @override
  Future<FileRequestStatus> fileRequestStatus({required String token, required String requestId}) async {
    if (failure != null) {
      return FileRequestStatus(requestId: requestId, status: 'failed', error: failure);
    }
    return FileRequestStatus(requestId: requestId, status: 'completed', result: const {'ok': true});
  }
}

/// A Windows computer on the account that is online and accepts commands. It is not this device.
DeviceInfo _computer() => DeviceInfo(
      id: 'dev-pc',
      name: 'Viper',
      platformLabel: 'Windows 11',
      kind: DeviceKind.windows,
      online: true,
      lastSeen: 'now',
      acceptsRemoteCommands: true,
    );

MindSyncStore _storeFor(_FakeApi api, {List<DeviceInfo> devices = const []}) {
  final store = MindSyncStore(api: api, fileRequestPollInterval: const Duration(milliseconds: 1));
  store.sessionToken = 'tok';
  store.devices.add(_computer());
  store.devices.addAll(devices);
  addTearDown(store.dispose);
  return store;
}

/// Waits until the run leaves the running state (done, failed or denied).
Future<void> _untilFinished(RunRecord run) async {
  for (var i = 0; i < 1000 && run.status == RunBadgeStatus.running; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  group('a real remote computer', () {
    test('lock is sent as a launch request and the run ends done', () async {
      final api = _FakeApi();
      final store = _storeFor(api);

      final run = store.startPlanRun(store.evaluateCommand('lock my pc', forcedDeviceId: 'dev-pc'));
      await _untilFinished(run);

      expect(api.requests.length, 1);
      expect(api.requests.single.deviceId, 'dev-pc');
      expect(api.requests.single.op, 'launch');
      expect(api.requests.single.payload, {'action': 'lock'});
      expect(run.status, RunBadgeStatus.done);
    });

    test('open chrome is sent as a launch request for that app', () async {
      final api = _FakeApi();
      final store = _storeFor(api);

      final run = store.startPlanRun(store.evaluateCommand('open chrome on my pc', forcedDeviceId: 'dev-pc'));
      await _untilFinished(run);

      expect(api.requests.single.op, 'launch');
      expect(api.requests.single.payload, {'action': 'open_app', 'app': 'chrome'});
      expect(run.status, RunBadgeStatus.done);
    });

    test('a command the computer cannot do fails the run and the step shows the reason', () async {
      final api = _FakeApi();
      final store = _storeFor(api);

      final run = store.startPlanRun(store.evaluateCommand('open sales report', forcedDeviceId: 'dev-pc'));
      await _untilFinished(run);

      expect(run.status, RunBadgeStatus.failed);
      final find = run.steps.first;
      expect(find.tool, 'fs.find');
      expect(find.status, StepStatus.failed);
      const reason = "This computer can't do that from the command bar yet.";
      expect(find.error, contains(reason));
      expect(find.subtitle, contains(reason));
      expect(run.steps.last.status, StepStatus.skipped);
      expect(api.requests, isEmpty, reason: 'a refused command is never sent to the computer');
    });

    test('the computer refusing a request shows its reason on the step', () async {
      final api = _FakeApi(failure: "'chrome' is not installed on this computer.");
      final store = _storeFor(api);

      final run = store.startPlanRun(store.evaluateCommand('open chrome on my pc', forcedDeviceId: 'dev-pc'));
      await _untilFinished(run);

      expect(run.status, RunBadgeStatus.failed);
      expect(run.steps.single.error, "'chrome' is not installed on this computer.");
    });
  });

  group('this phone', () {
    test('a lock on this phone is refused with a reason and nothing is sent', () async {
      final api = _FakeApi();
      final phone = DeviceInfo(
        id: 'dev-phone',
        name: 'This phone',
        platformLabel: 'Android',
        kind: DeviceKind.phone,
        online: true,
        lastSeen: 'now',
        isThisDevice: true,
        acceptsRemoteCommands: true,
      );
      final store = _storeFor(api, devices: [phone]);

      final run = store.startPlanRun(store.evaluateCommand('lock the screen', forcedDeviceId: 'dev-phone'));
      await _untilFinished(run);

      expect(run.status, RunBadgeStatus.failed);
      expect(run.steps.single.error, "This phone can't do that.");
      expect(api.requests, isEmpty);
    });
  });
}
