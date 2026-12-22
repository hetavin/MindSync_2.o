import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/engine/chat_turn.dart';
import 'package:mindsync/engine/models.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:mindsync/state/mind_sync_store.dart';

/// A fake account API. Chat replies come from [reply]; desktop requests are recorded and answered at once.
class _ChatApi extends MindSyncApi {
  _ChatApi({this.reply, this.failure}) : super(baseUrl: 'https://example.test');

  ChatReply Function(String text)? reply;
  final ApiException? failure;
  final List<String> sent = [];
  final List<({String deviceId, String op, Map<String, dynamic> payload})> requests = [];

  @override
  Future<ChatReply> chat(String text, {required String token}) async {
    sent.add(text);
    if (failure != null) throw failure!;
    return reply!(text);
  }

  @override
  Future<FileRequestStatus> createFileRequest({
    required String token,
    required String deviceId,
    required String op,
    Map<String, dynamic> payload = const <String, dynamic>{},
  }) async {
    requests.add((deviceId: deviceId, op: op, payload: Map<String, dynamic>.from(payload)));
    return FileRequestStatus(requestId: 'req-${requests.length}', status: 'processing');
  }

  @override
  Future<FileRequestStatus> fileRequestStatus({required String token, required String requestId}) async =>
      FileRequestStatus(requestId: requestId, status: 'completed', result: const {'ok': true});
}

DeviceInfo _computer({bool online = true}) => DeviceInfo(
      id: 'dev-pc',
      name: 'Viper',
      platformLabel: 'Windows 11',
      kind: DeviceKind.windows,
      online: online,
      lastSeen: 'now',
      acceptsRemoteCommands: true,
    );

/// One-step plan in the server's format.
Map<String, dynamic> _plan(String goal, String tool, Map<String, dynamic> args) => {
      'plan_version': '1',
      'goal': goal,
      'steps': [
        {'id': 's1', 'tool': tool, 'args': args},
      ],
    };

ChatReply _reply(Map<String, dynamic> json) => ChatReply.fromJson(json);

MindSyncStore _store(_ChatApi api, {bool withComputer = true, bool online = true}) {
  final store = MindSyncStore(api: api, fileRequestPollInterval: const Duration(milliseconds: 1));
  store.sessionToken = 'tok';
  if (withComputer) store.devices.add(_computer(online: online));
  addTearDown(store.dispose);
  return store;
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 1000 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// A run started from chat must finish before the test ends, or it would notify a disposed store.
Future<void> _untilRunDone(MindSyncStore store) => _until(
      () => store.runs.isNotEmpty && store.runs.first.status != RunBadgeStatus.running,
    );

void main() {
  test('a search turn shows the user message and the plan JSON only, and calls no SerpAPI', () async {
    final api = _ChatApi(reply: (_) => _reply({
          'nlu': {'available': true, 'intent': 'web_search'},
          'plan': _plan('Search the web for "best laptops"', 'web.search',
              {'query': 'best laptops', 'max_results': 5}),
          'reply': {'kind': 'plan', 'text': 'Search is not connected to chat yet. Only the plan is shown.'},
        }));
    final store = _store(api);

    await store.sendChat('  google best laptops  ');

    expect(api.sent, ['google best laptops']);
    final m = store.chatMessages;
    expect(m.length, 3);
    expect(m[0].role, ChatRole.user);
    expect(m[0].text, 'google best laptops');
    expect(m[1].planJson, isNotNull);
    expect((jsonDecode(m[1].planJson!) as Map)['plan_version'], '1');
    expect(m[1].planJson, contains('"tool": "web.search"'));
    expect(m[1].planJson, contains('"status": "display_only"'));
    expect(m[2].role, ChatRole.assistant);
    expect(m[2].text, 'Search is not connected to chat yet. Only the plan is shown.');
    expect(m[2].results, isEmpty);
    expect(api.requests, isEmpty);
    expect(store.runs, isEmpty);
    expect(store.chatBusy, isFalse);
  });

  test('open chrome shows its plan, then runs it as one gated launch on the chosen computer', () async {
    final api = _ChatApi(reply: (_) => _reply({
          'nlu': {'available': true, 'intent': 'open_app'},
          'plan': _plan('Open chrome', 'app.open', {'name': 'chrome'}),
          'reply': {'kind': 'desktop', 'text': 'Opening chrome on this computer.'},
        }));
    final store = _store(api);

    await store.sendChat('open chrome');
    await _until(() => api.requests.isNotEmpty);
    await _untilRunDone(store);

    expect(store.runs.length, 1);
    expect(api.requests.single.op, 'launch');
    expect(api.requests.single.payload['action'], 'open_app');
    expect(api.requests.single.payload['app'], 'chrome');
    expect(store.chatMessages[1].planJson, contains('"name": "chrome"'));
    expect(store.chatMessages.last.text, contains('It runs on Viper'));
  });

  test('lock this computer runs the lock step the engine expects', () async {
    final api = _ChatApi(reply: (_) => _reply({
          'nlu': {'available': true, 'intent': 'lock_screen'},
          'plan': _plan('Lock this computer', 'system.lock', {'confirm': true}),
          'reply': {'kind': 'desktop', 'text': 'Locking this computer.'},
        }));
    final store = _store(api);

    await store.sendChat('lock my pc');
    await _until(() => api.requests.isNotEmpty);
    await _untilRunDone(store);

    expect(api.requests.single.op, 'launch');
    expect(api.requests.single.payload, {'action': 'lock'});
  });

  test('a plan with a tool outside the chat allowlist is shown, refused and never runs', () async {
    final api = _ChatApi(reply: (_) => _reply({
          'nlu': {'available': true, 'intent': 'delete_file'},
          'plan': _plan('Delete x', 'fs.delete', {'path': 'C:/x'}),
          'reply': {'kind': 'desktop', 'text': 'Deleting.'},
        }));
    final store = _store(api);

    await store.sendChat('delete x');

    expect(store.runs, isEmpty);
    expect(api.requests, isEmpty);
    expect(store.chatMessages[1].planJson, contains('fs.delete'));
    expect(store.chatMessages.last.text, 'That action is not available from chat.');
  });

  test('a plan with two steps, or an app with no name, is refused', () async {
    final twoSteps = _ChatApi(reply: (_) => _reply({
          'reply': {'kind': 'desktop', 'text': 'Two things.'},
          'plan': {
            'plan_version': '1',
            'goal': 'Two steps',
            'steps': [
              {'id': 's1', 'tool': 'app.open', 'args': {'name': 'chrome'}},
              {'id': 's2', 'tool': 'system.lock', 'args': {'confirm': true}},
            ],
          },
        }));
    final first = _store(twoSteps);
    await first.sendChat('open chrome and lock');
    expect(first.runs, isEmpty);
    expect(first.chatMessages.last.text, 'That action is not available from chat.');

    final noName = _ChatApi(reply: (_) => _reply({
          'reply': {'kind': 'desktop', 'text': 'Opening.'},
          'plan': _plan('Open', 'app.open', {'name': '  '}),
        }));
    final second = _store(noName);
    await second.sendChat('open');
    expect(second.runs, isEmpty);
    expect(noName.requests, isEmpty);
  });

  test('a desktop plan with no computer asks the user to pick one', () async {
    final api = _ChatApi(reply: (_) => _reply({
          'reply': {'kind': 'desktop', 'text': 'Locking this computer.'},
          'plan': _plan('Lock this computer', 'system.lock', {'confirm': true}),
        }));
    final store = _store(api, withComputer: false);

    await store.sendChat('lock my pc');

    expect(store.runs, isEmpty);
    expect(store.chatMessages.last.text, 'Pick a computer in Devices first, then ask again.');
  });

  test('local time is answered from the device clock and shows no plan', () async {
    final api = _ChatApi(reply: (_) => _reply({
          'nlu': {'available': true, 'intent': 'get_time_date'},
          'reply': {'kind': 'local_time', 'text': ''},
        }));
    final store = _store(api);

    await store.sendChat('what time is it');

    expect(store.chatMessages.length, 3);
    expect(store.chatMessages.last.text, matches(RegExp(r'^It is \d{2}:\d{2} on this device\.$')));
    expect(store.chatMessages[1].planJson, contains('"status": "answered_on_device"'));
  });

  test('without the model, open chrome shows the rules plan and still runs it', () async {
    final api = _ChatApi(reply: (_) => _reply({
          'nlu': {'available': false},
          'reply': {'kind': 'help', 'text': 'The language model is not installed on this server.'},
        }));
    final store = _store(api);

    await store.sendChat('open chrome');
    await _until(() => api.requests.isNotEmpty);
    await _untilRunDone(store);

    expect(api.requests.single.payload['app'], 'chrome');
    final plan = store.chatMessages.firstWhere((m) => m.planJson != null);
    expect(plan.planJson, contains('"tool": "app.open"'));
    expect(store.chatMessages.last.text, contains('built-in rules'));
  });

  test('without the model, an unknown request gets the fixed help text and no plan', () async {
    final api = _ChatApi(reply: (_) => _reply({
          'nlu': {'available': false},
          'reply': {'kind': 'help', 'text': 'The language model is not installed on this server.'},
        }));
    final store = _store(api);

    await store.sendChat('make me a sandwich');

    expect(store.runs, isEmpty);
    expect(api.requests, isEmpty);
    expect(store.chatMessages.length, 3);
    expect(store.chatMessages[1].planJson, contains('"steps": []'));
    expect(store.chatMessages.last.text, 'The language model is not installed on this server.');
  });

  test('a server error is shown as the message, and the chat is free again', () async {
    final api = _ChatApi(failure: ApiException(503, 'The MindSync server is waking up. Wait a minute.'));
    final store = _store(api);

    await store.sendChat('search for rivers');

    expect(store.chatMessages[1].planJson, contains('"status": "error"'));
    expect(store.chatMessages.last.text, 'The MindSync server is waking up. Wait a minute.');
    expect(store.chatBusy, isFalse);
  });

  test('blank input is ignored and clearChat empties the transcript', () async {
    final api = _ChatApi(reply: (_) => _reply({'reply': {'kind': 'help', 'text': 'Help'}}));
    final store = _store(api);

    await store.sendChat('   ');
    expect(api.sent, isEmpty);
    expect(store.chatMessages, isEmpty);

    await store.sendChat('hello');
    expect(store.chatMessages.length, 3);
    store.clearChat();
    expect(store.chatMessages, isEmpty);
  });

  test('"lock windows laptop" with the model off runs the rules lock and shows its plan', () async {
    final api = _ChatApi(reply: (_) => _reply({
          'nlu': {'available': false},
          'reply': {'kind': 'help', 'text': 'The language model is not installed on this server.'},
        }));
    final store = _store(api);

    await store.sendChat('lock windows laptop');
    await _until(() => api.requests.isNotEmpty);
    await _untilRunDone(store);

    expect(api.requests.single.payload, {'action': 'lock'});
    expect(store.chatMessages[1].planJson, contains('"tool": "system.lock"'));
    expect(store.chatMessages[1].planJson, contains('"status": "started"'));
  });

  test('a lock on an offline computer shows the reason in the plan and does not run', () async {
    final api = _ChatApi(reply: (_) => _reply({
          'nlu': {'available': false},
          'reply': {'kind': 'help', 'text': 'The language model is not installed on this server.'},
        }));
    final store = _store(api, online: false);

    await store.sendChat('lock pc');

    expect(store.runs, isEmpty);
    expect(api.requests, isEmpty);
    expect(store.chatMessages[1].planJson, contains('"status": "target_offline"'));
    expect(store.chatMessages[1].planJson, contains('"target_device": "Viper"'));
    expect(store.chatMessages.last.text, 'Viper is offline, so it cannot run this now.');
  });

  test('every reply shows a plan right after the user message, even when nothing can run', () async {
    final refused = _ChatApi(reply: (_) => _reply({
          'nlu': {'available': true, 'intent': 'send_message'},
          'reply': {'kind': 'refused', 'text': 'Sending messages is not available from chat yet.'},
        }));
    final refusedStore = _store(refused);
    await refusedStore.sendChat('send msg to harsh');
    expect(refusedStore.chatMessages[1].planJson, contains('"status": "not_available"'));
    expect(refusedStore.chatMessages.last.text, 'Sending messages is not available from chat yet.');

    final asks = _ChatApi(reply: (_) => _reply({
          'nlu': {'available': true, 'intent': 'open_app'},
          'reply': {'kind': 'ask', 'text': 'Which app should I open?'},
        }));
    final asksStore = _store(asks);
    await asksStore.sendChat('open');
    expect(asksStore.chatMessages[1].planJson, contains('"status": "needs_input"'));
    expect(asksStore.chatMessages.last.text, 'Which app should I open?');
  });
}
