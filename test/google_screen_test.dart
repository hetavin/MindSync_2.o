import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mindsync/screens/google_screen.dart';
import 'package:mindsync/theme/mindsync_theme.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);

Widget _app(Widget home) => MaterialApp(
      theme: MindSyncTheme.build(MindSyncColors.light),
      home: home,
    );

void main() {
  testWidgets('not connected: shows the state and a Connect button, no Google sections', (tester) async {
    final client = MockClient((request) async {
      expect(request.url.path, '/v1/integrations/google/status');
      return _json({
        'configured': true,
        'connected': false,
        'google_email': null,
        'services': {'calendar': false, 'gmail': false, 'contacts': false},
      });
    });

    await tester.pumpWidget(_app(GoogleScreen(baseUrl: 'https://mindsync.test', token: 't', client: client)));
    await tester.pumpAndSettle();

    expect(find.text('Not connected'), findsOneWidget);
    expect(find.text('Connect Google'), findsOneWidget);
    expect(find.text('Write email'), findsNothing);
    expect(find.text('Disconnect Google'), findsNothing);
  });

  testWidgets('an email is sent only after the confirm step', (tester) async {
    tester.view.physicalSize = const Size(900, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final sent = <Map<String, dynamic>>[];
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/status')) {
        return _json({
          'configured': true,
          'connected': true,
          'google_email': 'alex@example.com',
          'services': {'calendar': true, 'gmail': true, 'contacts': true},
        });
      }
      if (path.endsWith('/gmail/messages')) return _json({'messages': []});
      if (path.endsWith('/gmail/send')) {
        sent.add(jsonDecode(request.body) as Map<String, dynamic>);
        return _json({'ok': true, 'id': 'm1', 'thread_id': 't1'});
      }
      return _json({'detail': 'not used in this test'}, 404);
    });

    await tester.pumpWidget(_app(GoogleScreen(baseUrl: 'https://mindsync.test', token: 't', client: client)));
    await tester.pumpAndSettle();
    expect(find.text('Connected as alex@example.com'), findsOneWidget);

    await tester.tap(find.text('Write email'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('gmail-to')), 'bob@example.com');
    await tester.enterText(find.byKey(const ValueKey('gmail-subject')), 'Lunch');
    await tester.enterText(find.byKey(const ValueKey('gmail-body')), 'Noon works?');

    // Review opens the confirm dialog. The draft is not sent yet.
    await tester.tap(find.text('Review email'));
    await tester.pumpAndSettle();
    expect(find.text('Send this email?'), findsOneWidget);
    expect(sent, isEmpty, reason: 'nothing is sent before the user confirms');

    // Cancel leaves the draft unsent.
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Cancel')));
    await tester.pumpAndSettle();
    expect(find.text('Send this email?'), findsNothing);
    expect(sent, isEmpty, reason: 'cancelling the confirm does not send');

    // Only the confirm button sends it.
    await tester.tap(find.text('Review email'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send email'));
    await tester.pumpAndSettle();
    expect(sent, hasLength(1));
    expect(sent.single['to'], 'bob@example.com');
    expect(sent.single['subject'], 'Lunch');
    expect(sent.single['body'], 'Noon works?');
  });
}
