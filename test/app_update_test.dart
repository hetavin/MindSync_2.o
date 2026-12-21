import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mindsync/config/app_version.dart';
import 'package:mindsync/services/app_update.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:mindsync/state/mind_sync_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

MindSyncApi _serverReporting(String? latest, {String? url}) {
  return MindSyncApi(
    baseUrl: 'https://example.test',
    client: MockClient((request) async {
      expect(request.url.path, '/v1/app/update');
      return http.Response(
        '{"platform":"windows","latest":${latest == null ? 'null' : '"$latest"'},'
        '"download_url":${url == null ? 'null' : '"$url"'}}',
        200,
      );
    }),
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('isNewerVersion', () {
    test('a higher number is newer', () {
      expect(isNewerVersion('1.0.1', '1.0.0'), isTrue);
      expect(isNewerVersion('2.0.0', '1.9.9'), isTrue);
    });

    test('numbers are compared as numbers, not text', () {
      expect(isNewerVersion('1.0.10', '1.0.9'), isTrue);
      expect(isNewerVersion('1.0.9', '1.0.10'), isFalse);
    });

    test('the same or an older version is not newer', () {
      expect(isNewerVersion('1.0.0', '1.0.0'), isFalse);
      expect(isNewerVersion('0.9.9', '1.0.0'), isFalse);
    });

    test('a build number after + is ignored', () {
      expect(isNewerVersion('1.0.0+5', '1.0.0+1'), isFalse);
      expect(isNewerVersion('1.0.1+1', '1.0.0+9'), isTrue);
    });

    test('a short version compares with zeros filled in', () {
      expect(isNewerVersion('1.1', '1.0.5'), isTrue);
      expect(isNewerVersion('1.0', '1.0.0'), isFalse);
    });

    test('unreadable versions are never treated as newer', () {
      expect(isNewerVersion('next', '1.0.0'), isFalse);
      expect(isNewerVersion('1.0.1', ''), isFalse);
    });
  });

  test('checkAppUpdate returns the latest build and its download link', () async {
    final update = await _serverReporting('1.0.2', url: 'https://downloads.example.com/setup.exe')
        .checkAppUpdate('windows');

    expect(update?.version, '1.0.2');
    expect(update?.downloadUrl, 'https://downloads.example.com/setup.exe');
  });

  test('checkAppUpdate returns null when the server has no version for the platform', () async {
    expect(await _serverReporting(null).checkAppUpdate('android'), isNull);
  });

  test('the store offers an update only when the server has a newer build', () async {
    final newer = MindSyncStore(api: _serverReporting(_bumped(kAppVersion)));
    await newer.checkForUpdate();
    expect(newer.availableUpdate, isNotNull);

    final same = MindSyncStore(api: _serverReporting(kAppVersion));
    await same.checkForUpdate();
    expect(same.availableUpdate, isNull);
  });

  test('a failed update check shows no notice and does not throw', () async {
    final store = MindSyncStore(
      api: MindSyncApi(
        baseUrl: 'https://example.test',
        client: MockClient((request) async => throw http.ClientException('offline')),
      ),
    );
    await store.checkForUpdate();
    expect(store.availableUpdate, isNull);
  });
}

/// A version one patch above [version], for a server that is ahead of this build.
String _bumped(String version) {
  final parts = version.split('.').map(int.parse).toList();
  parts[2] += 1;
  return parts.join('.');
}
