/// Account security alerts and in-app notifications: what is kept, what is read, in what order,
/// and which alerts are new. Pure Dart. Showing a system notification is a separate step.
library;

/// An account security alert, as the server reports it.
class SecurityNotificationItem {
  SecurityNotificationItem({
    required this.id,
    required this.eventType,
    required this.severity,
    required this.title,
    required this.message,
    required this.deviceType,
    required this.platform,
    required this.createdAt,
    this.sourceSessionId,
    this.deviceName,
    this.osName,
    this.osVersion,
    this.os,
    this.ip,
    this.location,
    this.details = const {},
    this.read = false,
    this.readAt,
    this.acknowledged = false,
    this.acknowledgedAt,
    this.isCurrentDevice = false,
  });

  final String id;

  /// For example new_device_login, password_change, device_removed, security_settings_change.
  final String eventType;

  /// critical, warn or info.
  final String severity;
  final String title;
  final String message;
  final String? sourceSessionId;
  final String? deviceName;
  final String deviceType;
  final String platform;
  final String? osName;
  final String? osVersion;
  final String? os;
  final String? ip;
  final String? location;
  final Map<String, dynamic> details;
  bool read;
  DateTime? readAt;
  bool acknowledged;
  DateTime? acknowledgedAt;
  final bool isCurrentDevice;
  final DateTime createdAt;

  factory SecurityNotificationItem.fromJson(Map<String, dynamic> j) => SecurityNotificationItem(
        id: '${j['id'] ?? ''}',
        eventType: (j['event_type'] as String?) ?? 'security_alert',
        severity: (j['severity'] as String?) ?? 'warn',
        title: (j['title'] as String?) ?? 'Security Alert',
        message: (j['message'] as String?) ?? '',
        sourceSessionId: j['source_session_id'] as String?,
        deviceName: j['device_name'] as String?,
        deviceType: (j['device_type'] as String?) ?? 'Unknown',
        platform: (j['platform'] as String?) ?? 'unknown',
        osName: j['os_name'] as String?,
        osVersion: j['os_version'] as String?,
        os: j['os'] as String?,
        ip: j['ip'] as String?,
        location: j['location'] as String?,
        details: j['details'] is Map ? Map<String, dynamic>.from(j['details'] as Map) : const {},
        read: j['read'] == true || j['read_at'] != null,
        readAt: DateTime.tryParse('${j['read_at'] ?? ''}'),
        acknowledged: j['acknowledged'] == true || j['acknowledged_at'] != null,
        acknowledgedAt: DateTime.tryParse('${j['acknowledged_at'] ?? ''}'),
        isCurrentDevice: j['is_current_device'] == true,
        createdAt: DateTime.tryParse('${j['created_at'] ?? ''}') ?? DateTime.now(),
      );
}

/// A notice inside the app, such as a finished run or a failed job.
class AppNotification {
  AppNotification({
    required this.id,
    required this.at,
    required this.tone,
    required this.title,
    required this.body,
    this.linkPage,
    this.linkId,
    this.read = false,
  });

  final String id;
  final DateTime at;

  /// ok | warn | err | info
  final String tone;
  final String title;
  final String body;
  final String? linkPage;
  final String? linkId;
  bool read;
}

/// What happened when a security alert arrived.
enum SecurityArrival {
  /// It had no id, so it was dropped.
  ignored,

  /// It was seen before: the stored copy was refreshed and nothing new is shown.
  refreshed,

  /// It is new and the app is open: shown in the app only.
  inApp,

  /// It is new and the app is in the background: also shown as a system notification.
  background,
}

/// The alerts and notices the app keeps, with read state, ordering and de-duplication.
/// Both lists are newest first.
class NotificationInbox {
  /// The most security alerts kept; the oldest is dropped first.
  static const maxSecurityAlerts = 200;

  final List<SecurityNotificationItem> _security = [];
  final List<AppNotification> _app = [];
  final Set<String> _delivered = {};

  List<SecurityNotificationItem> get securityAlerts => List.unmodifiable(_security);
  List<AppNotification> get appNotifications => List.unmodifiable(_app);

  int get securityUnread => _security.where((n) => !n.read).length;

  /// Unread notices plus unread security alerts: the number on the bell.
  int get unreadCount => _app.where((n) => !n.read).length + securityUnread;

  /// Stores an alert. A known id replaces the stored copy in place; a new one goes first.
  void upsertSecurity(SecurityNotificationItem item) {
    final idx = _security.indexWhere((x) => x.id == item.id);
    if (idx >= 0) {
      _security[idx] = item;
      return;
    }
    _security.insert(0, item);
    if (_security.length > maxSecurityAlerts) {
      _security.removeRange(maxSecurityAlerts, _security.length);
    }
  }

  /// Replaces the list with the account's history, newest first.
  void loadSecurityHistory(Iterable<SecurityNotificationItem> items) {
    final sorted = items.toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _security
      ..clear()
      ..addAll(sorted.take(maxSecurityAlerts));
  }

  /// Handles an alert that just arrived. [appInForeground] is true while the app is open.
  SecurityArrival receive(SecurityNotificationItem item, {required bool appInForeground}) {
    if (item.id.isEmpty) return SecurityArrival.ignored;
    upsertSecurity(item);
    if (!_delivered.add(item.id)) return SecurityArrival.refreshed;
    return appInForeground ? SecurityArrival.inApp : SecurityArrival.background;
  }

  /// The alerts of one event type, newest first. "all" means every alert.
  List<SecurityNotificationItem> securityOfType(String eventType) =>
      eventType == 'all' ? List.of(_security) : _security.where((n) => n.eventType == eventType).toList();

  /// Marks one alert read. The first time it was read is kept.
  void markSecurityRead(String id, DateTime now) {
    for (final n in _security.where((x) => x.id == id)) {
      n.read = true;
      n.readAt ??= now;
    }
  }

  void markAllSecurityRead(DateTime now) {
    for (final n in _security) {
      n.read = true;
      n.readAt ??= now;
    }
  }

  void clearSecurity() => _security.clear();

  /// A new notice goes to the front.
  void addApp(AppNotification n) => _app.insert(0, n);

  void markAppRead(String id) {
    for (final n in _app.where((x) => x.id == id)) {
      n.read = true;
    }
  }

  void markAllAppRead() {
    for (final n in _app) {
      n.read = true;
    }
  }

  /// "Mark all read": every notice and every security alert.
  void markAllRead(DateTime now) {
    markAllAppRead();
    markAllSecurityRead(now);
  }
}
