import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mindsync/main.dart';
import 'package:mindsync/screens/main_shell.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:mindsync/state/mind_sync_store.dart';
import 'package:mindsync/widgets/flow_popup.dart';
import 'package:mindsync/widgets/mindsync_widgets.dart';

void main() {
  testWidgets('a popup button still responds after a live device push', (tester) async {
    final store = MindSyncStore(
      api: MindSyncApi(client: MockClient((_) async => http.Response('{}', 200))),
    );
    await tester.pumpWidget(MindSyncApp(store: store));
    await tester.pump();

    var taps = 0;
    openFlow<void>(
      tester.element(find.byType(MainShell)),
      (_) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () => taps++,
            child: const Text('Go'),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.text('Go'));
    await tester.pump();
    expect(taps, 1, reason: 'button should respond before any push');

    // The server pushes the device list while the popup is open.
    store.applyDeviceSnapshot([
      {'device_id': 'dev-1', 'name': 'Work PC', 'platform': 'windows', 'roles': ['controller', 'target'], 'status': 'active', 'online': true},
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('Go'));
    await tester.pump();
    expect(taps, 2, reason: 'button should still respond after a push');
  });

  testWidgets('the back button of a popup closes the popup', (tester) async {
    final store = MindSyncStore(
      api: MindSyncApi(client: MockClient((_) async => http.Response('{}', 200))),
    );
    await tester.pumpWidget(MindSyncApp(store: store));
    await tester.pump();

    openFlow<void>(
      tester.element(find.byType(MainShell)),
      (_) => const Scaffold(
        body: Column(
          children: [
            BackHeader(backLabel: 'Devices', title: 'Popup title'),
            Text('popup body'),
          ],
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('popup body'), findsOneWidget);

    await tester.tap(find.text('Devices'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('popup body'), findsNothing, reason: 'back should close the popup');
  });
}
