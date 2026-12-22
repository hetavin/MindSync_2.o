import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/engine/mind_sync_nlu.dart';
import 'package:mindsync/engine/models.dart';

DeviceInfo _pc({bool online = true}) => DeviceInfo(
      id: 'dev-pc',
      name: 'Viper',
      platformLabel: 'Windows 11',
      kind: DeviceKind.windows,
      online: online,
      lastSeen: 'now',
      acceptsRemoteCommands: true,
    );

/// Runs the command bar's rules on [text] with one online computer as the default target.
NluResult _understand(String text) => MindSyncNlu().understand(
      text: text,
      defaultDeviceId: 'dev-pc',
      devices: [_pc()],
      phrases: const [],
      aliases: const [],
      routines: const [],
      defaults: const [],
      webLookupsEnabled: false,
      searchScopeLabel: 'chosen sites',
    );

List<String> _tools(NluResult res) => [for (final s in res.plan?.steps ?? const <PlanStep>[]) s.tool];

void main() {
  group('lock', () {
    test('"lock my pc" and "lock the screen" make one system.lock step', () {
      for (final text in ['lock my pc', 'lock the screen']) {
        final res = _understand(text);
        expect(res.kind, NluOutcomeKind.readyPlan, reason: text);
        expect(res.plan!.targetDeviceId, 'dev-pc', reason: text);
        expect(res.plan!.steps.length, 1, reason: text);
        final step = res.plan!.steps.single;
        expect(step.tool, 'system.lock', reason: text);
        expect(step.args, {'confirm': true}, reason: text);
      }
    });

    test('words that only contain "lock" do not make a lock plan', () {
      for (final text in ['block ads', 'unlock the door', 'clock settings']) {
        final res = _understand(text);
        expect(_tools(res), isNot(contains('system.lock')), reason: text);
        expect(res.kind, isNot(NluOutcomeKind.readyPlan), reason: text);
      }
    });
  });

  group('open', () {
    test('"open chrome on my pc" is one app.open step with the name chrome and no file search', () {
      final res = _understand('open chrome on my pc');
      expect(res.kind, NluOutcomeKind.readyPlan);
      expect(res.plan!.steps.length, 1);
      final step = res.plan!.steps.single;
      expect(step.tool, 'app.open');
      expect(step.args, {'name': 'chrome'});
      expect(_tools(res), isNot(contains('fs.find')));
    });

    test('"open the report" makes no plan with a fake file search', () {
      final res = _understand('open the report');
      expect(_tools(res), isNot(contains('fs.find')));
      expect(res.kind, NluOutcomeKind.notUnderstood);
    });

    test('the demo phrases keep their canned plan', () {
      final res = _understand('open sales report');
      expect(_tools(res), ['fs.find', 'app.open']);
      expect(res.plan!.steps.last.args, {'name': 'Excel'});
    });
  });
}
