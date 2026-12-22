import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/services/notification_inbox.dart';

SecurityNotificationItem alert(
  String id, {
  String eventType = 'new_device_login',
  DateTime? createdAt,
  bool read = false,
  String severity = 'critical',
}) =>
    SecurityNotificationItem(
      id: id,
      eventType: eventType,
      severity: severity,
      title: 'New Device Login Detected',
      message: 'New sign-in on HOME-WORKSTATION',
      deviceType: 'Windows',
      platform: 'windows',
      deviceName: 'HOME-WORKSTATION',
      location: 'Bengaluru, KA, IN',
      createdAt: createdAt ?? DateTime(2026, 12, 1, 9, 30),
      read: read,
    );

void main() {
  final now = DateTime(2026, 12, 3, 12);

  test('an alert from the server reads its fields, and read_at means read', () {
    final item = SecurityNotificationItem.fromJson({
      'id': 'sec-login-1',
      'event_type': 'new_device_login',
      'severity': 'critical',
      'title': 'New Device Login Detected',
      'message': 'New sign-in',
      'device_name': 'HOME-WORKSTATION',
      'device_type': 'Windows',
      'platform': 'windows',
      'location': 'Bengaluru, KA, IN',
      'ip': '203.0.113.42',
      'read': false,
      'acknowledged': false,
      'created_at': '2026-12-01T09:30:00Z',
    });
    expect(item.id, 'sec-login-1');
    expect(item.deviceName, 'HOME-WORKSTATION');
    expect(item.location, 'Bengaluru, KA, IN');
    expect(item.read, isFalse);
    expect(item.acknowledged, isFalse);
    expect(item.createdAt.toUtc(), DateTime.utc(2026, 12, 1, 9, 30));

    final readOne = SecurityNotificationItem.fromJson({
      'id': 'x',
      'read_at': '2026-12-02T10:00:00Z',
      'acknowledged_at': '2026-12-02T10:01:00Z',
    });
    expect(readOne.read, isTrue);
    expect(readOne.acknowledged, isTrue);

    final bare = SecurityNotificationItem.fromJson({'id': 'y'});
    expect(bare.eventType, 'security_alert');
    expect(bare.title, 'Security Alert');
    expect(bare.deviceType, 'Unknown');
  });

  test('an alert with no id is dropped', () {
    final inbox = NotificationInbox();
    expect(inbox.receive(alert(''), appInForeground: true), SecurityArrival.ignored);
    expect(inbox.securityAlerts, isEmpty);
  });

  test('a new alert while the app is open is shown in the app only', () {
    final inbox = NotificationInbox();
    expect(inbox.receive(alert('sec-login-1'), appInForeground: true), SecurityArrival.inApp);
    expect(inbox.securityAlerts.single.id, 'sec-login-1');
  });

  test('a new alert while the app is in the background is also a system notification', () {
    final inbox = NotificationInbox();
    expect(inbox.receive(alert('sec-login-2'), appInForeground: false), SecurityArrival.background);
  });

  test('the same alert arriving again refreshes the stored copy and is not shown twice', () {
    final inbox = NotificationInbox();
    inbox.receive(alert('sec-1'), appInForeground: false);
    final again = alert('sec-1', severity: 'warn');
    expect(inbox.receive(again, appInForeground: false), SecurityArrival.refreshed);
    expect(inbox.securityAlerts, hasLength(1));
    expect(inbox.securityAlerts.single.severity, 'warn');
  });

  test('new alerts go first, so the list is newest first', () {
    final inbox = NotificationInbox();
    inbox.receive(alert('old'), appInForeground: true);
    inbox.receive(alert('newer'), appInForeground: true);
    expect(inbox.securityAlerts.map((a) => a.id), ['newer', 'old']);
  });

  test('loading history sorts it newest first', () {
    final inbox = NotificationInbox();
    inbox.loadSecurityHistory([
      alert('a', createdAt: DateTime(2026, 12, 1)),
      alert('c', createdAt: DateTime(2026, 12, 3)),
      alert('b', createdAt: DateTime(2026, 12, 2)),
    ]);
    expect(inbox.securityAlerts.map((a) => a.id), ['c', 'b', 'a']);
  });

  test('the list keeps at most 200 alerts and drops the oldest', () {
    final inbox = NotificationInbox();
    for (var i = 0; i < 205; i++) {
      inbox.receive(alert('s$i'), appInForeground: true);
    }
    expect(inbox.securityAlerts, hasLength(NotificationInbox.maxSecurityAlerts));
    expect(inbox.securityAlerts.first.id, 's204');
    expect(inbox.securityAlerts.any((a) => a.id == 's0'), isFalse);
  });

  test('filtering by event type, with all for every alert', () {
    final inbox = NotificationInbox()
      ..loadSecurityHistory([
        alert('l1'),
        alert('p1', eventType: 'password_change'),
        alert('l2'),
      ]);
    expect(inbox.securityOfType('all').length, 3);
    expect(inbox.securityOfType('new_device_login').map((a) => a.id), ['l1', 'l2']);
    expect(inbox.securityOfType('device_removed'), isEmpty);
  });

  test('read state: the first read time is kept and the unread count follows', () {
    final inbox = NotificationInbox()
      ..loadSecurityHistory([alert('a'), alert('b')]);
    expect(inbox.securityUnread, 2);

    inbox.markSecurityRead('a', now);
    final firstRead = inbox.securityAlerts.firstWhere((a) => a.id == 'a').readAt;
    expect(firstRead, now);
    inbox.markSecurityRead('a', now.add(const Duration(hours: 1)));
    expect(inbox.securityAlerts.firstWhere((a) => a.id == 'a').readAt, now);
    expect(inbox.securityUnread, 1);
  });

  test('the bell count adds unread notices to unread alerts, and mark all read clears both', () {
    final inbox = NotificationInbox()
      ..loadSecurityHistory([alert('a')])
      ..addApp(AppNotification(id: 'n1', at: now, tone: 'ok', title: 'Run finished', body: 'Done'))
      ..addApp(AppNotification(id: 'n2', at: now, tone: 'err', title: 'Run failed', body: 'Boom'));
    expect(inbox.unreadCount, 3);

    inbox.markAppRead('n1');
    expect(inbox.unreadCount, 2);

    inbox.markAllRead(now);
    expect(inbox.unreadCount, 0);
    expect(inbox.securityAlerts.single.readAt, now);
  });

  test('app notices are newest first', () {
    final inbox = NotificationInbox()
      ..addApp(AppNotification(id: 'n1', at: now, tone: 'info', title: 'First', body: ''))
      ..addApp(AppNotification(id: 'n2', at: now, tone: 'info', title: 'Second', body: ''));
    expect(inbox.appNotifications.map((n) => n.title), ['Second', 'First']);
  });

  test('clearing security alerts leaves the app notices', () {
    final inbox = NotificationInbox()
      ..loadSecurityHistory([alert('a')])
      ..addApp(AppNotification(id: 'n1', at: now, tone: 'info', title: 'Kept', body: ''));
    inbox.clearSecurity();
    expect(inbox.securityAlerts, isEmpty);
    expect(inbox.appNotifications, hasLength(1));
  });
}
