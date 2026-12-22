import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mindsync/main.dart';
import 'package:mindsync/services/mindsync_api.dart';
import 'package:mindsync/state/mind_sync_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A server for the sign-in screen. A verified email signs in with the password alone; an unverified one
/// is answered with 403 until the emailed code (123456) is sent.
MindSyncApi serverFor({required bool verified}) {
  return MindSyncApi(
    baseUrl: 'https://example.test',
    client: MockClient((request) async {
      if (request.url.path != '/v1/auth/signin') {
        return http.Response('{"detail":"not found"}', 404);
      }
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (verified) return http.Response('{"token":"tok-1"}', 200);
      final code = body['code'] as String? ?? '';
      if (code.isEmpty) return http.Response('{"detail":"this email is not verified yet"}', 403);
      if (code == '123456') return http.Response('{"token":"tok-1"}', 200);
      return http.Response('{"detail":"invalid code"}', 401);
    }),
  );
}

/// Opens the sign-in screen on a phone-sized window and signs in with the given details.
Future<MindSyncStore> signInOnPhone(WidgetTester tester, {required bool verified}) async {
  tester.view.physicalSize = const Size(400, 860);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  SharedPreferences.setMockInitialValues({});

  final store = MindSyncStore(api: serverFor(verified: verified))..authStage = AuthFlowStage.welcome;
  await tester.pumpWidget(MindSyncApp(store: store));
  await tester.pumpAndSettle();
  store.setAuthStage(AuthFlowStage.signIn);
  await tester.pumpAndSettle();

  final fields = find.byType(TextField);
  await tester.enterText(fields.at(0), 'a@example.com');
  await tester.enterText(fields.at(1), 'correct horse battery');
  await tester.tap(find.text('Continue'));
  await tester.pumpAndSettle();
  return store;
}

/// Signs up with a new address on a phone-sized screen, so the sign-up code step is showing.
Future<MindSyncStore> openSignUpCodeStep(WidgetTester tester, MindSyncApi api) async {
  tester.view.physicalSize = const Size(400, 860);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  SharedPreferences.setMockInitialValues({});

  final store = MindSyncStore(api: api)..authStage = AuthFlowStage.welcome;
  await tester.pumpWidget(MindSyncApp(store: store));
  await tester.pumpAndSettle();
  store.setAuthStage(AuthFlowStage.createAccount);
  await tester.pumpAndSettle();

  final fields = find.byType(TextField);
  await tester.enterText(fields.at(0), 'a@example.com');
  await tester.enterText(fields.at(1), 'correct horse battery');
  await tester.enterText(fields.at(2), 'correct horse battery');
  await tester.tap(find.text('Create account'));
  await tester.pumpAndSettle();
  expect(store.authStage, AuthFlowStage.secondStepCode);
  return store;
}

void main() {
  testWidgets('a verified email goes past the password straight to device setup, with no code step', (tester) async {
    final store = await signInOnPhone(tester, verified: true);

    expect(store.sessionToken, 'tok-1');
    expect(store.authStage, AuthFlowStage.setupDevice);
    expect(find.text('Verify your email'), findsNothing);
  });

  testWidgets('an unverified email is asked for its code before it gets in', (tester) async {
    final store = await signInOnPhone(tester, verified: false);

    expect(store.sessionToken, isNull);
    expect(store.authStage, AuthFlowStage.secondStepCode);
    expect(find.text('Verify your email'), findsOneWidget);
    expect(find.textContaining('Lost access'), findsNothing);  // recovery codes are not accepted here
  });

  testWidgets('a password typed on sign-up does not show up on the sign-in form', (tester) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    SharedPreferences.setMockInitialValues({});

    final store = MindSyncStore(api: serverFor(verified: true))..authStage = AuthFlowStage.welcome;
    await tester.pumpWidget(MindSyncApp(store: store));
    await tester.pumpAndSettle();
    store.setAuthStage(AuthFlowStage.createAccount);
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'new@example.com');
    await tester.enterText(fields.at(1), 'secret phrase 123');
    await tester.enterText(fields.at(2), 'secret phrase 123');
    await tester.tap(find.text('Already have an account? Sign in'));
    await tester.pumpAndSettle();

    for (final field in tester.widgetList<TextField>(find.byType(TextField))) {
      expect(field.controller!.text, isNot(contains('secret phrase')));
    }
  });

  testWidgets('the sign-up code step offers sign-in for an address that already has an account', (tester) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    SharedPreferences.setMockInitialValues({});

    // The server answers a sign-up the same way for every address, so no code is sent for an existing account.
    final api = MindSyncApi(
      baseUrl: 'https://example.test',
      client: MockClient((request) async {
        if (request.url.path == '/v1/auth/signup') {
          return http.Response('{"email":"a@example.com","code_sent":true,"expires_in":600,"note":"..."}', 201);
        }
        return http.Response('{"detail":"not found"}', 404);
      }),
    );
    final store = MindSyncStore(api: api)..authStage = AuthFlowStage.welcome;
    await tester.pumpWidget(MindSyncApp(store: store));
    await tester.pumpAndSettle();
    store.setAuthStage(AuthFlowStage.createAccount);
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'a@example.com');
    await tester.enterText(fields.at(1), 'correct horse battery');
    await tester.enterText(fields.at(2), 'correct horse battery');
    await tester.tap(find.text('Create account'));
    await tester.pumpAndSettle();
    expect(store.authStage, AuthFlowStage.secondStepCode);

    await tester.tap(find.text('Already have an account? Sign in'));
    await tester.pumpAndSettle();
    expect(store.authStage, AuthFlowStage.signIn);
    for (final field in tester.widgetList<TextField>(find.byType(TextField))) {
      expect(field.controller!.text, isNot(contains('correct horse')));
    }
  });

  testWidgets('a sign-up code the server answers as ended gets one sign-in popup, then the sign-in form', (tester) async {
    final api = MindSyncApi(
      baseUrl: 'https://example.test',
      client: MockClient((request) async {
        if (request.url.path == '/v1/auth/signup') {
          return http.Response('{"email":"a@example.com","code_sent":true,"expires_in":600,"note":"..."}', 201);
        }
        return http.Response('{"detail":"no sign-up is waiting for this email"}', 404);
      }),
    );
    final store = await openSignUpCodeStep(tester, api);

    await tester.enterText(find.byType(TextField).first, '123456');
    await tester.pump();
    await tester.tap(find.text('Verify'));
    await tester.pumpAndSettle();

    expect(find.text('Sign in instead'), findsOneWidget);
    expect(find.text('If you already have an account, sign in with your password.'), findsOneWidget);
    expect(find.text('Start again'), findsNothing);
    expect(store.authStage, AuthFlowStage.secondStepCode);

    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(store.authStage, AuthFlowStage.signIn);
  });

  testWidgets('a sign-up code with no usable answer keeps the typed code and says the account may have been created', (tester) async {
    final api = MindSyncApi(
      baseUrl: 'https://example.test',
      client: MockClient((request) async {
        if (request.url.path == '/v1/auth/signup') {
          return http.Response('{"email":"a@example.com","code_sent":true,"expires_in":600,"note":"..."}', 201);
        }
        throw http.ClientException('connection reset');
      }),
    );
    await openSignUpCodeStep(tester, api);

    await tester.enterText(find.byType(TextField).first, '123456');
    await tester.pump();
    await tester.tap(find.text('Verify'));
    await tester.pumpAndSettle();

    expect(find.text('Connection problem'), findsOneWidget);
    expect(find.textContaining('If your account was created, sign in with your password'), findsOneWidget);
    expect(find.text('Sign in instead'), findsNothing);
    expect(find.textContaining('If you already have an account'), findsNothing);
    final values = [for (final f in tester.widgetList<TextField>(find.byType(TextField))) f.controller!.text];
    expect(values, ['1', '2', '3', '4', '5', '6']);
  });

  testWidgets('a sign-up code the server refuses says to sign in instead if the account exists', (tester) async {
    final api = MindSyncApi(
      baseUrl: 'https://example.test',
      client: MockClient((request) async {
        if (request.url.path == '/v1/auth/signup') {
          return http.Response('{"email":"a@example.com","code_sent":true,"expires_in":600,"note":"..."}', 201);
        }
        return http.Response('{"detail":"invalid email, password or code"}', 401);
      }),
    );
    final store = await openSignUpCodeStep(tester, api);

    await tester.enterText(find.byType(TextField).first, '123456');
    await tester.pump();
    await tester.tap(find.text('Verify'));
    await tester.pumpAndSettle();

    expect(find.text('Code not accepted'), findsOneWidget);
    expect(
      find.text('invalid email, password or code\n\nIf you already have an account, sign in instead.'),
      findsOneWidget,
    );
    expect(store.authStage, AuthFlowStage.secondStepCode);
  });

  testWidgets('a refused resend on the sign-up code step gets the same sign-in line', (tester) async {
    final api = MindSyncApi(
      baseUrl: 'https://example.test',
      client: MockClient((request) async {
        if (request.url.path == '/v1/auth/signup') {
          return http.Response('{"email":"a@example.com","code_sent":true,"expires_in":600,"note":"..."}', 201);
        }
        return http.Response('{"detail":"invalid email or password"}', 401);
      }),
    );
    await openSignUpCodeStep(tester, api);

    await tester.tap(find.text('Resend code'));
    await tester.pumpAndSettle();

    expect(find.text('Could not send the code'), findsOneWidget);
    expect(
      find.text('invalid email or password\n\nIf you already have an account, sign in instead.'),
      findsOneWidget,
    );
  });

  testWidgets('the recovery-code step asks for the codes to be kept before it goes on', (tester) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    SharedPreferences.setMockInitialValues({});

    final store = MindSyncStore(api: serverFor(verified: true))
      ..authStage = AuthFlowStage.welcome
      ..recoveryCode = 'AAAA-BBBB-CCCC';
    await tester.pumpWidget(MindSyncApp(store: store));
    await tester.pumpAndSettle();
    store.setAuthStage(AuthFlowStage.recoveryCode);
    await tester.pumpAndSettle();

    expect(find.text('Save your recovery codes'), findsOneWidget);
    expect(find.text('Copy codes'), findsOneWidget);
    expect(find.text('I saved my recovery codes somewhere safe'), findsOneWidget);

    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();

    expect(find.text('Save your recovery codes first'), findsOneWidget);
    expect(
      find.text('Tick the box once you have stored all of them. You will not see these codes again.'),
      findsOneWidget,
    );
    expect(store.authStage, AuthFlowStage.recoveryCode);
  });

  testWidgets('the reset code step can ask for a new code and stays on the step', (tester) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    SharedPreferences.setMockInitialValues({});

    final requested = <String>[];
    final api = MindSyncApi(
      baseUrl: 'https://example.test',
      client: MockClient((request) async {
        requested.add(request.url.path);
        return http.Response('{"sent":true,"expires_in":600}', 200);
      }),
    );
    final store = MindSyncStore(api: api)..authStage = AuthFlowStage.welcome;
    await tester.pumpWidget(MindSyncApp(store: store));
    await tester.pumpAndSettle();
    store.setAuthStage(AuthFlowStage.passwordResetRequest);
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'a@example.com');
    await tester.tap(find.text('Send code'));
    await tester.pumpAndSettle();
    expect(store.authStage, AuthFlowStage.passwordResetCode);

    await tester.ensureVisible(find.text('Resend code'));
    await tester.tap(find.text('Resend code'));
    await tester.pumpAndSettle();

    expect(requested, ['/v1/auth/password/forgot', '/v1/auth/password/forgot']);
    expect(store.authStage, AuthFlowStage.passwordResetCode);
    expect(
      find.text('If this address has an account, a new code is emailed to it. Codes are spaced a minute apart.'),
      findsOneWidget,
    );
  });

  group('forgetting a password', () {
  test('a password kept for a code is not sent once the code step is left', () async {
    SharedPreferences.setMockInitialValues({});
    final sent = <Map<String, dynamic>>[];
    final api = MindSyncApi(
      baseUrl: 'https://example.test',
      client: MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        sent.add(body);
        // The first request gets the code step; later requests with a code are refused.
        if ((body['code'] as String? ?? '').isEmpty) {
          return http.Response('{"detail":"this email is not verified yet"}', 403);
        }
        return http.Response('{"detail":"invalid code"}', 401);
      }),
    );
    final store = MindSyncStore(api: api);
    await store.beginSignIn(email: 'a@example.com', password: 'correct horse battery');
    expect(sent.last['password'], 'correct horse battery');

    store.dropPendingPassword();
    await store.verifyCode('123456');
    expect(sent.last['password'], '');
  });
  });
}
