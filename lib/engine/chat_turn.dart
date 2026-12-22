import 'dart:convert';

import 'models.dart';

// Chat messages and the server's reply to one message.
//
// The server writes no free text. A reply is a fixed sentence, a list of search results, and, when something runs,
// the plan JSON. The app shows that plan as it is and runs the same plan.

enum ChatRole { user, assistant }

class ChatResult {
  const ChatResult({required this.title, required this.url, required this.snippet});

  final String title;
  final String url;
  final String snippet;

  factory ChatResult.fromJson(Map<String, dynamic> json) => ChatResult(
        title: (json['title'] ?? '').toString(),
        url: (json['url'] ?? '').toString(),
        snippet: (json['snippet'] ?? '').toString(),
      );
}

class ChatMessage {
  const ChatMessage({
    required this.role,
    required this.text,
    this.results = const [],
    this.query,
    this.planJson,
  });

  final ChatRole role;
  final String text;
  final List<ChatResult> results;
  final String? query;

  /// The plan as indented JSON, when this message shows a plan.
  final String? planJson;
}

class ChatReply {
  const ChatReply({
    required this.kind,
    required this.text,
    this.results = const [],
    this.query,
    this.plan,
    this.nluAvailable = false,
    this.intent,
  });

  /// results, desktop, local_time, ask, refused, help, text
  final String kind;
  final String text;
  final List<ChatResult> results;
  final String? query;

  /// The plan the server built: `{plan_version, goal, steps: [{id, tool, args}]}`. Null when nothing runs.
  final Map<String, dynamic>? plan;
  final bool nluAvailable;
  final String? intent;

  factory ChatReply.fromJson(Map<String, dynamic> json) {
    final reply = _map(json['reply']);
    final nlu = _map(json['nlu']);
    final plan = _map(json['plan']);
    final rawResults = reply['results'];
    return ChatReply(
      kind: (reply['kind'] ?? 'text').toString(),
      text: (reply['text'] ?? '').toString(),
      results: rawResults is List
          ? rawResults.whereType<Map>().map((m) => ChatResult.fromJson(Map<String, dynamic>.from(m))).toList()
          : const [],
      query: reply['query']?.toString(),
      plan: plan.isEmpty ? null : plan,
      nluAvailable: nlu['available'] == true,
      intent: nlu['intent']?.toString(),
    );
  }

  static Map<String, dynamic> _map(Object? value) =>
      value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};
}

/// The plan as indented JSON, exactly as the chat shows it.
String prettyPlanJson(Map<String, dynamic> plan) => const JsonEncoder.withIndent('  ').convert(plan);

/// The same JSON shape for a plan the command bar built, so both paths show one format.
Map<String, dynamic> planToJson(ExecutionPlan plan) => {
      'plan_version': plan.planVersion,
      'goal': plan.goal,
      'steps': [
        for (final s in plan.steps)
          {
            'id': s.id,
            'tool': s.tool,
            'args': s.args,
            if (s.dependsOn.isNotEmpty) 'depends_on': s.dependsOn,
          },
      ],
    };
