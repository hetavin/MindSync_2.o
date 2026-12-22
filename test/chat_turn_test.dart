import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/engine/chat_turn.dart';
import 'package:mindsync/engine/models.dart';

void main() {
  test('a results reply keeps every search result and its plan', () {
    final reply = ChatReply.fromJson({
      'nlu': {'available': true, 'intent': 'web_search', 'actions': ['web_search'], 'confidence': 0.9},
      'plan': {
        'plan_version': '1',
        'goal': 'Search the web for "best laptops"',
        'steps': [
          {'id': 's1', 'tool': 'web.search', 'args': {'query': 'best laptops', 'max_results': 5}},
        ],
      },
      'reply': {
        'kind': 'results',
        'text': 'Here is what I found for "best laptops".',
        'query': 'best laptops',
        'results': [
          {'title': 'Laptop guide', 'url': 'https://example.com/a', 'snippet': 'Buying tips.'},
          {'title': 'Top picks', 'url': 'https://example.com/b', 'snippet': ''},
        ],
      },
    });
    expect(reply.kind, 'results');
    expect(reply.query, 'best laptops');
    expect(reply.results.map((r) => r.url), ['https://example.com/a', 'https://example.com/b']);
    expect(reply.results.first.snippet, 'Buying tips.');
    expect(reply.plan!['plan_version'], '1');
    expect((reply.plan!['steps'] as List).single['tool'], 'web.search');
    expect(reply.nluAvailable, isTrue);
    expect(reply.intent, 'web_search');
  });

  test('a reply with no plan has no plan', () {
    final reply = ChatReply.fromJson({
      'nlu': {'available': false},
      'plan': null,
      'reply': {'kind': 'help', 'text': 'Try: search for tallest mountain.'},
    });
    expect(reply.plan, isNull);
    expect(reply.nluAvailable, isFalse);
    expect(reply.results, isEmpty);
  });

  test('odd shapes from the server never throw', () {
    final reply = ChatReply.fromJson({
      'reply': {'kind': 'results', 'results': 'not a list'},
      'plan': 'nope',
    });
    expect(reply.kind, 'results');
    expect(reply.results, isEmpty);
    expect(reply.plan, isNull);
    expect(reply.nluAvailable, isFalse);
  });

  test('the plan is shown as indented JSON that parses back to the same object', () {
    final plan = {
      'plan_version': '1',
      'goal': 'Open chrome',
      'steps': [
        {'id': 's1', 'tool': 'app.open', 'args': {'name': 'chrome'}},
      ],
    };
    final shown = prettyPlanJson(plan);
    expect(shown, contains('\n  "plan_version": "1"'));
    expect(jsonDecode(shown), plan);
  });

  test('a plan the command bar built has the same shape as a server plan', () {
    final json = planToJson(const ExecutionPlan(
      goal: 'Lock the screen',
      targetDeviceId: 'dev-pc',
      steps: [
        PlanStep(id: 's1', tool: 'system.lock', title: 'Lock the screen', args: {'confirm': true}),
        PlanStep(id: 's2', tool: 'app.open', title: 'Open chrome', args: {'name': 'chrome'}, dependsOn: ['s1']),
      ],
    ));
    expect(json, {
      'plan_version': '1',
      'goal': 'Lock the screen',
      'steps': [
        {'id': 's1', 'tool': 'system.lock', 'args': {'confirm': true}},
        {'id': 's2', 'tool': 'app.open', 'args': {'name': 'chrome'}, 'depends_on': ['s1']},
      ],
    });
  });
}
