import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/engine/models.dart';
import 'package:mindsync/services/chunked_download.dart';
import 'package:mindsync/state/mind_sync_store.dart';

FileEntry _file(String name) => FileEntry(
      id: name,
      name: name,
      isFolder: false,
      metaText: '5 MB · Documents',
      dateLabel: 'today',
      sizeBytes: 5 * 1024 * 1024,
    );

/// A computer that serves [data] in pieces. When [gate] is given, every piece after the first waits for it.
ChunkFetcher _computer(List<int> data, {Future<void>? gate}) => (offset) async {
      if (gate != null && offset > 0) await gate;
      final end = min(offset + chunkBytes, data.length);
      return {
        'size': data.length,
        'modified_at': 'v1',
        'eof': end >= data.length,
        'content_b64': base64Encode(data.sublist(offset, end)),
      };
    };

void main() {
  late Directory dir;
  late IoDownloadSink sink;
  late MindSyncStore store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mindsync_tx_');
    sink = IoDownloadSink(saveDir: '${dir.path}\\out', tempDir: dir);
    store = MindSyncStore();
  });

  tearDown(() {
    store.dispose();
    dir.deleteSync(recursive: true);
  });

  test('a file with a fetcher is really downloaded and saved', () async {
    final data = List<int>.generate(5 * 1024 * 1024 + 9, (i) => i % 200);
    await store.startFileTransfers(
      files: [_file('movie.bin')],
      sourceDeviceName: 'Viper',
      destDeviceName: 'This phone',
      chunkFetcher: (_) => _computer(data),
      downloadSink: sink,
    );

    final job = store.transfers.single;
    expect(job.completed, isTrue);
    expect(job.progress, 1.0);
    expect(job.transferredLabel, 'done');
    expect(job.error, isNull);
    expect(File(job.savedPath!).readAsBytesSync(), data);
  });

  test('a download that fails shows the reason and keeps nothing', () async {
    await store.startFileTransfers(
      files: [_file('broken.bin')],
      sourceDeviceName: 'Viper',
      destDeviceName: 'This phone',
      chunkFetcher: (_) => (offset) => Future<Map<String, dynamic>>.error(
            const FileSystemException('The computer went offline.'),
          ),
      downloadSink: sink,
    );

    final job = store.transfers.single;
    expect(job.completed, isFalse);
    expect(job.transferredLabel, 'failed');
    expect(job.error, contains('went offline'));
    expect(Directory('${dir.path}\\out').existsSync(), isFalse);
    expect(dir.listSync().where((e) => e.path.endsWith('.part')), isEmpty);
  });

  test('cancelling a real download stops it and keeps nothing', () async {
    final gate = Completer<void>();
    final data = List<int>.filled(6 * 1024 * 1024, 4);
    final running = store.startFileTransfers(
      files: [_file('slow.bin')],
      sourceDeviceName: 'Viper',
      destDeviceName: 'This phone',
      chunkFetcher: (_) => _computer(data, gate: gate.future),
      downloadSink: sink,
    );

    // The first piece lands; the later pieces wait behind the gate.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(store.transfers.single.completed, isFalse);

    store.cancelActiveTransfers();
    gate.complete();
    await running;

    expect(store.transfers, isEmpty);
    expect(Directory('${dir.path}\\out').existsSync(), isFalse);
    expect(dir.listSync().where((e) => e.path.endsWith('.part')), isEmpty);
  });

  test('without a fetcher a transfer keeps the simulated progress it always had', () async {
    await store.startFileTransfers(
      files: [_file('a.txt')],
      sourceDeviceName: 'Viper',
      destDeviceName: 'This phone',
    );
    final job = store.transfers.single;
    expect(job.progress, 0.12);
    expect(job.completed, isFalse);
    expect(job.savedPath, isNull);

    store.cancelActiveTransfers();
    await Future<void>.delayed(const Duration(milliseconds: 400)); // let the simulated timer stop itself
    expect(store.transfers, isEmpty);
  });
}
