import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mindsync/services/google_api.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);

void main() {
  group('plain parsing', () {
    test('status reads the connection and the granted services', () {
      final status = parseGoogleStatus({
        'configured': true,
        'connected': true,
        'google_email': 'alex@example.com',
        'services': {'calendar': true, 'gmail': false, 'contacts': true},
        'scopes': ['https://www.googleapis.com/auth/gmail.modify'],
      });
      expect(status.configured, isTrue);
      expect(status.connected, isTrue);
      expect(status.googleEmail, 'alex@example.com');
      expect(status.calendar, isTrue);
      expect(status.gmail, isFalse);
      expect(status.contacts, isTrue);
    });

    test('status with no fields reads as not configured and not connected', () {
      final status = parseGoogleStatus({});
      expect(status.configured, isFalse);
      expect(status.connected, isFalse);
      expect(status.googleEmail, isNull);
      expect(status.gmail, isFalse);
    });

    test('connect start keeps an https sign-in link and its lifetime', () {
      final start = parseConnectStart({'auth_url': 'https://accounts.google.com/o/oauth2/auth?x=1', 'expires_in': 600});
      expect(start.authUrl, 'https://accounts.google.com/o/oauth2/auth?x=1');
      expect(start.expiresIn, 600);
    });

    test('connect start refuses a link that is not https or is missing', () {
      expect(
        () => parseConnectStart({'auth_url': 'http://example.test/login', 'expires_in': 600}),
        throwsA(isA<GoogleApiException>()),
      );
      expect(() => parseConnectStart({}), throwsA(isA<GoogleApiException>()));
    });

    test('calendar events map fields, all-day flag and guest emails', () {
      final events = parseCalendarEvents({
        'events': [
          {
            'id': 'e1',
            'summary': 'Standup',
            'start': '2026-12-22T09:00:00+00:00',
            'end': '2026-12-22T09:15:00+00:00',
            'all_day': false,
            'location': 'Room 2',
            'attendees': [
              {'email': 'a@example.com', 'name': 'A'},
              {'email': ''},
            ],
          },
          {'id': 'e2', 'summary': '', 'start': '2026-12-24', 'end': '2026-12-25', 'all_day': true},
          'not a map',
        ],
      });
      expect(events, hasLength(2));
      expect(events[0].summary, 'Standup');
      expect(events[0].location, 'Room 2');
      expect(events[0].attendees, ['a@example.com']);
      expect(events[1].summary, '(No title)');
      expect(events[1].allDay, isTrue);
      expect(events[1].start, '2026-12-24');
    });

    test('a created event is read from the "event" wrapper', () {
      final event = parseCalendarEventReply({
        'event': {'id': 'e9', 'summary': 'Dentist', 'start': '2026-12-30', 'all_day': true},
      });
      expect(event.id, 'e9');
      expect(event.summary, 'Dentist');
    });

    test('gmail list keeps subject, sender, unread flag and no body', () {
      final messages = parseGmailMessages({
        'messages': [
          {
            'id': 'm1',
            'thread_id': 't1',
            'from': 'Bob <bob@example.com>',
            'to': 'me@example.com',
            'subject': '',
            'date': 'Mon, 21 Dec 2026 10:00:00',
            'snippet': 'Lunch?',
            'unread': true,
          },
        ],
      });
      expect(messages, hasLength(1));
      expect(messages.single.subject, '(No subject)');
      expect(messages.single.from, 'Bob <bob@example.com>');
      expect(messages.single.snippet, 'Lunch?');
      expect(messages.single.unread, isTrue);
      expect(messages.single.body, isEmpty);
    });

    test('gmail detail reads the body from the "message" wrapper', () {
      final message = parseGmailDetail({
        'message': {'id': 'm1', 'subject': 'Plan', 'body': 'See you at noon.', 'snippet': 'See you'},
      });
      expect(message.subject, 'Plan');
      expect(message.body, 'See you at noon.');
    });

    test('send reply gives the sent id only when Google confirmed the send', () {
      expect(parseSendReply({'ok': true, 'id': 'm7', 'thread_id': 't7'}), 'm7');
      expect(() => parseSendReply({'ok': false}), throwsA(isA<GoogleApiException>()));
      expect(() => parseSendReply({}), throwsA(isA<GoogleApiException>()));
    });

    test('contacts keep emails and phones as lists and fall back to a name', () {
      final contacts = parseContacts({
        'contacts': [
          {
            'resource_name': 'people/1',
            'name': 'Sam Lee',
            'emails': ['sam@example.com', ''],
            'phones': ['+1 555 0100'],
            'organization': 'Acme',
          },
          {'resource_name': 'people/2', 'name': '', 'emails': [], 'phones': [], 'organization': ''},
        ],
      });
      expect(contacts[0].name, 'Sam Lee');
      expect(contacts[0].emails, ['sam@example.com']);
      expect(contacts[0].phones, ['+1 555 0100']);
      expect(contacts[0].organization, 'Acme');
      expect(contacts[1].name, 'Unnamed contact');
    });
  });

  group('error mapping', () {
    test('the server detail text is shown as it is', () {
      expect(
        googleErrorMessage(503, '{"detail":"Google Workspace is not set up on the server yet."}'),
        'Google Workspace is not set up on the server yet.',
      );
    });

    test('a validation error names the first problem, with the pydantic prefix removed', () {
      expect(
        googleErrorMessage(422, '{"detail":[{"msg":"Value error, enter a valid email address"}]}'),
        'Check the details you entered: enter a valid email address.',
      );
    });

    test('a validation error listed under "errors" is read too', () {
      expect(
        googleErrorMessage(422, '{"detail":{"errors":[{"msg":"field required"}]}}'),
        'Check the details you entered: field required.',
      );
    });

    test('an answer without a detail gets a plain message for its status', () {
      expect(googleErrorMessage(401, '{}'), 'Your MindSync session ended. Sign in again.');
      expect(googleErrorMessage(403, ''), 'Google did not allow that. Reconnect Google and allow this service.');
      expect(googleErrorMessage(429, 'not json'), 'Too many attempts. Wait a few minutes and try again.');
      expect(googleErrorMessage(500, '{}'), contains('error 500'));
      expect(googleErrorMessage(418, '<html>'), 'Something went wrong (error 418).');
    });
  });

  group('GoogleApi over a fake client', () {
    test('status goes to the account route with the bearer token and no double slash', () async {
      late http.Request seen;
      final api = GoogleApi(
        baseUrl: 'https://mindsync.test/',
        token: 'token-1',
        client: MockClient((request) async {
          seen = request;
          return _json({'configured': true, 'connected': false});
        }),
      );
      final status = await api.status();
      expect(seen.method, 'GET');
      expect(seen.url.toString(), 'https://mindsync.test/v1/integrations/google/status');
      expect(seen.headers['Authorization'], 'Bearer token-1');
      expect(status.connected, isFalse);
    });

    test('poll is null while Google\'s page is open, then the status once connected', () async {
      var calls = 0;
      final api = GoogleApi(
        baseUrl: 'https://mindsync.test',
        token: 't',
        client: MockClient((request) async {
          calls++;
          if (calls == 1) return http.Response('{"status":"pending"}', 202);
          return _json({'configured': true, 'connected': true, 'services': {'gmail': true}});
        }),
      );
      final connectId = 'c' * 32;
      expect(await api.pollConnect(connectId), isNull);
      final connected = await api.pollConnect(connectId);
      expect(connected?.connected, isTrue);
      expect(connected?.gmail, isTrue);
    });

    test('a refused poll throws with the server message and status', () async {
      final api = GoogleApi(
        baseUrl: 'https://mindsync.test',
        token: 't',
        client: MockClient((_) async => _json({'detail': 'Google authorization was cancelled.'}, 400)),
      );
      await expectLater(
        api.pollConnect('c' * 32),
        throwsA(isA<GoogleApiException>()
            .having((e) => e.statusCode, 'statusCode', 400)
            .having((e) => e.message, 'message', 'Google authorization was cancelled.')),
      );
    });

    test('a timeout and a dropped connection give readable messages with status 0', () async {
      final slow = GoogleApi(
        baseUrl: 'https://mindsync.test',
        token: 't',
        client: MockClient((_) async => throw TimeoutException('slow')),
      );
      await expectLater(
        slow.status(),
        throwsA(isA<GoogleApiException>()
            .having((e) => e.statusCode, 'statusCode', 0)
            .having((e) => e.message, 'message', contains('waking up'))),
      );

      final offline = GoogleApi(
        baseUrl: 'https://mindsync.test',
        token: 't',
        client: MockClient((_) async => throw http.ClientException('offline')),
      );
      await expectLater(
        offline.status(),
        throwsA(isA<GoogleApiException>().having((e) => e.message, 'message', contains('Could not reach'))),
      );
    });

    test('an answer that is not JSON on success is reported, not thrown as a format error', () async {
      final api = GoogleApi(
        baseUrl: 'https://mindsync.test',
        token: 't',
        client: MockClient((_) async => http.Response('<html>', 200)),
      );
      await expectLater(
        api.status(),
        throwsA(isA<GoogleApiException>().having((e) => e.statusCode, 'statusCode', 0)),
      );
    });

    test('sendGmail posts only the filled fields and returns the sent id', () async {
      late Map<String, dynamic> sent;
      late String path;
      final api = GoogleApi(
        baseUrl: 'https://mindsync.test',
        token: 't',
        client: MockClient((request) async {
          path = request.url.path;
          sent = jsonDecode(request.body) as Map<String, dynamic>;
          return _json({'ok': true, 'id': 'm9', 'thread_id': 't9'});
        }),
      );
      final id = await api.sendGmail(to: ' bob@example.com ', subject: 'Hi', body: 'Text');
      expect(path, '/v1/integrations/google/gmail/send');
      expect(sent, {'to': 'bob@example.com', 'subject': 'Hi', 'body': 'Text'});
      expect(id, 'm9');
    });

    test('createContact leaves out blank optional fields', () async {
      late Map<String, dynamic> sent;
      final api = GoogleApi(
        baseUrl: 'https://mindsync.test',
        token: 't',
        client: MockClient((request) async {
          sent = jsonDecode(request.body) as Map<String, dynamic>;
          return _json({'contact': {'name': 'Sam', 'emails': ['sam@example.com']}}, 201);
        }),
      );
      final contact = await api.createContact(name: 'Sam', email: 'sam@example.com', phone: '  ', organization: '');
      expect(sent, {'name': 'Sam', 'email': 'sam@example.com'});
      expect(contact.name, 'Sam');
    });

    test('calendarEvents sends max_results and q only when a search is typed', () async {
      final queries = <Map<String, String>>[];
      final api = GoogleApi(
        baseUrl: 'https://mindsync.test',
        token: 't',
        client: MockClient((request) async {
          queries.add(request.url.queryParameters);
          return _json({'events': []});
        }),
      );
      await api.calendarEvents();
      await api.calendarEvents(query: ' lunch ');
      expect(queries[0], {'max_results': '15'});
      expect(queries[1], {'max_results': '15', 'q': 'lunch'});
    });
  });
}
