import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/engine/chat_turn.dart';
import 'package:mindsync/screens/chat_screen.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:mindsync/state/mind_sync_store.dart';
import 'package:mindsync/theme/mindsync_theme.dart';

/// Answers every message with the plan JSON only. SerpAPI is not called from chat.
class _PlanOnlyApi extends MindSyncApi {
  _PlanOnlyApi() : super(baseUrl: 'https://example.test');

  final List<String> sent = [];

  @override
  Future<ChatReply> chat(String text, {required String token}) async {
    sent.add(text);
    return ChatReply.fromJson({
      'nlu': {'available': true, 'intent': 'get_weather'},
      'plan': {
        'plan_version': '1',
        'goal': 'Search the web for "weather in pune"',
        'steps': [
          {'id': 's1', 'tool': 'web.search', 'args': {'query': 'weather in pune', 'max_results': 5}},
        ],
      },
      'reply': {'kind': 'plan', 'text': 'Search is not connected to chat yet. Only the plan is shown.'},
    });
  }
}

class _PlanApi extends MindSyncApi {
  _PlanApi() : super(baseUrl: 'https://example.test');

  @override
  Future<ChatReply> chat(String text, {required String token}) async => ChatReply.fromJson({
        'nlu': {'available': true, 'intent': 'open_app'},
        'plan': {
          'plan_version': '1',
          'goal': 'Open chrome',
          'steps': [
            {'id': 's1', 'tool': 'app.open', 'args': {'name': 'chrome'}},
          ],
        },
        'reply': {'kind': 'desktop', 'text': 'Opening chrome on this computer.'},
      });
}

Widget _app(MindSyncStore store) => MaterialApp(
      theme: MindSyncTheme.build(MindSyncColors.light),
      home: Scaffold(body: ChatScreen(store: store)),
    );

void main() {
  testWidgets('the empty chat offers suggestions, and a tap sends one and shows only its plan JSON', (tester) async {
    final api = _PlanOnlyApi();
    final store = MindSyncStore(api: api);
    store.sessionToken = 'tok';
    addTearDown(store.dispose);

    await tester.pumpWidget(_app(store));
    expect(find.text('What should I do?'), findsOneWidget);
    expect(find.widgetWithText(ActionChip, 'Weather in Pune'), findsOneWidget);

    await tester.tap(find.widgetWithText(ActionChip, 'Weather in Pune'));
    await tester.pumpAndSettle();

    expect(api.sent, ['Weather in Pune']);
    expect(find.text('What should I do?'), findsNothing);
    // The user's bubble, the plan JSON, and the one-line note. No search results are shown.
    expect(find.text('Weather in Pune'), findsOneWidget);
    expect(find.text('PLAN'), findsOneWidget);
    expect(find.textContaining('"tool": "web.search"'), findsOneWidget);
    expect(find.text('Search is not connected to chat yet. Only the plan is shown.'), findsOneWidget);
  });

  testWidgets('typed text is sent from the message box, and New chat clears the transcript', (tester) async {
    final api = _PlanOnlyApi();
    final store = MindSyncStore(api: api);
    store.sessionToken = 'tok';
    addTearDown(store.dispose);

    await tester.pumpWidget(_app(store));
    await tester.enterText(find.byType(TextField), 'weather in pune');
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();

    expect(api.sent, ['weather in pune']);
    expect(find.textContaining('"tool": "web.search"'), findsOneWidget);

    await tester.tap(find.text('New chat'));
    await tester.pumpAndSettle();
    expect(store.chatMessages, isEmpty);
    expect(find.text('What should I do?'), findsOneWidget);
  });

  testWidgets('a command shows its plan JSON right after the user message', (tester) async {
    final store = MindSyncStore(api: _PlanApi());
    store.sessionToken = 'tok';
    addTearDown(store.dispose);

    await tester.pumpWidget(_app(store));
    await tester.enterText(find.byType(TextField), 'open chrome');
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();

    expect(find.text('PLAN'), findsOneWidget);
    expect(find.textContaining('"plan_version": "1"'), findsOneWidget);
    expect(find.textContaining('"tool": "app.open"'), findsOneWidget);
    // No computer is selected in this test, so the plan is shown and then the reason it did not run.
    expect(find.text('Pick a computer in Devices first, then ask again.'), findsOneWidget);
  });
}
