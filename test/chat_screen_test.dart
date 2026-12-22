import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/engine/chat_turn.dart';
import 'package:mindsync/screens/chat_screen.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:mindsync/state/mind_sync_store.dart';
import 'package:mindsync/theme/mindsync_theme.dart';

class _ReplyApi extends MindSyncApi {
  _ReplyApi() : super(baseUrl: 'https://example.test');

  final List<String> sent = [];

  @override
  Future<ChatReply> chat(String text, {required String token}) async {
    sent.add(text);
    return ChatReply.fromJson({
      'nlu': {'available': true, 'intent': 'get_weather'},
      'reply': {
        'kind': 'results',
        'text': 'Here is what I found for "weather in pune".',
        'query': 'weather in pune',
        'results': [
          {'title': 'Pune weather today', 'url': 'https://example.com/pune', 'snippet': 'Sunny, 31 C.'},
        ],
      },
      'action': null,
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
  testWidgets('the empty chat offers suggestions, and a tap sends one and shows the answer', (tester) async {
    final api = _ReplyApi();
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
    // The user's bubble and the assistant's answer are both in the transcript.
    expect(find.text('Weather in Pune'), findsOneWidget);
    expect(find.text('Here is what I found for "weather in pune".'), findsOneWidget);
    expect(find.text('Pune weather today'), findsOneWidget);
    expect(find.text('Sunny, 31 C.'), findsOneWidget);
  });

  testWidgets('typed text is sent from the message box, and New chat clears the transcript', (tester) async {
    final api = _ReplyApi();
    final store = MindSyncStore(api: api);
    store.sessionToken = 'tok';
    addTearDown(store.dispose);

    await tester.pumpWidget(_app(store));
    await tester.enterText(find.byType(TextField), 'weather in pune');
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();

    expect(api.sent, ['weather in pune']);
    expect(find.text('Pune weather today'), findsOneWidget);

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
