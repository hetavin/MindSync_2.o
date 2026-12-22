import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mindsync/engine/models.dart';
import 'package:mindsync/services/chunked_download.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:mindsync/state/mind_sync_store.dart';

/// A fake computer on the account. It lists folders on the sync endpoint and answers file
/// requests from its [data] (a read is answered with the piece the request asks for).
class _Computer {
  _Computer({this.data = const [], this.listing, this.offline = false, this.failure});

  final List<int> data;
  final Map<String, dynamic>? listing;

  /// Refuse new requests as the server does for an offline computer.
  final bool offline;

  /// When set, every read fails with this reason.
  final String? failure;

  final List<String> calls = [];
  final List<Map<String, dynamic>> readPayloads = [];
  final Map<String, Map<String, dynamic>> _answers = {};
  int _seq = 0;

  late final MindSyncApi api = MindSyncApi(
    baseUrl: 'https://example.test',
    client: MockClient(_handle),
  );

  Future<http.Response> _handle(http.Request r) async {
    final path = r.url.path;
    calls.add('${r.method} $path');
    if (r.method == 'POST' && path == '/v1/devices/dev-pc/files') {
      return http.Response(jsonEncode(listing ?? {'path': '', 'entries': []}), 200);
    }
    if (r.method == 'POST' && path == '/v1/devices/dev-pc/file-requests') {
      if (offline) {
        return http.Response(
          '{"detail":"This computer is offline. Open MindSync on it and try again."}',
          409,
        );
      }
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      final payload = Map<String, dynamic>.from(body['payload'] as Map);
      readPayloads.add(payload);
      final id = 'req-${++_seq}';
      _answers[id] = _answer(id, payload);
      return http.Response(jsonEncode({'request_id': id, 'status': 'processing'}), 201);
    }
    if (r.method == 'GET' && path.startsWith('/v1/file-requests/')) {
      final id = path.split('/').last;
      return http.Response(jsonEncode(_answers[id]), 200);
    }
    return http.Response('{"detail":"unexpected ${r.method} $path"}', 500);
  }

  Map<String, dynamic> _answer(String id, Map<String, dynamic> payload) {
    if (failure != null) {
      return {'request_id': id, 'status': 'failed', 'op': 'read', 'result': null, 'error': failure};
    }
    final offset = (payload['offset'] as num).toInt();
    final length = (payload['length'] as num).toInt();
    final end = min(offset + length, data.length);
    return {
      'request_id': id,
      'status': 'completed',
      'op': 'read',
      'error': null,
      'result': {
        'path': payload['path'],
        'size': data.length,
        'offset': offset,
        'length': end - offset,
        'eof': end >= data.length,
        'modified_at': 'v1',
        'content_b64': base64Encode(data.sublist(offset, end)),
      },
    };
  }
}

FileEntry _file(String id, {int size = 0}) => FileEntry(
      id: id,
      name: id.split('\\').last,
      isFolder: false,
      metaText: '5 MB · 2026-12-01',
      dateLabel: '2026-12-01',
      sizeBytes: size,
    );

DeviceInfo _computer({required bool online, DeviceKind kind = DeviceKind.windows}) => DeviceInfo(
      id: 'dev-pc',
      name: 'Viper',
      platformLabel: 'Windows 11',
      kind: kind,
      online: online,
      lastSeen: 'now',
    );

void main() {
  late Directory dir;
  late IoDownloadSink sink;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mindsync_wire_');
    sink = IoDownloadSink(saveDir: '${dir.path}\\out', tempDir: dir);
  });

  tearDown(() {
    dir.deleteSync(recursive: true);
  });

  MindSyncStore storeFor(_Computer pc, {bool online = true, DeviceKind kind = DeviceKind.windows}) {
    final store = MindSyncStore(
      api: pc.api,
      downloadSink: sink,
      fileRequestPollInterval: const Duration(milliseconds: 1),
    );
    store.sessionToken = 'tok';
    store.devices.add(_computer(online: online, kind: kind));
    store.devices.add(DeviceInfo(
      id: 'dev-phone',
      name: 'This phone',
      platformLabel: 'Android',
      kind: DeviceKind.phone,
      online: true,
      lastSeen: 'now',
      isThisDevice: true,
    ));
    addTearDown(store.dispose);
    return store;
  }

  group('real download through the store', () {
    test('a file on an online computer is downloaded in pieces through file requests and saved', () async {
      final data = List<int>.generate(5 * 1024 * 1024 + 9, (i) => i % 200);
      final pc = _Computer(data: data);
      final store = storeFor(pc);
      const path = r'C:\Users\me\Documents\movie.bin';

      await store.startFileTransfers(
        files: [_file(path, size: data.length)],
        sourceDeviceName: 'Viper',
        destDeviceName: 'This phone',
        downloadSink: sink,
      );

      final job = store.transfers.single;
      expect(job.completed, isTrue);
      expect(job.error, isNull);
      expect(job.transferredLabel, 'done');
      expect(File(job.savedPath!).readAsBytesSync(), data);

      // Three pieces of 2 MB, each asked from the computer at its own offset.
      expect(pc.readPayloads.map((p) => p['offset']), unorderedEquals([0, chunkBytes, 2 * chunkBytes]));
      for (final p in pc.readPayloads) {
        expect(p['path'], path);
        expect(p['length'], chunkBytes);
      }
      expect(pc.calls.where((c) => c == 'POST /v1/devices/dev-pc/file-requests'), hasLength(3));
    });

    test('a file picked from a listed folder is downloaded by its full path', () async {
      final pc = _Computer(
        data: List<int>.generate(9, (i) => i),
        listing: {
          'path': r'C:\Users\me\Documents',
          'entries': [
            {'name': 'a.txt', 'is_dir': false, 'size': 9, 'modified': '2026-12-01T10:00:00Z'},
            {'name': 'Photos', 'is_dir': true, 'size': 0, 'modified': '2026-11-30T08:00:00Z'},
          ],
        },
      );
      final store = storeFor(pc);

      await store.remoteFiles(deviceId: 'dev-pc', op: 'list', path: r'C:\Users\me\Documents');
      final rows = store.getFilesForDevice('dev-pc', ['Users', 'me', 'Documents']);
      expect(rows.map((r) => r.id), [r'C:\Users\me\Documents\a.txt', r'C:\Users\me\Documents\Photos']);
      expect(rows[0].metaText, '9 B · 2026-12-01');
      expect(rows[1].isFolder, isTrue);
      expect(rows[1].metaText, 'Folder · 2026-11-30');

      await store.startFileTransfers(
        files: [rows[0]],
        sourceDeviceName: 'Viper',
        destDeviceName: 'This phone',
        downloadSink: sink,
      );

      final job = store.transfers.single;
      expect(job.completed, isTrue);
      expect(pc.readPayloads.single['path'], r'C:\Users\me\Documents\a.txt');
      expect(File(job.savedPath!).readAsBytesSync(), List<int>.generate(9, (i) => i));
    });

    test('a computer that refuses the request shows its reason and keeps nothing', () async {
      final pc = _Computer(data: List<int>.filled(10, 1), offline: true);
      final store = storeFor(pc);

      await store.startFileTransfers(
        files: [_file(r'C:\Users\me\Documents\a.txt', size: 10)],
        sourceDeviceName: 'Viper',
        destDeviceName: 'This phone',
        downloadSink: sink,
      );

      final job = store.transfers.single;
      expect(job.completed, isFalse);
      expect(job.transferredLabel, 'failed');
      expect(job.error, contains('offline'));
      expect(pc.readPayloads, isEmpty);
    });

    test('a read the computer fails (for example remote access is paused) shows that reason', () async {
      final pc = _Computer(data: List<int>.filled(10, 1), failure: 'Remote access is paused on this computer.');
      final store = storeFor(pc);

      await store.startFileTransfers(
        files: [_file(r'C:\Users\me\Documents\a.txt', size: 10)],
        sourceDeviceName: 'Viper',
        destDeviceName: 'This phone',
        downloadSink: sink,
      );

      final job = store.transfers.single;
      expect(job.completed, isFalse);
      expect(job.error, contains('paused'));
      expect(dir.listSync().where((e) => e.path.endsWith('.part')), isEmpty);
    });

    test('without a session the download fails with a sign-in message and sends nothing', () async {
      final pc = _Computer(data: List<int>.filled(10, 1));
      final store = storeFor(pc)..sessionToken = null;

      await store.startFileTransfers(
        files: [_file(r'C:\Users\me\Documents\a.txt', size: 10)],
        sourceDeviceName: 'Viper',
        destDeviceName: 'This phone',
        downloadSink: sink,
      );

      expect(store.transfers.single.error, contains('Sign in again'));
      expect(pc.calls, isEmpty);
    });
  });

  group('the simulated path is kept where a real download does not apply', () {
    test('an offline computer keeps the simulated progress and sends no request', () async {
      final pc = _Computer(data: List<int>.filled(10, 1));
      final store = storeFor(pc, online: false);

      await store.startFileTransfers(
        files: [_file(r'C:\Users\me\Documents\a.txt', size: 10)],
        sourceDeviceName: 'Viper',
        destDeviceName: 'This phone',
      );

      final job = store.transfers.single;
      expect(job.progress, 0.12);
      expect(job.completed, isFalse);
      expect(pc.calls, isEmpty);
      store.cancelActiveTransfers();
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });

    test('a demo file on an online computer keeps the simulated progress', () async {
      final pc = _Computer(data: List<int>.filled(10, 1));
      final store = storeFor(pc);

      await store.startFileTransfers(
        files: [_file('f1', size: 10)],
        sourceDeviceName: 'Viper',
        destDeviceName: 'This phone',
      );

      expect(store.transfers.single.progress, 0.12);
      expect(pc.calls, isEmpty);
      store.cancelActiveTransfers();
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });

    test('a file sent to another computer keeps the simulated progress', () async {
      final pc = _Computer(data: List<int>.filled(10, 1));
      final store = storeFor(pc);

      await store.startFileTransfers(
        files: [_file(r'C:\Users\me\Documents\a.txt', size: 10)],
        sourceDeviceName: 'Viper',
        destDeviceName: 'Laptop',
      );

      expect(store.transfers.single.progress, 0.12);
      expect(pc.calls, isEmpty);
      store.cancelActiveTransfers();
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });

    test('a phone is never treated as a real computer to download from', () async {
      final pc = _Computer(data: List<int>.filled(10, 1));
      final store = storeFor(pc, kind: DeviceKind.phone);

      await store.startFileTransfers(
        files: [_file(r'C:\Users\me\Documents\a.txt', size: 10)],
        sourceDeviceName: 'Viper',
        destDeviceName: 'This phone',
      );

      expect(store.transfers.single.progress, 0.12);
      expect(pc.calls, isEmpty);
      store.cancelActiveTransfers();
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
  });

  group('the file listing kept for the Files screen', () {
    test('only a folder that was really listed is shown, and only under its own path', () async {
      final pc = _Computer(
        listing: {
          'path': r'C:\Users\me\Documents',
          'entries': [
            {'name': 'a.txt', 'is_dir': false, 'size': 2048, 'modified': '2026-12-01T10:00:00Z'},
          ],
        },
      );
      final store = storeFor(pc);

      expect(store.getFilesForDevice('dev-pc', ['Documents']), isEmpty, reason: 'nothing listed yet');

      await store.remoteFiles(deviceId: 'dev-pc', op: 'list', path: r'C:\Users\me\Documents');

      expect(store.getFilesForDevice('dev-pc', ['Documents']).single.metaText, '2 KB · 2026-12-01');
      expect(store.getFilesForDevice('dev-pc', ['Users', 'me', 'Documents']), hasLength(1));
      expect(store.getFilesForDevice('dev-pc', ['Music']), isEmpty);
      expect(store.getFilesForDevice('dev-pc', const []), isEmpty);
      expect(store.getFilesForDevice('dev-other', ['Documents']), isEmpty);
    });

    test('a drives listing does not replace the folder listing', () async {
      final pc = _Computer(
        listing: {
          'path': r'C:\Users\me\Documents',
          'entries': [
            {'name': 'a.txt', 'is_dir': false, 'size': 1, 'modified': '2026-12-01T10:00:00Z'},
          ],
        },
      );
      final store = storeFor(pc);
      await store.remoteFiles(deviceId: 'dev-pc', op: 'list', path: r'C:\Users\me\Documents');
      await store.remoteFiles(deviceId: 'dev-pc', op: 'drives');

      expect(store.getFilesForDevice('dev-pc', ['Documents']), hasLength(1));
    });
  });
}
