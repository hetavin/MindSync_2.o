import 'dart:io';

import 'package:flutter/services.dart';

import 'chunked_download.dart';
import 'notification_inbox.dart';

/// Shows a system notification for an account security alert.
abstract class SecurityAlertNotifier {
  Future<void> show(SecurityNotificationItem item);

  Future<void> cancel(String id);

  /// Alerts whose "That was me" button was tapped while the app was not running.
  Future<List<String>> takePendingAcks();
}

/// Android's notification channel (`ai.mindsync/notifications`, implemented in MainActivity.kt,
/// SecurityNotifier.kt and TaskNotifier.kt). Calls fail quietly where the native side is missing.
class NativeNotifier implements SecurityAlertNotifier {
  NativeNotifier({this.onAction, MethodChannel? channel}) : _channel = channel ?? const MethodChannel(channelName) {
    _channel.setMethodCallHandler(_onCall);
  }

  static const channelName = 'ai.mindsync/notifications';

  /// Called when a notification button is tapped while the app is running: "ack" or "open" or "secure".
  final Future<void> Function(String id, String action)? onAction;
  final MethodChannel _channel;

  Future<dynamic> _onCall(MethodCall call) async {
    if (call.method == 'onNotificationAction') {
      final args = call.arguments is Map ? Map<String, dynamic>.from(call.arguments as Map) : const <String, dynamic>{};
      await onAction?.call('${args['id'] ?? ''}', '${args['action'] ?? 'open'}');
    }
    return null;
  }

  /// False when the user has not allowed notifications (Android 13 and later need a runtime permission).
  Future<bool> hasPermission() async {
    try {
      return (await _channel.invokeMethod<bool>('hasPermission')) ?? true;
    } catch (_) {
      return true;
    }
  }

  @override
  Future<void> show(SecurityNotificationItem item) async {
    try {
      await _channel.invokeMethod<void>('showSecurityNotification', {
        'id': item.id,
        'eventType': item.eventType,
        'severity': item.severity,
        'title': item.title,
        'message': item.message,
        'deviceName': item.deviceName,
        'deviceType': item.deviceType,
        'os': item.osName ?? item.os,
        'location': item.location,
        'timeLabel': '${item.createdAt.toLocal()}'.split('.').first,
      });
    } catch (_) {
      // A notification that cannot be shown must not break the sync.
    }
  }

  /// A "Download complete" style notice on the Tasks & downloads channel.
  Future<void> showTask({required String id, required String title, required String message}) async {
    try {
      await _channel.invokeMethod<void>('showTaskNotification', {'id': id, 'title': title, 'message': message});
    } catch (_) {}
  }

  @override
  Future<void> cancel(String id) async {
    try {
      await _channel.invokeMethod<void>('cancelNotification', {'id': id});
    } catch (_) {}
  }

  @override
  Future<List<String>> takePendingAcks() async {
    try {
      return await _channel.invokeListMethod<String>('consumePendingAcks') ?? const [];
    } catch (_) {
      return const [];
    }
  }
}

/// Android: pieces go to a temp file in the app cache, and the finished file is copied into
/// Downloads/MindSync (`ai.mindsync/files`, implemented in MainActivity.kt). Keeps the screen on while it runs.
class AndroidDownloadSink extends DownloadSink {
  AndroidDownloadSink({MethodChannel? channel}) : _channel = channel ?? const MethodChannel(channelName);

  static const channelName = 'ai.mindsync/files';
  final MethodChannel _channel;

  @override
  Future<String> tempPath() async {
    final path = await _channel.invokeMethod<String>('downloadTempPath');
    if (path == null || path.isEmpty) throw const FileSystemException('Could not make a place for the download.');
    return path;
  }

  @override
  Future<String> save(String name, String tempPath) async {
    final where = await _channel.invokeMethod<String>('saveDownloadFile', {'name': name, 'tempPath': tempPath});
    if (where == null || where.isEmpty) throw const FileSystemException('The download could not be saved.');
    return where;
  }

  @override
  Future<void> discard(String tempPath) async {
    try {
      await _channel.invokeMethod<void>('deleteTemp', {'tempPath': tempPath});
    } catch (_) {}
  }

  @override
  Future<void> keepAwake(bool on) async {
    try {
      await _channel.invokeMethod<void>('keepScreenOn', {'on': on});
    } catch (_) {}
  }
}

/// The sink to save downloads with on this platform: Android's Downloads/MindSync, or the
/// user's Downloads\MindSync folder on a desktop.
DownloadSink defaultDownloadSink() => Platform.isAndroid ? AndroidDownloadSink() : IoDownloadSink();
