import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/services/chunked_download.dart';
import 'package:mindsync/services/native_bridge.dart';
import 'package:mindsync/services/notification_inbox.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  final alert = SecurityNotificationItem(
    id: 'sec-1',
    eventType: 'new_device_login',
    severity: 'critical',
    title: 'New Device Login',
    message: 'New sign-in',
    deviceType: 'Windows',
    platform: 'windows',
    deviceName: 'HOME-PC',
    osName: 'Windows 11',
    location: 'Bengaluru',
    createdAt: DateTime.utc(2026, 12, 1, 9, 30),
  );

  const notifications = MethodChannel(NativeNotifier.channelName);
  const files = MethodChannel(AndroidDownloadSink.channelName);

  final calls = <MethodCall>[];

  void answer(MethodChannel channel, Future<dynamic> Function(MethodCall call) handler) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return handler(call);
    });
  }

  setUp(calls.clear);

  tearDown(() {
    messenger.setMockMethodCallHandler(notifications, null);
    messenger.setMockMethodCallHandler(files, null);
  });

  group('NativeNotifier', () {
    test('a security alert is shown with its details and a readable time', () async {
      answer(notifications, (_) async => null);
      await NativeNotifier().show(alert);

      expect(calls.single.method, 'showSecurityNotification');
      final args = calls.single.arguments as Map;
      expect(args['id'], 'sec-1');
      expect(args['eventType'], 'new_device_login');
      expect(args['severity'], 'critical');
      expect(args['title'], 'New Device Login');
      expect(args['message'], 'New sign-in');
      expect(args['deviceName'], 'HOME-PC');
      expect(args['deviceType'], 'Windows');
      expect(args['os'], 'Windows 11');
      expect(args['location'], 'Bengaluru');
      expect(args['timeLabel'], '${alert.createdAt.toLocal()}'.split('.').first);
    });

    test('an alert that cannot be shown does not throw', () async {
      // No native side is registered in tests, so the call fails. The sync must carry on.
      await NativeNotifier().show(alert);
      await NativeNotifier().cancel('sec-1');
      await NativeNotifier().showTask(id: 't1', title: 'Done', message: 'a.pdf saved');
    });

    test('cancelling an alert names its id', () async {
      answer(notifications, (_) async => null);
      await NativeNotifier().cancel('sec-1');

      expect(calls.single.method, 'cancelNotification');
      expect(calls.single.arguments, {'id': 'sec-1'});
    });

    test('a finished download can be announced on the tasks channel', () async {
      answer(notifications, (_) async => null);
      await NativeNotifier().showTask(id: 't1', title: 'Download complete', message: 'a.pdf saved');

      expect(calls.single.method, 'showTaskNotification');
      expect(calls.single.arguments, {'id': 't1', 'title': 'Download complete', 'message': 'a.pdf saved'});
    });

    test('the "That was me" taps made while the app was closed are taken once', () async {
      answer(notifications, (_) async => ['sec-1', 'sec-2']);
      final notifier = NativeNotifier();

      expect(await notifier.takePendingAcks(), ['sec-1', 'sec-2']);
      expect(calls.single.method, 'consumePendingAcks');
    });

    test('with no native side there are no pending acks', () async {
      expect(await NativeNotifier().takePendingAcks(), isEmpty);
    });

    test('notification permission is reported, and assumed granted where the check is missing', () async {
      answer(notifications, (_) async => false);
      expect(await NativeNotifier().hasPermission(), isFalse);

      messenger.setMockMethodCallHandler(notifications, null);
      expect(await NativeNotifier().hasPermission(), isTrue);
    });

    test('a button tapped in the open app reaches onAction with its id and action', () async {
      final got = <(String, String)>[];
      NativeNotifier(onAction: (id, action) async => got.add((id, action)));

      await messenger.handlePlatformMessage(
        NativeNotifier.channelName,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onNotificationAction', {'id': 'sec-1', 'action': 'ack'}),
        ),
        (_) {},
      );

      expect(got, [('sec-1', 'ack')]);
    });

    test('a tap without an action is an open', () async {
      final got = <(String, String)>[];
      NativeNotifier(onAction: (id, action) async => got.add((id, action)));

      await messenger.handlePlatformMessage(
        NativeNotifier.channelName,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onNotificationAction', {'id': 'sec-2'}),
        ),
        (_) {},
      );

      expect(got, [('sec-2', 'open')]);
    });
  });

  group('AndroidDownloadSink', () {
    test('a temp file is made by the native side', () async {
      answer(files, (_) async => r'/cache/mindsync-1.part');
      final sink = AndroidDownloadSink(channel: files);

      expect(await sink.tempPath(), r'/cache/mindsync-1.part');
      expect(calls.single.method, 'downloadTempPath');
    });

    test('a missing temp file is an error with a reason', () async {
      answer(files, (_) async => null);
      await expectLater(
        AndroidDownloadSink(channel: files).tempPath(),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('a finished download is saved to Downloads/MindSync and the saved place is returned', () async {
      answer(files, (_) async => 'Download/MindSync/a.pdf');
      final where = await AndroidDownloadSink(channel: files).save('a.pdf', r'/cache/mindsync-1.part');

      expect(where, 'Download/MindSync/a.pdf');
      expect(calls.single.method, 'saveDownloadFile');
      expect(calls.single.arguments, {'name': 'a.pdf', 'tempPath': r'/cache/mindsync-1.part'});
    });

    test('a save the native side does not confirm is an error', () async {
      answer(files, (_) async => '');
      await expectLater(
        AndroidDownloadSink(channel: files).save('a.pdf', r'/cache/x.part'),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('a discarded temp file is deleted by the native side and a failure is ignored', () async {
      answer(files, (_) async => null);
      await AndroidDownloadSink(channel: files).discard(r'/cache/x.part');
      expect(calls.single.method, 'deleteTemp');
      expect(calls.single.arguments, {'tempPath': r'/cache/x.part'});

      messenger.setMockMethodCallHandler(files, null);
      await AndroidDownloadSink(channel: files).discard(r'/cache/x.part');
    });

    test('the screen is kept on while a download runs', () async {
      answer(files, (_) async => null);
      final sink = AndroidDownloadSink(channel: files);
      await sink.keepAwake(true);
      await sink.keepAwake(false);

      expect(calls.map((c) => c.method), ['keepScreenOn', 'keepScreenOn']);
      expect(calls.map((c) => c.arguments), [
        {'on': true},
        {'on': false},
      ]);
    });
  });

  test('the sink for this platform is the Android one on Android and a folder sink elsewhere', () {
    expect(
      defaultDownloadSink(),
      Platform.isAndroid ? isA<AndroidDownloadSink>() : isA<IoDownloadSink>(),
    );
  });
}
