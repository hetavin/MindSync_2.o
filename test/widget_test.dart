import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/engine/execution_engine.dart';
import 'package:mindsync/engine/mind_sync_nlu.dart';
import 'package:mindsync/engine/models.dart';
import 'package:mindsync/main.dart';
import 'package:mindsync/state/mind_sync_store.dart';
import 'package:mindsync/theme/mindsync_theme.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A store whose server calls are answered locally, so tests never use the network.
MindSyncStore _offlineStore() => MindSyncStore(
      api: MindSyncApi(client: MockClient((_) async => http.Response('{}', 200))),
    )..authStage = AuthFlowStage.welcome;

void main() {
  group('ExecutionEngine & PolicyGate', () {
    test('rejects unknown tools, missing args, unknown deps, and cycles', () {
      final engine = ExecutionEngine(
        registry: {
          'http.get': ToolDef(
            name: 'http.get',
            requiredArgs: const ['url'],
            allowedArgs: const {'url'},
            fn: (_) async => {'ok': true},
          ),
          'fs.write': ToolDef(
            name: 'fs.write',
            requiredArgs: const ['path', 'content'],
            effect: ToolEffect.write,
            fn: (_) async => {'ok': true},
          ),
        },
      );

      const badPlan = ExecutionPlan(
        goal: 'bad',
        steps: [
          PlanStep(id: 'a', tool: 'rm.everything', title: 'bad'),
          PlanStep(
            id: 'b',
            tool: 'fs.write',
            title: 'missing arg',
            args: {'path': 'x'},
            dependsOn: ['zzz'],
          ),
          PlanStep(
            id: 'c',
            tool: 'http.get',
            title: 'cycle 1',
            args: {'url': 'u', 'evil': 1},
            dependsOn: ['d'],
          ),
          PlanStep(
            id: 'd',
            tool: 'http.get',
            title: 'cycle 2',
            args: {'url': 'u'},
            dependsOn: ['c'],
          ),
        ],
      );

      final errors = engine.validate(badPlan);
      expect(errors.any((e) => e.contains("unknown tool 'rm.everything'")), isTrue);
      expect(errors.any((e) => e.contains("missing arg 'content'")), isTrue);
      expect(errors.any((e) => e.contains("unknown step 'zzz'")), isTrue);
      expect(errors.any((e) => e.contains("unexpected arg 'evil'")), isTrue);
      expect(errors.any((e) => e.contains('dependency cycle detected')), isTrue);
    });

    test('policy gate requires approval for destructive & transfer, denies scripts', () {
      final gate = PolicyGate();
      final deleteTool = ToolDef(
        name: 'fs.trash',
        effect: ToolEffect.destructive,
        fn: (_) async => {},
      );
      final transferTool = ToolDef(
        name: 'fs.send',
        effect: ToolEffect.transfer,
        fn: (_) async => {},
      );
      final scriptTool = ToolDef(
        name: 'script.run',
        effect: ToolEffect.write,
        fn: (_) async => {},
      );

      expect(
        gate
            .decide(
              step: const PlanStep(id: 's1', tool: 'fs.trash', title: 'del'),
              tool: deleteTool,
              resolvedArgs: const {'folder': 'Downloads'},
              remoteCommandsAllowed: true,
              allowAlwaysOpenApps: true,
              allowedFolders: const ['Downloads'],
            )
            .decision,
        PolicyDecisionType.requireApproval,
      );

      expect(
        gate
            .decide(
              step: const PlanStep(id: 's2', tool: 'fs.send', title: 'send'),
              tool: transferTool,
              resolvedArgs: const {},
              remoteCommandsAllowed: true,
              allowAlwaysOpenApps: true,
              allowedFolders: const ['Documents'],
            )
            .decision,
        PolicyDecisionType.requireApproval,
      );

      expect(
        gate
            .decide(
              step: const PlanStep(id: 's3', tool: 'script.run', title: 'run'),
              tool: scriptTool,
              resolvedArgs: const {},
              remoteCommandsAllowed: true,
              allowAlwaysOpenApps: true,
              allowedFolders: const ['Documents'],
            )
            .decision,
        PolicyDecisionType.deny,
      );
    });
  });

  group('MindSyncNlu overlay & routing', () {
    test('a new store has no demo data and no taught phrases', () {
      final store = MindSyncStore();
      expect(store.devices, isEmpty);
      expect(store.userEmail, isEmpty);
      final res = store.evaluateCommand('ping mohit');
      expect(res.fromOverlay, isFalse);
    });

    test('routes unknown coffee command to notUnderstood and question to lookup', () {
      final store = MindSyncStore();
      expect(
        store.evaluateCommand('Order my usual coffee').kind,
        NluOutcomeKind.notUnderstood,
      );
      expect(
        store.evaluateCommand('What is the tallest mountain in the solar system?').kind,
        NluOutcomeKind.informationLookup,
      );
      // Device-dependent routes ("Open Excel", "Delete old downloads") need a
      // paired device to choose from, so they are covered once devices exist.
    });
  });

  group('MindSync UI responsive & theme tests', () {
    testWidgets('renders desktop layout and switches tabs & dark mode', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final store = _offlineStore()..authStage = AuthFlowStage.authenticated;
      await tester.pumpWidget(MindSyncApp(store: store));
      await tester.pumpAndSettle();

      expect(find.text('What should I do?'), findsOneWidget);
      expect(find.text('MacBook Pro'), findsNothing);

      // Verify exact light theme colors
      expect(MindSyncColors.light.scaffoldBg, const Color(0xFFF3F2F7));
      expect(MindSyncColors.light.blue, const Color(0xFF007AFF));
      expect(MindSyncColors.dark.scaffoldBg, const Color(0xFF000000));
      expect(MindSyncColors.dark.blue, const Color(0xFF0A84FF));

      // Navigate desktop sidebar tabs
      await tester.tap(find.text('Runs').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('No runs'), findsWidgets);

      await tester.tap(find.text('Files').first);
      await tester.pumpAndSettle();
      expect(find.text('sales-report.pdf'), findsNothing);
      expect(find.text('budget.xlsx'), findsNothing);

      await tester.tap(find.text('Teach').first);
      await tester.pumpAndSettle();
      expect(find.text('No taught phrases yet.'), findsWidgets);

      await tester.tap(find.text('Settings').first);
      await tester.pumpAndSettle();
      expect(find.text('Quick command shortcut'), findsOneWidget);

      // Switch to dark theme
      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();
      expect(store.themeMode, ThemeMode.dark);
    });

    testWidgets('renders phone layout and auth flow', (tester) async {
      tester.view.physicalSize = const Size(400, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final store = _offlineStore();
      await tester.pumpWidget(MindSyncApp(store: store));
      await tester.pumpAndSettle();

      // A new app starts at the welcome screen, not on the home screen.
      expect(find.text('Tell any of your\ndevices what to do'), findsOneWidget);
      store.setAuthStage(AuthFlowStage.authenticated);
      await tester.pumpAndSettle();
      expect(find.text('What should I do?'), findsOneWidget);
      expect(find.text('Teach'), findsOneWidget);

      // Go to Settings -> Account -> Sign out -> Welcome screen
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Account').first);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Sign out of this device'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign out of this device'));
      await tester.pumpAndSettle();

      expect(find.text('Tell any of your\ndevices what to do'), findsOneWidget);
      expect(find.text('Create an account'), findsOneWidget);
    });
  });
}
