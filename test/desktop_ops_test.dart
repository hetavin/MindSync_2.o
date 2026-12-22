import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/services/desktop_ops.dart';
import 'package:mindsync/services/remote_files.dart';

class StartedCall {
  StartedCall(this.executable, this.arguments);

  final String executable;
  final List<String> arguments;
}

/// Records the programs that would have started, instead of starting them.
class FakeRunner implements ProcessRunner {
  final List<StartedCall> started = [];

  @override
  Future<void> start(String executable, List<String> arguments) async {
    started.add(StartedCall(executable, List<String>.of(arguments)));
  }
}

const Map<String, String> _env = {
  'SystemRoot': r'C:\Windows',
  'ProgramFiles': r'C:\Program Files',
  'ProgramFiles(x86)': r'C:\Program Files (x86)',
  'LOCALAPPDATA': r'C:\Users\test\AppData\Local',
};

Matcher refusedWith(String text) =>
    throwsA(isA<RemoteFileError>().having((e) => e.message, 'message', contains(text)));

List<String> namesOf(Map<String, dynamic> result) =>
    [for (final m in result['matches'] as List) (m as Map)['name'] as String];

void main() {
  late Directory tmp;
  late String base;
  late String shared;
  late String secret;
  late FakeRunner runner;

  RemoteFiles filesWith({bool paused = false, bool Function(String path)? exists}) => RemoteFiles(
        sharedFolders: () => [shared],
        paused: () => paused,
        profileDir: base,
        desktop: DesktopOps(
          runner: runner,
          paused: () => paused,
          exists: exists ?? (_) => true,
          env: _env,
        ),
      );

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mindsync_desktop_');
    base = Directory(tmp.path).resolveSymbolicLinksSync();
    shared = '$base\\shared';
    secret = '$base\\private';
    Directory(shared).createSync();
    Directory(secret).createSync();
    runner = FakeRunner();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  group('open_app', () {
    test('a name that is not on the app list is refused and nothing starts', () async {
      final files = filesWith();
      for (final name in [
        'cmd',
        'powershell',
        'regedit',
        'taskmgr',
        'notepad.exe',
        r'..\notepad',
        'notepad && del x',
        '',
      ]) {
        await expectLater(
          files.handle('launch', {'action': 'open_app', 'app': name}),
          refusedWith('not on the list'),
        );
      }
      expect(runner.started, isEmpty);
    });

    test('a listed app starts from its fixed location with no arguments', () async {
      final files = filesWith();
      await files.handle('launch', {'action': 'open_app', 'app': 'notepad'});
      await files.handle('launch', {'action': 'open_app', 'app': 'Calculator'});
      expect(
        runner.started.map((s) => s.executable),
        [r'C:\Windows\System32\notepad.exe', r'C:\Windows\System32\calc.exe'],
      );
      expect(runner.started.every((s) => s.arguments.isEmpty), isTrue);
    });

    test('a browser starts from the folder it is installed in; one that is not installed is refused', () async {
      final files = filesWith(
        exists: (path) => path == r'C:\Program Files (x86)\Google\Chrome\Application\chrome.exe',
      );
      await files.handle('launch', {'action': 'open_app', 'app': 'chrome'});
      expect(
        runner.started.single.executable,
        r'C:\Program Files (x86)\Google\Chrome\Application\chrome.exe',
      );
      await expectLater(
        files.handle('launch', {'action': 'open_app', 'app': 'brave'}),
        refusedWith('not installed'),
      );
      expect(runner.started.length, 1);
    });
  });

  group('lock and sleep', () {
    test('lock runs rundll32 with the LockWorkStation argument list', () async {
      await filesWith().handle('launch', {'action': 'lock'});
      expect(runner.started.single.executable, r'C:\Windows\System32\rundll32.exe');
      expect(runner.started.single.arguments, ['user32.dll,LockWorkStation']);
    });

    test('sleep runs rundll32 with the SetSuspendState argument list', () async {
      await filesWith().handle('system', {'action': 'sleep'});
      expect(runner.started.single.executable, r'C:\Windows\System32\rundll32.exe');
      expect(runner.started.single.arguments, ['powrprof.dll,SetSuspendState', '0,1,0']);
    });

    test('other system and launch actions are refused', () async {
      final files = filesWith();
      for (final action in ['restart', 'shutdown', 'wifi_off', 'bluetooth_on', 'mute']) {
        await expectLater(files.handle('system', {'action': action}), throwsA(isA<RemoteFileError>()));
      }
      for (final action in ['settings', 'open_url', 'close', 'open_folder']) {
        await expectLater(files.handle('launch', {'action': action}), throwsA(isA<RemoteFileError>()));
      }
      expect(runner.started, isEmpty);
    });
  });

  group('paths outside the shared folders', () {
    test('creating, renaming, copying and moving outside a share are refused', () async {
      File('$secret\\key.txt').writeAsStringSync('nope');
      File('$shared\\a.txt').writeAsStringSync('a');
      final files = filesWith();
      await expectLater(files.handle('mkdir', {'path': '$secret\\new'}), refusedWith('not shared'));
      await expectLater(
        files.handle('rename', {'path': '$secret\\key.txt', 'new_name': 'x.txt'}),
        refusedWith('not shared'),
      );
      await expectLater(
        files.handle('copy', {'src_path': '$secret\\key.txt', 'dest_dir': shared}),
        refusedWith('not shared'),
      );
      await expectLater(
        files.handle('move', {'src_path': '$shared\\a.txt', 'dest_dir': secret}),
        refusedWith('not shared'),
      );
      expect(File('$secret\\key.txt').readAsStringSync(), 'nope');
      expect(File('$shared\\a.txt').existsSync(), isTrue);
      expect(Directory('$secret\\new').existsSync(), isFalse);
      expect(File('$shared\\key.txt').existsSync(), isFalse);
    });

    test('a .. escape out of a share is refused', () async {
      File('$secret\\key.txt').writeAsStringSync('nope');
      File('$shared\\a.txt').writeAsStringSync('a');
      final files = filesWith();
      await expectLater(
        files.handle('mkdir', {'path': '$shared\\..\\private\\new'}),
        refusedWith('not shared'),
      );
      await expectLater(
        files.handle('rename', {'path': '$shared\\..\\private\\key.txt', 'new_name': 'x.txt'}),
        refusedWith('not shared'),
      );
      await expectLater(
        files.handle('copy', {'src_path': '$shared\\..\\private\\key.txt', 'dest_dir': shared}),
        refusedWith('not shared'),
      );
      await expectLater(
        files.handle('move', {'src_path': '$shared\\a.txt', 'dest_dir': '$shared\\..\\private'}),
        refusedWith('not shared'),
      );
      await expectLater(
        files.handle('search', {'query': 'key', 'root_path': '$shared\\..\\private'}),
        refusedWith('not shared'),
      );
      expect(File('$secret\\key.txt').readAsStringSync(), 'nope');
      expect(File('$shared\\a.txt').existsSync(), isTrue);
      expect(runner.started, isEmpty);
    });

    test('a link inside a share that points outside it is refused and not searched', () async {
      File('$secret\\key.txt').writeAsStringSync('nope');
      try {
        Link('$shared\\out').createSync(secret);
      } on FileSystemException {
        markTestSkipped('Windows will not create a link here');
        return;
      }
      final files = filesWith();
      await expectLater(
        files.handle('rename', {'path': '$shared\\out\\key.txt', 'new_name': 'x.txt'}),
        refusedWith('not shared'),
      );
      await expectLater(
        files.handle('copy', {'src_path': '$shared\\out\\key.txt', 'dest_dir': shared}),
        refusedWith('not shared'),
      );
      await expectLater(files.handle('mkdir', {'path': '$shared\\out\\new'}), refusedWith('not shared'));
      await expectLater(
        files.handle('search', {'query': 'key', 'root_path': '$shared\\out'}),
        refusedWith('not shared'),
      );
      final found = await files.handle('search', {'query': 'key'});
      expect(namesOf(found), isEmpty);
      expect(File('$secret\\key.txt').readAsStringSync(), 'nope');
      expect(Directory('$secret\\new').existsSync(), isFalse);
    });

    test('search lists nothing from outside the shares', () async {
      File('$secret\\report-private.txt').writeAsStringSync('x');
      File('$shared\\report.txt').writeAsStringSync('y');
      final found = await filesWith().handle('search', {'query': 'report'});
      expect(namesOf(found), ['report.txt']);
    });
  });

  group('pause', () {
    test('while paused every desktop op is refused and nothing starts or changes', () async {
      File('$shared\\keep.txt').writeAsStringSync('keep');
      final files = filesWith(paused: true);
      await expectLater(files.handle('launch', {'action': 'lock'}), refusedWith('paused'));
      await expectLater(files.handle('system', {'action': 'sleep'}), refusedWith('paused'));
      await expectLater(
        files.handle('launch', {'action': 'open_app', 'app': 'notepad'}),
        refusedWith('paused'),
      );
      await expectLater(files.handle('mkdir', {'path': '$shared\\new'}), refusedWith('paused'));
      await expectLater(
        files.handle('rename', {'path': '$shared\\keep.txt', 'new_name': 'x.txt'}),
        refusedWith('paused'),
      );
      await expectLater(
        files.handle('copy', {'src_path': '$shared\\keep.txt', 'dest_dir': shared}),
        refusedWith('paused'),
      );
      await expectLater(files.handle('search', {'query': 'keep'}), refusedWith('paused'));
      expect(runner.started, isEmpty);
      expect(Directory('$shared\\new').existsSync(), isFalse);
      expect(File('$shared\\keep.txt').existsSync(), isTrue);
    });

    test('DesktopOps refuses on its own while paused', () async {
      final ops = DesktopOps(runner: runner, paused: () => true, env: _env);
      await expectLater(
        ops.handle('launch', {'action': 'lock'}, SharedRoots([shared])),
        refusedWith('paused'),
      );
      expect(runner.started, isEmpty);
    });
  });

  group('file management inside a shared folder', () {
    test('a folder can be created; an existing name and a bad name are refused', () async {
      final files = filesWith();
      final made = await files.handle('mkdir', {'path': '$shared\\New Folder'});
      expect(Directory('$shared\\New Folder').existsSync(), isTrue);
      expect(made['path'], '$shared\\New Folder');
      await expectLater(
        files.handle('mkdir', {'path': '$shared\\New Folder'}),
        refusedWith('already exists'),
      );
      await expectLater(files.handle('mkdir', {'path': '$shared\\a*b'}), refusedWith('cannot be used'));
    });

    test('a file or folder can be renamed inside a share; a shared folder itself cannot be', () async {
      File('$shared\\a.txt').writeAsStringSync('a');
      Directory('$shared\\old').createSync();
      final files = filesWith();
      await files.handle('rename', {'path': '$shared\\a.txt', 'new_name': 'b.txt'});
      expect(File('$shared\\a.txt').existsSync(), isFalse);
      expect(File('$shared\\b.txt').readAsStringSync(), 'a');
      await files.handle('rename', {'path': '$shared\\old', 'new_name': 'new'});
      expect(Directory('$shared\\new').existsSync(), isTrue);
      await expectLater(
        files.handle('rename', {'path': '$shared\\b.txt', 'new_name': 'sub\\c.txt'}),
        refusedWith('cannot be used'),
      );
      await expectLater(
        files.handle('rename', {'path': shared, 'new_name': 'other'}),
        refusedWith('cannot be renamed'),
      );
      expect(Directory(shared).existsSync(), isTrue);
    });

    test('a file and a folder can be copied inside a share, and the originals stay', () async {
      File('$shared\\b.txt').writeAsStringSync('bee');
      Directory('$shared\\sub').createSync();
      Directory('$shared\\pics\\deep').createSync(recursive: true);
      File('$shared\\pics\\deep\\x.txt').writeAsStringSync('x');
      final files = filesWith();
      await files.handle('copy', {'src_path': '$shared\\b.txt', 'dest_dir': '$shared\\sub'});
      await files.handle('copy', {'src_path': '$shared\\pics', 'dest_dir': '$shared\\sub'});
      expect(File('$shared\\sub\\b.txt').readAsStringSync(), 'bee');
      expect(File('$shared\\b.txt').readAsStringSync(), 'bee');
      expect(File('$shared\\sub\\pics\\deep\\x.txt').readAsStringSync(), 'x');
      expect(File('$shared\\pics\\deep\\x.txt').existsSync(), isTrue);
      await expectLater(
        files.handle('copy', {'src_path': '$shared\\b.txt', 'dest_dir': '$shared\\sub'}),
        refusedWith('already exists'),
      );
      await expectLater(
        files.handle('copy', {'src_path': '$shared\\pics', 'dest_dir': '$shared\\pics\\deep'}),
        refusedWith('into itself'),
      );
    });

    test('a file can be moved to another folder of the share; a folder cannot be moved into itself', () async {
      Directory('$shared\\sub').createSync();
      File('$shared\\sub\\b.txt').writeAsStringSync('bee');
      Directory('$shared\\tree\\inner').createSync(recursive: true);
      final files = filesWith();
      await files.handle('move', {'src_path': '$shared\\sub\\b.txt', 'dest_dir': shared});
      expect(File('$shared\\b.txt').readAsStringSync(), 'bee');
      expect(File('$shared\\sub\\b.txt').existsSync(), isFalse);
      await expectLater(
        files.handle('move', {'src_path': '$shared\\tree', 'dest_dir': '$shared\\tree\\inner'}),
        refusedWith('into itself'),
      );
      await expectLater(
        files.handle('move', {'src_path': shared, 'dest_dir': '$shared\\sub'}),
        refusedWith('cannot be moved'),
      );
      expect(Directory('$shared\\tree\\inner').existsSync(), isTrue);
    });

    test('search finds names without regard to case, across the shares or in one folder', () async {
      Directory('$shared\\sub').createSync();
      File('$shared\\sub\\Quarterly Report.txt').writeAsStringSync('q');
      File('$shared\\notes.md').writeAsStringSync('n');
      final files = filesWith();
      expect(namesOf(await files.handle('search', {'query': 'REPORT'})), ['Quarterly Report.txt']);
      expect(
        namesOf(await files.handle('search', {'query': 'report', 'root_path': '$shared\\sub'})),
        ['Quarterly Report.txt'],
      );
      expect(namesOf(await files.handle('search', {'query': 'notes', 'root_path': '$shared\\sub'})), isEmpty);
      await expectLater(files.handle('search', {'query': '   '}), throwsA(isA<RemoteFileError>()));
    });
  });

  group('ops outside the scope', () {
    test('an op that is not on the list is refused with the existing error and changes nothing', () async {
      File('$shared\\keep.txt').writeAsStringSync('keep');
      final files = filesWith();
      for (final op in [
        'delete',
        'write_text',
        'upload',
        'close_app',
        'screenshot',
        'build_apk',
        'check_service',
        'open_project',
        'kill',
        'run',
      ]) {
        await expectLater(
          files.handle(op, {'path': '$shared\\keep.txt', 'name': 'shutdown'}),
          refusedWith('does not understand'),
        );
      }
      expect(File('$shared\\keep.txt').readAsStringSync(), 'keep');
      expect(runner.started, isEmpty);
    });
  });
}
