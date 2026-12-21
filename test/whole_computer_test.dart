import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/services/remote_files.dart';

void main() {
  test('with the whole computer shared, a folder on any drive can be listed', () {
    final folder = Directory.systemTemp.createTempSync('ms_whole_').path;
    addTearDown(() => Directory(folder).deleteSync(recursive: true));
    File('$folder\\note.txt').writeAsStringSync('hi');

    final files = RemoteFiles(
      sharedFolders: () => const [],
      paused: () => false,
      wholeComputer: () => true,
    );

    final listing = files.list(folder);
    final names = (listing['entries'] as List).map((e) => (e as Map)['name']);
    expect(names, contains('note.txt'));
  });

  test('without the whole computer shared, an unshared folder is still refused', () {
    final folder = Directory.systemTemp.createTempSync('ms_private_').path;
    addTearDown(() => Directory(folder).deleteSync(recursive: true));

    final files = RemoteFiles(
      sharedFolders: () => const [],
      paused: () => false,
      wholeComputer: () => false,
    );

    expect(() => files.list(folder), throwsA(isA<RemoteFileError>()));
  });
}
