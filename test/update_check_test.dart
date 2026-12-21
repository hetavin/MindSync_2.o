import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mindsync/config/app_version.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:mindsync/state/mind_sync_store.dart';

void main() {
  test('a newer version on the server becomes the available update', () async {
    final store = MindSyncStore(
      api: MindSyncApi(
        client: MockClient((_) async => http.Response(
            '{"platform":"windows","latest":"99.0.0","download_url":null}', 200)),
      ),
    );
    await store.checkForUpdate();
    expect(store.availableUpdate?.version, '99.0.0');
    store.dispose();
  });

  test('an unreachable server leaves no update and retries later', () async {
    var calls = 0;
    final store = MindSyncStore(
      api: MindSyncApi(
        client: MockClient((_) async {
          calls++;
          throw http.ClientException('offline');
        }),
      ),
    );
    await store.checkForUpdate();
    expect(store.availableUpdate, isNull);
    expect(calls, 1);
    store.dispose();
  });

  test('the same version is not announced', () async {
    final store = MindSyncStore(
      api: MindSyncApi(
        client: MockClient((_) async => http.Response(
            '{"platform":"windows","latest":"$kAppVersion","download_url":null}', 200)),
      ),
    );
    await store.checkForUpdate();
    expect(store.availableUpdate, isNull);
    store.dispose();
  });
}
