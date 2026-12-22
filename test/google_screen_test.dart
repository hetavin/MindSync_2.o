import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mindsync/screens/google_screen.dart';
import 'package:mindsync/theme/mindsync_theme.dart';
import 'package:mindsync/widgets/mindsync_widgets.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);

Widget _app(Widget home) => MaterialApp(
      theme: MindSyncTheme.build(MindSyncColors.light),
      home: home,
    );

Map<String, dynamic> _event(String summary, String start, String end, {String location = ''}) => {
      'id': summary,
      'summary': summary,
      'start': start,
      'end': end,
      'all_day': false,
      'location': location,
      'attendees': <Map<String, String>>[],
    };

/// A connected account with every service granted. Lists are answered from the given data.
MockClient _server({
  List<Map<String, dynamic>> events = const [],
  List<Map<String, dynamic>> messages = const [],
  List<Map<String, dynamic>> contacts = const [],
}) =>
    MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/status')) {
        return _json({
          'configured': true,
          'connected': true,
          'google_email': 'alex@example.com',
          'services': {'calendar': true, 'gmail': true, 'contacts': true},
        });
      }
      if (path.endsWith('/gmail/messages')) return _json({'messages': messages});
      if (path.endsWith('/contacts')) return _json({'contacts': contacts});
      if (path.endsWith('/calendar/events')) return _json({'events': events});
      return _json({'detail': 'not used in this test'}, 404);
    });

Future<void> _pumpGoogle(WidgetTester tester, MockClient client, {required Size size}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(_app(GoogleScreen(baseUrl: 'https://mindsync.test', token: 't', client: client)));
  await tester.pumpAndSettle();
}

/// Opens a section by its name, from the side navigation (wide) or the tabs (phone).
Future<void> _openSection(WidgetTester tester, String label) async {
  final inTabs = find.descendant(of: find.byType(SegmentedPillBar), matching: find.text(label));
  final target = inTabs.evaluate().isNotEmpty
      ? inTabs
      : find.descendant(of: find.byKey(ValueKey('google-nav-$label')), matching: find.text(label));
  await tester.tap(target);
  await tester.pumpAndSettle();
}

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

  testWidgets('desktop: account and sections sit in two columns, and the calendar list is not clipped',
      (tester) async {
    await _pumpGoogle(
      tester,
      _server(events: [
        _event('Team sync', '2026-12-22T09:00:00+00:00', '2026-12-22T09:30:00+00:00', location: 'Room 2'),
        _event('Design review', '2026-12-22T11:00:00+00:00', '2026-12-22T12:00:00+00:00'),
        _event('Retro', '2026-12-23T16:00:00+00:00', '2026-12-23T17:00:00+00:00'),
      ]),
      size: const Size(1280, 800),
    );

    // Left column: the account, its status pills, Disconnect and the section navigation.
    final sidebar = tester.getRect(find.byKey(const ValueKey('google-sidebar')));
    expect(sidebar.width, 300);
    expect(find.text('Connected as alex@example.com'), findsOneWidget);
    expect(
      find.descendant(of: find.byKey(const ValueKey('google-sidebar')), matching: find.text('Disconnect Google')),
      findsOneWidget,
    );

    // Right column: the selected section, to the right of the sidebar and filling the height.
    final section = tester.getRect(find.byKey(const ValueKey('google-section')));
    expect(section.left, greaterThan(sidebar.right));
    expect(section.bottom, lessThanOrEqualTo(800));
    expect(section.height, greaterThan(400));

    await _openSection(tester, 'Calendar');
    final calendarSection = tester.getRect(find.byKey(const ValueKey('google-section')));
    expect(find.text('Tue 22 Dec 2026'), findsOneWidget);
    expect(find.text('Wed 23 Dec 2026'), findsOneWidget);
    for (final title in ['Team sync', 'Design review', 'Retro']) {
      final rect = tester.getRect(find.text(title));
      expect(rect.top, greaterThanOrEqualTo(calendarSection.top), reason: '$title is not cut off at the top');
      expect(rect.bottom, lessThanOrEqualTo(calendarSection.bottom), reason: '$title is not cut off at the bottom');
    }
    expect(find.text('09:00 to 09:30'), findsOneWidget);
    expect(find.text('Room 2'), findsOneWidget);
  });

  testWidgets('phone: one column, the tabs sit under the account, and the calendar list scrolls', (tester) async {
    final events = [
      for (var i = 1; i <= 12; i++)
        _event('Event $i', '2026-12-22T${(7 + i).toString().padLeft(2, '0')}:00:00+00:00', ''),
    ];
    await _pumpGoogle(tester, _server(events: events), size: const Size(390, 844));

    expect(find.byKey(const ValueKey('google-sidebar')), findsNothing);
    final tabs = tester.getRect(find.byType(SegmentedPillBar));
    expect(tester.getRect(find.text('Connected as alex@example.com')).bottom, lessThanOrEqualTo(tabs.top));
    final section = tester.getRect(find.byKey(const ValueKey('google-section')));
    expect(section.top, greaterThanOrEqualTo(tabs.bottom));
    expect(section.width, greaterThan(340), reason: 'the section uses the full phone width');
    expect(section.bottom, lessThanOrEqualTo(844));

    await _openSection(tester, 'Calendar');
    await tester.scrollUntilVisible(
      find.text('Event 12'),
      200,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('calendar-list')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Event 12'), findsOneWidget);
    expect(tester.getRect(find.text('Event 12')).bottom, lessThanOrEqualTo(844));
  });

  testWidgets('each section shows a plain empty state when it has nothing to list', (tester) async {
    await _pumpGoogle(tester, _server(), size: const Size(1280, 800));

    expect(find.widgetWithText(EmptyStateText, 'No emails to show.'), findsOneWidget);
    await _openSection(tester, 'Contacts');
    expect(find.widgetWithText(EmptyStateText, 'No contacts found.'), findsOneWidget);
    await _openSection(tester, 'Calendar');
    expect(find.widgetWithText(EmptyStateText, 'No upcoming events.'), findsOneWidget);
  });
}
