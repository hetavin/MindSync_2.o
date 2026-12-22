import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/engine/pc_catalogue.dart';
import 'package:mindsync/engine/pc_commands.dart';

String? act(String t) => parsePcCommand(t)?.action;

void main() {
  group('parsePcCommand', () {
    test('maps everyday wording to the safe list', () {
      expect(act('open setting'), 'settings');
      expect(act('open settings on my pc'), 'settings');
      expect(act('please open wifi settings'), 'wifi');
      expect(act('Open Wi-Fi'), 'wifi');
      expect(act('open bluetooth on my laptop'), 'bluetooth');
      expect(act('open notepad'), 'notepad');
      expect(act('launch calculator'), 'calculator');
      expect(act('start task manager'), 'task_manager');
      expect(act('open chrome'), 'chrome');
      expect(act('open vs code'), 'vscode');
      expect(act('open browser'), 'browser');
      expect(act('lock my pc'), 'lock');
      expect(act('can you open display settings?'), 'display');
    });

    test('keeps a named device as a hint', () {
      expect(parsePcCommand('open notepad on Viper')?.deviceHint, 'Viper');
      expect(parsePcCommand('open notepad on my pc')?.deviceHint, '');
    });

    test('ignores anything else', () {
      for (final t in ['hi', 'open folder Projects', 'open cmd', 'run format c:', 'open my resume pdf', 'lock the door', 'who build you']) {
        expect(act(t), isNull, reason: t);
      }
    });

    test('close maps settings pages to settings and only closes the allowed apps', () {
      final c = parsePcCommand('close setting in viper');
      expect(c?.action, 'close');
      expect(c?.app, 'settings');
      expect(c?.deviceHint, 'viper');
      expect(c?.payload, {'action': 'close', 'app': 'settings'});
      expect(parsePcCommand('quit notepad')?.app, 'notepad');
      expect(parsePcCommand('close wifi settings')?.app, 'settings');
      expect(parsePcCommand('close file explorer'), isNull);
      expect(parsePcCommand('close the door'), isNull);
      expect(act('open brave in viper'), 'brave');
    });

    test('locking the screen is the only sensitive command', () {
      expect(parsePcCommand('lock my pc')!.sensitive, isTrue);
      expect(parsePcCommand('lock screen')!.sensitive, isTrue);
      expect(parsePcCommand('open notepad')!.sensitive, isFalse);
      expect(parsePcCommand('lock screen')!.payload, {'action': 'lock'});
    });
  });

  group('action catalogue', () {
    test('every listed action has a risk and a name', () {
      expect(actionCatalogue, isNotEmpty);
      for (final spec in actionCatalogue.values) {
        expect(spec.verb, isNotEmpty);
      }
    });

    test('risk levels are as listed', () {
      expect(actionSpec('list_folder')!.risk, ActionRisk.low);
      expect(actionSpec('create_folder')!.risk, ActionRisk.medium);
      expect(actionSpec('delete_files')!.risk, ActionRisk.high);
      expect(actionSpec('delete_files')!.needs, 'delete');
      expect(ActionRisk.blocked.label, 'BLOCKED');
      expect(ActionRisk.high.label, 'HIGH');
    });

    test('a blocked or unknown action is never allowed', () {
      expect(isAllowedAction('run_shell'), isFalse);
      expect(isAllowedAction('format_disk'), isFalse);
      expect(actionSpec('format_disk'), isNull);
      expect(isAllowedAction('list_folder'), isTrue);
      expect(isAllowedAction('delete_files'), isTrue);
    });
  });
}
