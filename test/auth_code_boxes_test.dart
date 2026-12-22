import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mindsync/main.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:mindsync/state/mind_sync_store.dart';

/// Shows the code step with its six boxes, on a phone-sized screen.
Future<void> pumpCodeStep(WidgetTester tester) async {
  tester.view.physicalSize = const Size(400, 860);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);

  final store = MindSyncStore(
    api: MindSyncApi(client: MockClient((_) async => http.Response('{}', 200))),
  )..authStage = AuthFlowStage.welcome;
  await tester.pumpWidget(MindSyncApp(store: store));
  await tester.pumpAndSettle();
  store.setAuthStage(AuthFlowStage.secondStepCode);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a pasted six-digit code fills all six boxes', (tester) async {
    await pumpCodeStep(tester);
    final boxes = find.byType(TextField);
    expect(boxes, findsNWidgets(6));

    await tester.enterText(boxes.first, '123456');
    await tester.pump();

    final values = [for (final f in tester.widgetList<TextField>(boxes)) f.controller!.text];
    expect(values, ['1', '2', '3', '4', '5', '6']);
  });

  testWidgets('typing a digit moves to the next box', (tester) async {
    await pumpCodeStep(tester);
    final boxes = find.byType(TextField);

    await tester.enterText(boxes.at(0), '4');
    await tester.pump();

    expect(tester.widget<TextField>(boxes.at(0)).controller!.text, '4');
    expect(tester.widget<TextField>(boxes.at(1)).focusNode!.hasFocus, isTrue);
  });

  testWidgets('Backspace in an empty box moves back to the box before it', (tester) async {
    await pumpCodeStep(tester);
    final boxes = find.byType(TextField);

    await tester.enterText(boxes.at(0), '4'); // focus is now on the empty second box
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();

    expect(tester.widget<TextField>(boxes.at(0)).focusNode!.hasFocus, isTrue);
  });
}
