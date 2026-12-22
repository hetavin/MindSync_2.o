import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/services/command_routing.dart';
import 'package:mindsync/services/remote_files.dart';

Matcher refusedWith(String text) =>
    throwsA(isA<RemoteFileError>().having((e) => e.message, 'message', contains(text)));

void main() {
  group('desktopCallFor lock', () {
    test('system.lock becomes a launch with the lock action', () {
      final call = desktopCallFor('system.lock', {'confirm': true});
      expect(call, isNotNull);
      expect(call!.op, 'launch');
      expect(call.payload, {'action': 'lock'});
    });
  });

  group('desktopCallFor app.open', () {
    test('each desktop app id maps to itself', () {
      for (final id in ['notepad', 'calculator', 'explorer', 'chrome', 'edge', 'firefox', 'brave']) {
        final call = desktopCallFor('app.open', {'name': id});
        expect(call!.op, 'launch', reason: id);
        expect(call.payload, {'action': 'open_app', 'app': id}, reason: id);
      }
    });

    test('the aliases map to their app', () {
      const aliases = {
        'calc': 'calculator',
        'calculator': 'calculator',
        'file explorer': 'explorer',
        'files': 'explorer',
        'this pc': 'explorer',
        'explorer': 'explorer',
        'google chrome': 'chrome',
        'microsoft edge': 'edge',
        'mozilla firefox': 'firefox',
        'brave browser': 'brave',
      };
      aliases.forEach((name, id) {
        expect(desktopCallFor('app.open', {'name': name})!.payload, {'action': 'open_app', 'app': id},
            reason: name);
      });
    });

    test('the name is trimmed and not case sensitive', () {
      expect(desktopCallFor('app.open', {'name': '  Google Chrome  '})!.payload,
          {'action': 'open_app', 'app': 'chrome'});
      expect(desktopCallFor('app.open', {'name': 'CALC'})!.payload,
          {'action': 'open_app', 'app': 'calculator'});
    });

    test('an app that is not on the list is refused with its name', () {
      expect(
        () => desktopCallFor('app.open', {'name': 'Spotify'}),
        refusedWith("'spotify' is not on the list of apps this computer can open."),
      );
    });

    test('a missing name is refused', () {
      expect(() => desktopCallFor('app.open', {}), refusedWith('Name the app to open.'));
    });
  });

  group('tools this computer cannot do from the command bar', () {
    const reason = "This computer can't do that from the command bar yet.";

    test('app.close is refused with the reason', () {
      expect(() => desktopCallFor('app.close', {'name': 'chrome'}), refusedWith(reason));
    });

    test('fs.find is refused with the reason', () {
      expect(() => desktopCallFor('fs.find', {'folder': 'Downloads'}), refusedWith(reason));
    });

    test('fs.trash is refused with the reason', () {
      expect(() => desktopCallFor('fs.trash', {'folder': 'Downloads/Old'}), refusedWith(reason));
    });

    test('fs.delete is refused with the reason', () {
      expect(() => desktopCallFor('fs.delete', {'folder': 'Downloads'}), refusedWith(reason));
    });
  });

  test('any other tool returns null, so the caller keeps its own behaviour', () {
    expect(desktopCallFor('phone.call', {'name': 'mohit'}), isNull);
    expect(desktopCallFor('web.search', {'query': 'tallest mountain'}), isNull);
    expect(desktopCallFor('respond', {'summary': 'done'}), isNull);
  });
}
