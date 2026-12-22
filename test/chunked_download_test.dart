import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/services/chunked_download.dart';

class _TempSink implements DownloadSink {
  _TempSink(this.dir);
  final Directory dir;
  final saved = <String, List<int>>{};
  final discarded = <String>[];
  final awake = <bool>[];

  @override
  Future<void> keepAwake(bool on) async => awake.add(on);

  @override
  Future<String> tempPath() async => File('${dir.path}/dl-${DateTime.now().microsecondsSinceEpoch}.part').path;
  @override
  Future<String> save(String name, String tempPath) async {
    saved[name] = await File(tempPath).readAsBytes();
    return 'Downloads/MindSync/$name';
  }

  @override
  Future<void> discard(String tempPath) async {
    discarded.add(tempPath);
    final f = File(tempPath);
    if (f.existsSync()) f.deleteSync();
  }
}

const _chunk = 2 * 1024 * 1024;

/// Fake computer "read" op: serves [data] in 2 MB pieces, answering in a
/// shuffled order (random delays) like parallel relay requests do.
ChunkFetcher _fakeComputer(List<int> data, {String Function(int offset)? version}) {
  final rnd = Random(7);
  return (offset) async {
    await Future<void>.delayed(Duration(milliseconds: rnd.nextInt(15)));
    final end = min(offset + _chunk, data.length);
    return {
      'size': data.length,
      'offset': offset,
      'length': end - offset,
      'eof': end >= data.length,
      'modified_at': version?.call(offset) ?? '2026-12-02T10:00:00Z',
      'content_b64': base64Encode(data.sublist(offset, end)),
    };
  };
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('mindsync_dl_'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('reassembles a multi-chunk file exactly, with progress', () async {
    final data = List<int>.generate(5 * 1024 * 1024 + 321, (i) => i % 251);
    final sink = _TempSink(dir);
    final progress = <int>[];
    final where = await downloadInChunks(
      name: 'big.bin',
      fetchChunk: _fakeComputer(data),
      sink: sink,
      onProgress: (done, total) {
        expect(total, data.length);
        progress.add(done);
      },
    );
    expect(where, 'Downloads/MindSync/big.bin');
    expect(sink.saved['big.bin'], data);
    expect(progress.last, data.length);
    expect(sink.discarded, isEmpty);
    expect(sink.awake, [true, false]); // screen kept on only while downloading
  });

  test('a file that changes on the computer mid-download is not saved', () async {
    final data = List<int>.filled(5 * 1024 * 1024, 1);
    final sink = _TempSink(dir);
    await expectLater(
      downloadInChunks(
        name: 'changing.bin',
        fetchChunk: _fakeComputer(data, version: (o) => o == 0 ? 'v1' : 'v2'),
        sink: sink,
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(sink.saved, isEmpty);
    expect(sink.discarded, hasLength(1));
    expect(sink.awake, [true, false]); // released after a failure too
  });

  test('small files take a single request', () async {
    final sink = _TempSink(dir);
    var calls = 0;
    final fetch = _fakeComputer(utf8.encode('hello'));
    await downloadInChunks(name: 'a.txt', fetchChunk: (o) => (calls++, fetch(o)).$2, sink: sink);
    expect(calls, 1);
    expect(utf8.decode(sink.saved['a.txt']!), 'hello');
  });

  test('cancelling part way keeps nothing and discards the partial file', () async {
    final data = List<int>.filled(6 * 1024 * 1024, 9);
    final sink = _TempSink(dir);
    var cancelled = false;
    final fetch = _fakeComputer(data);
    await expectLater(
      downloadInChunks(
        name: 'stopped.bin',
        fetchChunk: (offset) async {
          final piece = await fetch(offset);
          cancelled = true; // the user cancels while the first pieces are in
          return piece;
        },
        sink: sink,
        isCancelled: () => cancelled,
      ),
      throwsA(isA<DownloadCancelled>()),
    );
    expect(sink.saved, isEmpty);
    expect(sink.discarded, hasLength(1));
    expect(sink.awake, [true, false]);
  });

  test('a cancel that lands after the last piece still saves nothing', () async {
    final data = List<int>.filled(100, 3);
    final sink = _TempSink(dir);
    var cancelled = false;
    final fetch = _fakeComputer(data);
    await expectLater(
      downloadInChunks(
        name: 'late.bin',
        fetchChunk: (offset) async {
          final piece = await fetch(offset);
          cancelled = true; // the only piece is in; the user cancels before the save
          return piece;
        },
        sink: sink,
        isCancelled: () => cancelled,
      ),
      throwsA(isA<DownloadCancelled>()),
    );
    expect(sink.saved, isEmpty);
    expect(sink.discarded, hasLength(1));
  });

  test('safeFileName keeps a computer name usable as a local file name', () {
    expect(safeFileName(r'..\..\evil:name?.txt'), '.._.._evil_name_.txt');
    expect(safeFileName('report.pdf'), 'report.pdf');
    expect(safeFileName('..'), 'download');
    expect(safeFileName('   '), 'download');
  });

  test('the desktop sink moves the file into the save folder and never overwrites', () async {
    final sink = IoDownloadSink(saveDir: '${dir.path}/out', tempDir: dir);

    final first = await sink.tempPath();
    File(first).writeAsStringSync('first');
    final where1 = await sink.save('report.txt', first);
    expect(File(where1).readAsStringSync(), 'first');
    expect(File(first).existsSync(), isFalse);

    final second = await sink.tempPath();
    File(second).writeAsStringSync('second');
    final where2 = await sink.save('report.txt', second);
    expect(where2, endsWith('report (2).txt'));
    expect(File(where2).readAsStringSync(), 'second');
    expect(File(where1).readAsStringSync(), 'first');
  });

  test('the desktop sink discards a temp file', () async {
    final sink = IoDownloadSink(saveDir: '${dir.path}/out', tempDir: dir);
    final tmp = await sink.tempPath();
    File(tmp).writeAsStringSync('partial');
    await sink.discard(tmp);
    expect(File(tmp).existsSync(), isFalse);
    await sink.discard(tmp); // a second discard is harmless
  });
}
