import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/engine/models.dart';
import 'package:mindsync/services/chunked_download.dart';
import 'package:mindsync/state/mind_sync_store.dart';
import 'package:mindsync/theme/mindsync_theme.dart';
import 'package:mindsync/widgets/transfer_widgets.dart';

FileTransferJob _job({
  double progress = 0.4,
  bool completed = false,
  bool cancelled = false,
  String? error,
  String? savedPath,
}) {
  final job = FileTransferJob(
    id: 'tx_test',
    fileName: 'report.pdf',
    sourceDeviceName: 'Viper',
    destDeviceName: 'This phone',
    totalLabel: '5 MB',
    transferredLabel: '40%',
    progress: progress,
    completed: completed,
    cancelled: cancelled,
  );
  job.error = error;
  job.savedPath = savedPath;
  return job;
}

Widget _host(Widget child) => MaterialApp(
      theme: MindSyncTheme.build(MindSyncColors.light),
      home: Scaffold(
        body: Padding(padding: const EdgeInsets.all(16), child: child),
      ),
    );

FileEntry _file(String name) => FileEntry(
      id: name,
      name: name,
      isFolder: false,
      metaText: '5 MB · Documents',
      dateLabel: 'today',
      sizeBytes: 5 * 1024 * 1024,
    );

void main() {
  group('transferStatusOf', () {
    test('reads the status from the job flags', () {
      expect(transferStatusOf(_job()), TransferStatus.running);
      expect(transferStatusOf(_job(error: 'link dropped')), TransferStatus.failed);
      expect(transferStatusOf(_job(cancelled: true)), TransferStatus.cancelled);
      expect(transferStatusOf(_job(completed: true, progress: 1.0)), TransferStatus.done);
    });

    test('a saved file stays done even when a cancel arrived late', () {
      expect(transferStatusOf(_job(completed: true, cancelled: true, progress: 1.0)), TransferStatus.done);
    });
  });

  group('TransferJobRow', () {
    testWidgets('running: shows progress and Cancel, not Retry', (tester) async {
      var cancelled = 0;
      await tester.pumpWidget(_host(TransferJobRow(
        job: _job(progress: 0.4),
        onCancel: () => cancelled++,
        onRetry: () {},
      )));

      expect(find.text('report.pdf'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);
      expect(find.text('40%'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.byKey(const Key('transfer-cancel')), findsOneWidget);
      expect(find.byKey(const Key('transfer-retry')), findsNothing);

      await tester.tap(find.byKey(const Key('transfer-cancel')));
      expect(cancelled, 1);
    });

    testWidgets('failed: shows the reason and Retry, not Cancel', (tester) async {
      var retried = 0;
      await tester.pumpWidget(_host(TransferJobRow(
        job: _job(progress: 0.2, error: 'The computer did not answer in time.'),
        onCancel: () {},
        onRetry: () => retried++,
      )));

      expect(find.text('Failed'), findsOneWidget);
      expect(find.text('The computer did not answer in time.'), findsOneWidget);
      expect(find.byKey(const Key('transfer-retry')), findsOneWidget);
      expect(find.byKey(const Key('transfer-cancel')), findsNothing);

      await tester.tap(find.byKey(const Key('transfer-retry')));
      expect(retried, 1);
    });

    testWidgets('done with a saved path: shows where it was saved and no buttons', (tester) async {
      await tester.pumpWidget(_host(TransferJobRow(
        job: _job(completed: true, progress: 1.0, savedPath: r'C:\Users\me\Downloads\MindSync\report.pdf'),
        onCancel: () {},
        onRetry: () {},
      )));

      expect(find.text('Done'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);
      expect(find.text(r'Saved to C:\Users\me\Downloads\MindSync\report.pdf'), findsOneWidget);
      expect(find.byKey(const Key('transfer-cancel')), findsNothing);
      expect(find.byKey(const Key('transfer-retry')), findsNothing);
    });

    testWidgets('done without a saved path (demo transfer): no saved line', (tester) async {
      await tester.pumpWidget(_host(TransferJobRow(
        job: _job(completed: true, progress: 1.0),
        onCancel: () {},
        onRetry: () {},
      )));

      expect(find.text('Done'), findsOneWidget);
      expect(find.textContaining('Saved to'), findsNothing);
      expect(find.byKey(const Key('transfer-cancel')), findsNothing);
      expect(find.byKey(const Key('transfer-retry')), findsNothing);
    });

    testWidgets('cancelled: says nothing was kept and shows no buttons', (tester) async {
      await tester.pumpWidget(_host(TransferJobRow(
        job: _job(cancelled: true, progress: 0.3),
        onCancel: () {},
        onRetry: () {},
      )));

      expect(find.text('Cancelled'), findsOneWidget);
      expect(find.text('Stopped. Nothing was kept.'), findsOneWidget);
      expect(find.byKey(const Key('transfer-cancel')), findsNothing);
      expect(find.byKey(const Key('transfer-retry')), findsNothing);
    });
  });

  group('store cancel and retry on a real download', () {
    late Directory dir;
    late IoDownloadSink sink;
    late MindSyncStore store;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('mindsync_txui_');
      sink = IoDownloadSink(saveDir: '${dir.path}\\out', tempDir: dir);
      store = MindSyncStore();
    });

    tearDown(() {
      store.dispose();
      dir.deleteSync(recursive: true);
    });

    test('cancelTransfer stops a running download and keeps its row as cancelled', () async {
      final gate = Completer<void>();
      final data = List<int>.generate(5 * 1024 * 1024 + 9, (i) => i % 200);
      ChunkFetcher computer(List<int> bytes) => (offset) async {
            if (offset > 0) await gate.future;
            final end = offset + chunkBytes < bytes.length ? offset + chunkBytes : bytes.length;
            return {
              'size': bytes.length,
              'modified_at': 'v1',
              'eof': end >= bytes.length,
              'content_b64': base64Encode(bytes.sublist(offset, end)),
            };
          };

      final pending = store.startFileTransfers(
        files: [_file('movie.bin')],
        sourceDeviceName: 'Viper',
        destDeviceName: 'This phone',
        chunkFetcher: (_) => computer(data),
        downloadSink: sink,
      );
      final job = store.transfers.single;
      expect(transferStatusOf(job), TransferStatus.running);

      store.cancelTransfer(job);
      gate.complete();
      await pending;

      expect(store.transfers, contains(job));
      expect(job.completed, isFalse);
      expect(job.savedPath, isNull);
      expect(transferStatusOf(job), TransferStatus.cancelled);
    });

    test('retryTransfer runs a failed download again on the same row', () async {
      final data = utf8.encode('hello from the computer');
      var attempts = 0;
      final pending = store.startFileTransfers(
        files: [_file('note.txt')],
        sourceDeviceName: 'Viper',
        destDeviceName: 'This phone',
        chunkFetcher: (_) => (offset) async {
          attempts++;
          if (attempts == 1) throw StateError('link dropped');
          return {
            'size': data.length,
            'modified_at': 'v1',
            'eof': true,
            'content_b64': base64Encode(data),
          };
        },
        downloadSink: sink,
      );
      await pending;

      final job = store.transfers.single;
      expect(transferStatusOf(job), TransferStatus.failed);
      expect(job.error, contains('link dropped'));

      await store.retryTransfer(job);

      expect(store.transfers.length, 1);
      expect(transferStatusOf(job), TransferStatus.done);
      expect(job.error, isNull);
      expect(job.savedPath, isNotNull);
      expect(File(job.savedPath!).readAsStringSync(), 'hello from the computer');
      expect(attempts, 2);
    });

    test('retryTransfer does nothing for a job that did not fail', () async {
      final data = utf8.encode('done at once');
      await store.startFileTransfers(
        files: [_file('ok.txt')],
        sourceDeviceName: 'Viper',
        destDeviceName: 'This phone',
        chunkFetcher: (_) => (offset) async => {
              'size': data.length,
              'modified_at': 'v1',
              'eof': true,
              'content_b64': base64Encode(data),
            },
        downloadSink: sink,
      );
      final job = store.transfers.single;
      expect(transferStatusOf(job), TransferStatus.done);

      await store.retryTransfer(job);
      expect(transferStatusOf(job), TransferStatus.done);
      expect(job.savedPath, isNotNull);
    });
  });
}
