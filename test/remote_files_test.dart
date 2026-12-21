import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:mindsync/services/remote_files.dart';

void main() {
  group('SharedRoots', () {
    final roots = SharedRoots([r'C:\Users\me\Documents', r'D:\Work']);

    test('a shared folder and what is inside it are shared', () {
      expect(roots.contains(r'C:\Users\me\Documents'), isTrue);
      expect(roots.contains(r'C:\Users\me\Documents\Reports\2026'), isTrue);
      expect(roots.contains(r'D:\Work\plan.txt'), isTrue);
    }, skip: false);

    test('a folder with a similar name is not shared', () {
      expect(roots.contains(r'C:\Users\me\Documents2'), isFalse);
      expect(roots.contains(r'C:\Users\me\Pictures'), isFalse);
    });

    test('comparison ignores case, slashes and a trailing slash', () {
      expect(roots.contains(r'c:\users\ME\documents\'), isTrue);
      expect(roots.contains('C:/Users/me/Documents/x'), isTrue);
    });

    test('a folder above a shared folder leads to it, so it can be browsed', () {
      expect(roots.leadsToShared(r'C:\'), isTrue);
      expect(roots.leadsToShared(r'C:\Users'), isTrue);
      expect(roots.leadsToShared(r'C:\Users\me'), isTrue);
      expect(roots.leadsToShared(r'D:\'), isTrue);
    });

    test('a folder unrelated to the shares does not lead to them', () {
      expect(roots.leadsToShared(r'C:\Windows'), isFalse);
      expect(roots.leadsToShared(r'C:\Users\me\Pictures'), isFalse);
    });

    test('with nothing shared, nothing is shared', () {
      final none = SharedRoots(const []);
      expect(none.isEmpty, isTrue);
      expect(none.contains(r'C:\Users\me\Documents'), isFalse);
    });
  });

  test('a plain folder name means that folder in the profile; a full path is kept', () {
    final roots = sharedRootsFrom(
      ['Documents', r'D:\Work', 'Pictures'],
      r'C:\Users\me\',
    );
    expect(roots, [r'C:\Users\me\Documents', r'D:\Work', r'C:\Users\me\Pictures']);
  });

  group('RemoteFiles on a real folder tree', () {
    late Directory tmp;
    late String shared;
    late String secret;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('mindsync_files_');
      shared = '${tmp.path}\\Docs';
      secret = '${tmp.path}\\Private';
      Directory('$shared\\sub').createSync(recursive: true);
      File('$shared\\a.txt').writeAsStringSync('hello');
      Directory(secret).createSync();
      File('$secret\\secret.txt').writeAsStringSync('nope');
    });

    tearDown(() {
      tmp.deleteSync(recursive: true);
    });

    RemoteFiles files({bool paused = false}) => RemoteFiles(
          sharedFolders: () => [shared],
          paused: () => paused,
          profileDir: tmp.path,
        );

    test('a shared folder lists its folders first, then its files', () {
      final reply = files().list(shared);
      final names = [for (final e in reply['entries'] as List) (e as Map)['name']];
      expect(names, ['sub', 'a.txt']);
      final file = (reply['entries'] as List).last as Map;
      expect(file['is_dir'], isFalse);
      expect(file['size'], 5);
      expect(file['modified'], isA<String>());
    }, skip: Platform.isWindows ? false : 'paths use Windows separators');

    test('the folder above a share shows only the way down to it', () {
      final reply = files().list(tmp.path);
      final names = [for (final e in reply['entries'] as List) (e as Map)['name']];
      expect(names, ['Docs']);
    }, skip: Platform.isWindows ? false : 'paths use Windows separators');

    test('a folder that is not shared is refused', () {
      expect(
        () => files().list(secret),
        throwsA(isA<RemoteFileError>().having((e) => e.message, 'message', contains('not shared'))),
      );
    }, skip: Platform.isWindows ? false : 'paths use Windows separators');

    test('a missing folder is reported as not found', () {
      expect(
        () => files().list('$shared\\missing'),
        throwsA(isA<RemoteFileError>().having((e) => e.message, 'message', contains('not found'))),
      );
    }, skip: Platform.isWindows ? false : 'paths use Windows separators');

    test('paused remote access refuses every request', () async {
      await expectLater(
        files(paused: true).handle('list', {'path': shared}),
        throwsA(isA<RemoteFileError>().having((e) => e.message, 'message', contains('paused'))),
      );
    });

    test('an unknown request is refused', () async {
      await expectLater(
        files().handle('delete', {'path': shared}),
        throwsA(isA<RemoteFileError>()),
      );
    });

    test('drives come with sizes from the query and say which are browsable', () async {
      final remote = RemoteFiles(
        sharedFolders: () => [shared],
        paused: () => false,
        profileDir: tmp.path,
        driveDetails: () async => [
          {'DeviceID': 'C:', 'VolumeName': 'System', 'Size': 500, 'FreeSpace': 200},
        ],
      );
      final reply = await remote.drives();
      final drives = (reply['drives'] as List).cast<Map<String, dynamic>>();
      final c = drives.firstWhere((d) => d['letter'] == r'C:\', orElse: () => {});
      if (Platform.isWindows) {
        expect(c['label'], 'System');
        expect(c['total'], 500);
        expect(c['free'], 200);
        expect(c['browsable'], isTrue);
      }
    }, skip: Platform.isWindows ? false : 'drive letters are a Windows concept');
  });

  test('a device from the server reports whether its computer is online', () {
    final device = RemoteDevice.fromJson({
      'device_id': 'd1', 'name': 'Work PC', 'platform': 'windows',
      'roles': ['controller', 'target'], 'status': 'active', 'online': true,
    });
    expect(device.online, isTrue);
    final offline = RemoteDevice.fromJson({
      'device_id': 'd2', 'name': 'Phone', 'platform': 'android',
      'roles': ['controller'], 'status': 'active',
    });
    expect(offline.online, isFalse);
  });
}
