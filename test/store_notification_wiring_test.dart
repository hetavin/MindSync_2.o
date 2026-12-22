import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:mindsync/services/native_bridge.dart';
import 'package:mindsync/services/notification_inbox.dart';
import 'package:mindsync/state/mind_sync_store.dart';

Map<String, dynamic> _alertJson(
  String id, {
  String type = 'new_device_login',
  String created = '2026-12-01T09:30:00Z',
  bool read = false,
  bool acknowledged = false,
}) =>
    {
      'id': id,
      'event_type': type,
      'severity': 'critical',
      'title': 'New Device Login',
      'message': 'New sign-in',
      'device_name': 'HOME-PC',
      'device_type': 'Windows',
      'platform': 'windows',
      'location': 'Bengaluru',
      'read': read,
      'read_at': read ? created : null,
      'acknowledged': acknowledged,
      'acknowledged_at': acknowledged ? created : null,
      'created_at': created,
    };

/// A fake account: the alert queue and history the server holds, and every call made to it.
class _Account {
  _Account({List<Map<String, dynamic>>? pending, List<Map<String, dynamic>>? history})
      : pending = pending ?? [],
        history = history ?? [];

  final List<Map<String, dynamic>> pending;
  final List<Map<String, dynamic>> history;
  final List<String> calls = [];
  final List<String> delivered = [];

  /// When true, a deliver call fails with a server error.
  bool failDeliver = false;

  late final MindSyncApi api = MindSyncApi(
    baseUrl: 'https://example.test',
    client: MockClient(_handle),
  );

  static final _action = RegExp(r'^/v1/security-notifications/([^/]+)/(deliver|read|acknowledge)$');

  Future<http.Response> _handle(http.Request r) async {
    final path = r.url.path;
    calls.add('${r.method} $path');
    if (r.method == 'GET' && path == '/v1/security-notifications/pending') {
      return _ok({'notifications': pending});
    }
    if (r.method == 'GET' && path == '/v1/security-notifications') {
      return _ok({
        'notifications': history,
        'total': history.length,
        'unread_count': history.where((n) => n['read'] != true).length,
        'limit': 50,
        'offset': 0,
      });
    }
    if (r.method == 'POST' && path == '/v1/security-notifications/read-all') {
      return _ok({'status': 'ok'});
    }
    final m = _action.firstMatch(path);
    if (r.method == 'POST' && m != null) {
      final id = m.group(1)!;
      switch (m.group(2)!) {
        case 'deliver':
          if (failDeliver) return http.Response('{"detail":"try later"}', 500);
          delivered.add(id);
          return _ok({'status': 'delivered'});
        case 'read':
          return _ok({'notification': _alertJson(id, read: true)});
        case 'acknowledge':
          return _ok({'notification': _alertJson(id, read: true, acknowledged: true)});
      }
    }
    return http.Response('{"detail":"unexpected ${r.method} $path"}', 500);
  }

  static http.Response _ok(Object body) =>
      http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
}

class _FakeNotifier implements SecurityAlertNotifier {
  final List<String> shown = [];
  final List<String> cancelled = [];
  List<String> acks = [];

  @override
  Future<void> show(SecurityNotificationItem item) async => shown.add(item.id);

  @override
  Future<void> cancel(String id) async => cancelled.add(id);

  @override
  Future<List<String>> takePendingAcks() async {
    final out = acks;
    acks = [];
    return out;
  }
}

void main() {
  late _Account account;
  late _FakeNotifier notifier;
  late MindSyncStore store;

  MindSyncStore storeWith(_Account a, {bool signedIn = true}) {
    final s = MindSyncStore(api: a.api, alertNotifier: notifier);
    if (signedIn) s.sessionToken = 'tok';
    addTearDown(s.dispose);
    return s;
  }

  setUp(() {
    account = _Account();
    notifier = _FakeNotifier();
    store = storeWith(account);
  });

  group('pending alerts from the server', () {
    test('a new alert while the app is open is kept, delivered once, and not raised as a system notification',
        () async {
      account.pending.add(_alertJson('sec-1'));

      await store.checkPendingSecurityNotifications(appInForeground: true);

      expect(store.inbox.securityAlerts.map((a) => a.id), ['sec-1']);
      expect(account.delivered, ['sec-1']);
      expect(notifier.shown, isEmpty);

      // The server still lists it on the next poll: it is refreshed, not shown or delivered again.
      await store.checkPendingSecurityNotifications(appInForeground: true);
      expect(store.inbox.securityAlerts, hasLength(1));
      expect(account.delivered, ['sec-1']);
      expect(notifier.shown, isEmpty);
    });

    test('a new alert while the app is in the background is also raised as a system notification', () async {
      account.pending.add(_alertJson('sec-2'));

      await store.checkPendingSecurityNotifications(appInForeground: false);

      expect(notifier.shown, ['sec-2']);
      expect(account.delivered, ['sec-2']);
      expect(store.inbox.securityAlerts.single.id, 'sec-2');
    });

    test('an alert the server refuses to mark delivered is still kept in the inbox', () async {
      account.pending.add(_alertJson('sec-3'));
      account.failDeliver = true;

      await store.checkPendingSecurityNotifications(appInForeground: true);

      expect(store.inbox.securityAlerts.map((a) => a.id), ['sec-3']);
      expect(account.delivered, isEmpty);
    });

    test('"That was me" tapped while the app was closed is sent to the server and clears the system notification',
        () async {
      account.history.add(_alertJson('sec-4'));
      notifier.acks = ['sec-4'];

      await store.checkPendingSecurityNotifications();

      expect(notifier.cancelled, ['sec-4']);
      expect(account.calls, contains('POST /v1/security-notifications/sec-4/acknowledge'));
      expect(store.inbox.securityAlerts.single.acknowledged, isTrue);
      expect(notifier.acks, isEmpty, reason: 'taken once, not again on the next check');
    });

    test('with no session nothing is requested', () async {
      final signedOut = storeWith(account, signedIn: false);
      await signedOut.checkPendingSecurityNotifications();
      await signedOut.syncSecurityNotifications();
      expect(account.calls, isEmpty);
    });
  });

  group('the alert list from the server', () {
    test('the history loads newest first whatever order the server sends it in', () async {
      account.history.addAll([
        _alertJson('old', created: '2026-11-01T08:00:00Z'),
        _alertJson('new', created: '2026-12-02T08:00:00Z'),
        _alertJson('mid', created: '2026-11-20T08:00:00Z'),
      ]);

      await store.syncSecurityNotifications();

      expect(store.inbox.securityAlerts.map((a) => a.id), ['new', 'mid', 'old']);
    });

    test('the list keeps at most the newest 200 alerts', () async {
      for (var i = 0; i < 205; i++) {
        final day = DateTime.utc(2026, 1, 1).add(Duration(hours: i));
        account.history.add(_alertJson('a$i', created: day.toIso8601String()));
      }

      await store.syncSecurityNotifications();

      expect(store.inbox.securityAlerts, hasLength(NotificationInbox.maxSecurityAlerts));
      expect(store.inbox.securityAlerts.first.id, 'a204');
    });

    test('marking one alert read changes it at once and tells the server', () async {
      account.history.add(_alertJson('sec-5'));
      await store.syncSecurityNotifications();
      expect(store.inbox.securityAlerts.single.read, isFalse);

      await store.markSecurityNotificationRead('sec-5');

      expect(store.inbox.securityAlerts.single.read, isTrue);
      expect(account.calls, contains('POST /v1/security-notifications/sec-5/read'));
      expect(store.inbox.unreadCount, 0);
    });

    test('marking all read tells the server once', () async {
      account.history.addAll([_alertJson('a'), _alertJson('b')]);
      await store.syncSecurityNotifications();
      expect(store.inbox.securityUnread, 2);

      await store.markAllSecurityNotificationsRead();

      expect(store.inbox.securityUnread, 0);
      expect(account.calls.where((c) => c == 'POST /v1/security-notifications/read-all'), hasLength(1));
    });

    test('"That was me" on an open alert clears its system notification and confirms it on the server', () async {
      account.history.add(_alertJson('sec-6'));
      await store.syncSecurityNotifications();

      await store.acknowledgeSecurityNotification('sec-6');

      expect(notifier.cancelled, ['sec-6']);
      expect(account.calls, contains('POST /v1/security-notifications/sec-6/acknowledge'));
      expect(store.inbox.securityAlerts.single.acknowledged, isTrue);
    });
  });
}
