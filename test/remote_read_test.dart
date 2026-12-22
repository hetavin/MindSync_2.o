import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/services/chunked_download.dart';
import 'package:mindsync/services/remote_files.dart';

void main() {
  late Directory tmp;
  late String shared;
  late String secret;
  late RemoteFiles files;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mindsync_read_');
    shared = '${tmp.path}\\shared';
    secret = '${tmp.path}\\private';
    Directory(shared).createSync();
    Directory(secret).createSync();
    files = RemoteFiles(
      sharedFolders: () => [shared],
      paused: () => false,
      profileDir: tmp.path,
    );
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  List<int> bytesOf(Map<String, dynamic> piece) => base64Decode(piece['content_b64'] as String);

  test('a small shared file comes back whole, with its details', () async {
    File('$shared\\note.txt').writeAsStringSync('hello');
    final piece = await files.handle('read', {'path': '$shared\\note.txt'});
    expect(utf8.decode(bytesOf(piece)), 'hello');
    expect(piece['name'], 'note.txt');
    expect(piece['size'], 5);
    expect(piece['offset'], 0);
    expect(piece['length'], 5);
    expect(piece['eof'], isTrue);
    expect(piece['modified_at'], isA<String>());
  });

  test('a large file comes in pieces of at most 2 MB, the last one marked end of file', () async {
    final data = List<int>.generate(5 * 1024 * 1024 + 321, (i) => i % 251);
    File('$shared\\big.bin').writeAsBytesSync(data);

    final first = await files.handle('read', {'path': '$shared\\big.bin', 'offset': 0});
    expect(first['length'], 2 * 1024 * 1024);
    expect(first['eof'], isFalse);

    final last = await files.handle('read', {'path': '$shared\\big.bin', 'offset': 4 * 1024 * 1024});
    expect(last['length'], 1024 * 1024 + 321);
    expect(last['eof'], isTrue);
    expect(bytesOf(last), data.sublist(4 * 1024 * 1024));
  });

  test('a larger length than 2 MB is cut to 2 MB', () async {
    File('$shared\\big.bin').writeAsBytesSync(List<int>.filled(3 * 1024 * 1024, 1));
    final piece = await files.handle('read', {'path': '$shared\\big.bin', 'length': 10 * 1024 * 1024});
    expect(piece['length'], 2 * 1024 * 1024);
  });

  test('the whole file can be downloaded through the read op in pieces', () async {
    final data = List<int>.generate(5 * 1024 * 1024 + 77, (i) => (i * 7) % 256);
    File('$shared\\report.bin').writeAsBytesSync(data);
    final sink = IoDownloadSink(saveDir: '${tmp.path}\\out', tempDir: tmp);

    final where = await downloadInChunks(
      name: 'report.bin',
      fetchChunk: (offset) => files.handle('read', {'path': '$shared\\report.bin', 'offset': offset}),
      sink: sink,
    );
    expect(File(where).readAsBytesSync(), data);
  });

  test('a file outside the shared folders is refused', () async {
    File('$secret\\key.txt').writeAsStringSync('nope');
    await expectLater(
      files.handle('read', {'path': '$secret\\key.txt'}),
      throwsA(isA<RemoteFileError>().having((e) => e.message, 'message', contains('not shared'))),
    );
  });

  test('a path that climbs out of a share is refused', () async {
    File('$secret\\key.txt').writeAsStringSync('nope');
    await expectLater(
      files.handle('read', {'path': '$shared\\..\\private\\key.txt'}),
      throwsA(isA<RemoteFileError>().having((e) => e.message, 'message', contains('not shared'))),
    );
  });

  test('a folder, a missing file and an offset past the end are each refused with a reason', () async {
    File('$shared\\note.txt').writeAsStringSync('hi');
    await expectLater(
      files.handle('read', {'path': shared}),
      throwsA(isA<RemoteFileError>().having((e) => e.message, 'message', 'Only files can be downloaded.')),
    );
    await expectLater(
      files.handle('read', {'path': '$shared\\missing.txt'}),
      throwsA(isA<RemoteFileError>().having((e) => e.message, 'message', 'That file was not found.')),
    );
    await expectLater(
      files.handle('read', {'path': '$shared\\note.txt', 'offset': 99}),
      throwsA(isA<RemoteFileError>().having((e) => e.message, 'message', contains('past the end'))),
    );
  });

  test('nothing is read while remote access is paused', () async {
    File('$shared\\note.txt').writeAsStringSync('hi');
    final paused = RemoteFiles(sharedFolders: () => [shared], paused: () => true, profileDir: tmp.path);
    await expectLater(
      paused.handle('read', {'path': '$shared\\note.txt'}),
      throwsA(isA<RemoteFileError>()),
    );
  });
}
