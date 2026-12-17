// What the app does with the refusals the real device sends a viewer: the
// captured answers viewer_get_not_allowed (403), viewer_batch_too_large (422)
// and viewer_query_token_refused (401) of
// test/fixtures/lkgo_source_examples.json, fed through the app's own HTTP
// and error mapping (gateway_http.dart, gateway_errors.dart, the driver's
// authorised door, the alarm / history / explanation fetchers) and through
// the screens that show them.
//
// What it pins, in short: a 401 means "sign in again" (the connection is
// dropped, the strip and the explanation screen offer Sign in), a 403 does
// not (the sign-in stays, the screen shows an error and Retry), and a
// refusal that carries a `detail.code` — the 403 of a viewer, the 422 of a
// batch that is too large — shows the device's own message and keeps its
// code (contract REMOTE_CONTROL_CONTRACT.md §19 I5; before it the app said
// "This action needs the Administrator role on the device." for the 403,
// in its own words). A 403 without a `detail.code` still says that, as
// before.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/driver/gateway_driver.dart';
import 'package:plc_dashboard/screens/device_history_screen.dart';
import 'package:plc_dashboard/screens/logic_screen.dart';
import 'package:plc_dashboard/share/gateway_alarms.dart';
import 'package:plc_dashboard/share/gateway_history.dart';
import 'package:plc_dashboard/share/gateway_http.dart';
import 'package:plc_dashboard/share/gateway_logic.dart';
import 'package:plc_dashboard/share/gateway_sync.dart';
import 'package:plc_dashboard/widgets/lkon_device_actions.dart';

import 'support/fake_lkon_device.dart';
import 'support/lkon_device_routes.dart';
import 'support/lkon_rig.dart';

/// The app's own words for a 403 that has no `detail.code`
/// (gateway_http.dart).
const _forbiddenText =
    'This action needs the Administrator role on the device.';

/// The device's words for the captured viewer refusal (code
/// `viewer_not_allowed`), which the app now shows as they are.
const _deviceForbiddenText = 'Viewer access does not include this.';

const _tooLargeText = 'A viewer may request at most 50 items per call.';

/// The reply of a captured refusal, by its example key.
FakeRoute refusal(FakeLkOnDevice dev, String key) =>
    (_) => dev.example(key);

/// The request body the device refused as too large: the example's one
/// item, 51 times ("the real request repeats the one item shown 51 times").
Object? tooLargeBody(FakeLkOnDevice dev) {
  final request =
      (dev.examples['viewer_batch_too_large'] as Map)['request'] as Map;
  final item = ((request['body'] as Map)['items'] as List).single;
  return {'items': List.filled(51, item)};
}

void main() {
  setUp(() => HttpOverrides.global = null);

  group('the HTTP mapping on the captured refusals', () {
    late FakeLkOnDevice dev;
    setUp(() async {
      dev = await FakeLkOnDevice.start();
    });
    tearDown(() => dev.close());

    test('403 viewer_not_allowed: the device\'s message and code, not an auth '
        'error', () async {
      dev.routes['GET /api/status'] = refusal(dev, 'viewer_get_not_allowed');
      await expectLater(
        gatewayRequest(
          'GET',
          dev.host,
          dev.port,
          '/api/status',
          token: dev.validToken,
        ),
        throwsA(
          isA<GatewayException>()
              .having((e) => e.status, 'status', 403)
              .having((e) => e.code, 'code', 'viewer_not_allowed')
              .having((e) => e.message, 'message', _deviceForbiddenText)
              .having(
                (e) => e.detailMap?['code'],
                'the whole detail is kept',
                'viewer_not_allowed',
              )
              .having((e) => needsGatewaySignIn(e), 'needs sign-in', false),
        ),
      );
    });

    test(
      '403 without a detail.code: still the app\'s own Administrator text',
      () async {
        dev.routes['GET /api/status'] = (_) =>
            FakeReply(403, {'detail': 'Forbidden'});
        await expectLater(
          gatewayRequest(
            'GET',
            dev.host,
            dev.port,
            '/api/status',
            token: dev.validToken,
          ),
          throwsA(
            isA<GatewayAuthException>()
                .having((e) => e.status, 'status', 403)
                .having((e) => e.detail, 'the device\'s text', 'Forbidden')
                .having((e) => e.message, 'the app\'s text', _forbiddenText)
                .having((e) => needsGatewaySignIn(e), 'needs sign-in', false),
          ),
        );
      },
    );

    test(
      '422 batch_too_large: the device\'s own message, with its code',
      () async {
        dev.routes['POST /api/data/batch'] = refusal(
          dev,
          'viewer_batch_too_large',
        );
        await expectLater(
          gatewayRequest(
            'POST',
            dev.host,
            dev.port,
            '/api/data/batch',
            token: dev.validToken,
            body: tooLargeBody(dev),
          ),
          throwsA(
            isA<GatewayException>()
                .having((e) => e.status, 'status', 422)
                .having((e) => e.code, 'code', 'batch_too_large')
                .having((e) => e.message, 'message', _tooLargeText),
          ),
        );
      },
    );

    test('401 on a token in the query string: a refused sign-in', () async {
      dev.routes['GET /api/auth/check'] = refusal(
        dev,
        'viewer_query_token_refused',
      );
      await expectLater(
        gatewayRequest(
          'GET',
          dev.host,
          dev.port,
          '/api/auth/check?token=${dev.validToken}',
        ),
        throwsA(
          isA<GatewayAuthException>()
              .having((e) => e.status, 'status', 401)
              .having((e) => e.detail, 'the device\'s text', 'Unauthorized')
              .having((e) => needsGatewaySignIn(e), 'needs sign-in', true),
        ),
      );
    });
  });

  group('through the driver\'s authorised door', () {
    late FakeLkOnDevice dev;
    setUp(() async {
      dev = await FakeLkOnDevice.start();
      installAlarmAndHistoryRoutes(dev);
      installExplainRoutes(dev);
    });
    tearDown(() => dev.close());

    Future<GatewayDriver> connected() async {
      final d = GatewayDriver(
        '127.0.0.1',
        port: dev.port,
        gatewayKey: 'device:${dev.deviceId}',
        sessionLookup: (k) async => viewerSession(dev),
      );
      await d.connect();
      return d;
    }

    test('a 403 on every kind of read leaves the sign-in standing', () async {
      for (final route in [
        'GET /api/alarms/events',
        'GET /api/alarms/summary',
        'POST /api/data/batch',
        'GET /api/diagnose/explain',
      ]) {
        dev.routes[route] = dev.authed(refusal(dev, 'viewer_get_not_allowed'));
      }
      final d = await connected();
      final reads = <String, Future<Object?> Function()>{
        'alarms': () => fetchDeviceAlarms(d.authorizedRequest),
        'summary': () => fetchDeviceAlarmSummary(d.authorizedRequest),
        'history': () =>
            fetchDeviceHistory(d.authorizedRequest, 'Line_Speed', '1h'),
        'explanation': () =>
            explanationThrough(d.authorizedRequest)('', 0, '', 'Line_Speed'),
      };
      for (final MapEntry(key: name, value: read) in reads.entries) {
        await expectLater(
          read(),
          throwsA(
            isA<GatewayException>()
                .having((e) => e.status, '$name: status', 403)
                .having((e) => e.code, '$name: code', 'viewer_not_allowed')
                .having(
                  (e) => e.message,
                  '$name: device text',
                  _deviceForbiddenText,
                )
                .having((e) => needsGatewaySignIn(e), '$name: sign-in', false)
                // What a screen shows for it (deviceErrorText): the device's
                // own words.
                .having(
                  (e) => deviceErrorText(e),
                  '$name: shown',
                  _deviceForbiddenText,
                ),
          ),
        );
        expect(d.isConnected, true, reason: '$name: the connection stays');
      }
      // Never asked for a new sign-in check: the one from connect() stands.
      expect(dev.count('GET', '/api/auth/check'), 1);
    });

    test(
      'a 422 is the device\'s message and does not touch the sign-in',
      () async {
        dev.routes['POST /api/data/batch'] = dev.authed(
          refusal(dev, 'viewer_batch_too_large'),
        );
        final d = await connected();
        await expectLater(
          fetchDeviceHistory(d.authorizedRequest, 'Line_Speed', '1h'),
          throwsA(
            isA<GatewayException>()
                .having((e) => e.status, 'status', 422)
                .having((e) => e.code, 'code', 'batch_too_large')
                .having((e) => deviceErrorText(e), 'shown', _tooLargeText),
          ),
        );
        expect(d.isConnected, true);
        expect(dev.count('GET', '/api/auth/check'), 1);
      },
    );

    test('a 401 drops the connection and asks to sign in again', () async {
      dev.routes['GET /api/alarms/summary'] = refusal(
        dev,
        'viewer_query_token_refused',
      );
      final d = await connected();
      await expectLater(
        fetchDeviceAlarmSummary(d.authorizedRequest),
        throwsA(
          isA<GatewayAuthException>()
              .having((e) => e.status, 'status', 401)
              .having((e) => e.message, 'message', GatewayDriver.expiredMessage)
              .having((e) => e.detail, 'the device\'s text', 'Unauthorized')
              .having((e) => needsGatewaySignIn(e), 'needs sign-in', true)
              .having(
                (e) => deviceErrorText(e),
                'shown',
                GatewayDriver.expiredMessage,
              ),
        ),
      );
      expect(d.isConnected, false);

      // The next request connects again first, reading the sign-in anew.
      await expectLater(
        fetchDeviceAlarmSummary(d.authorizedRequest),
        throwsA(isA<GatewayAuthException>()),
      );
      expect(dev.count('GET', '/api/auth/check'), 2);
    });
  });

  group('on the screens', () {
    Future<void> signInStays(WidgetTester tester, LkOnRig rig) async {
      final stored = await tester.runAsync(
        () => GatewaySessionStore().read('device:${rig.dev.deviceId}'),
      );
      expect(stored?.token, rig.dev.validToken);
    }

    /// A screen with a button that opens "Why is it off?" for Line_Speed
    /// through the driver's authorised door, and taps it.
    Future<void> openWhy(WidgetTester tester, LkOnRig rig) async {
      await tester.pumpWidget(
        rig.screen(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () =>
                    openWhyIsItOff(context, rig.state, rig.plcId, 'Line_Speed'),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await frames(tester);
    }

    testWidgets('History on device: a 422 shows the device\'s own message', (
      tester,
    ) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        configure: (dev) => dev.routes['POST /api/data/batch'] = dev.authed(
          refusal(dev, 'viewer_batch_too_large'),
        ),
      );
      await tester.pumpWidget(
        rig.screen(DeviceHistoryScreen(plcId: rig.plcId, tag: 'Line_Speed')),
      );
      await networkUntilFound(tester, find.text(_tooLargeText));
      // An error the person can retry, not a sign-in problem.
      expect(find.text('Retry'), findsOneWidget);
      expect(find.textContaining('Sign in'), findsNothing);
      expect(rig.state.plcLink[rig.plcId], true);
      await signInStays(tester, rig);

      await rig.close(tester);
    });

    testWidgets('Alarms: a 403 is an error text in the device\'s words; the '
        'source stays signed in', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        configure: (dev) => dev.routes['GET /api/alarms/events'] = dev.authed(
          refusal(dev, 'viewer_get_not_allowed'),
        ),
      );
      await tester.pumpWidget(rig.shell());
      await tester.tap(find.text('Alarms'));
      await tester.pump();
      await networkUntilFound(tester, find.text(_deviceForbiddenText));

      expect(find.text(_forbiddenText), findsNothing);
      // Still signed in: link up, no Sign in action anywhere.
      expect(rig.state.plcLink[rig.plcId], true);
      expect(rig.state.plcsNeedingSignIn, isEmpty);
      expect(rig.state.connectedLkOnSources, isNotEmpty);
      expect(find.text('Sign in'), findsNothing);
      expect(find.text('Sign in to the device'), findsNothing);
      await signInStays(tester, rig);

      await rig.close(tester);
    });

    testWidgets('Why is it off?: a 403 is an error with Retry and keeps the '
        'sign-in', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        configure: (dev) {
          installExplainRoutes(dev);
          dev.routes['GET /api/diagnose/explain'] = dev.authed(
            refusal(dev, 'viewer_get_not_allowed'),
          );
        },
      );
      await openWhy(tester, rig);
      await networkUntilFound(
        tester,
        find.text('Could not load the explanation.'),
      );

      expect(find.text(_deviceForbiddenText), findsOneWidget);
      expect(find.text(_forbiddenText), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Sign in again'), findsNothing);
      await signInStays(tester, rig);
      expect(rig.state.plcLink[rig.plcId], true);

      await tester.pageBack();
      await frames(tester);
      await rig.close(tester);
    });

    testWidgets('Why is it off?: a 401 offers Sign in again and drops the '
        'refused token', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        configure: (dev) {
          installExplainRoutes(dev);
          dev.routes['GET /api/diagnose/explain'] = dev.authed(
            refusal(dev, 'viewer_query_token_refused'),
          );
        },
      );
      await openWhy(tester, rig);
      await networkUntilFound(tester, find.text('Sign in again'));

      expect(find.text('Your sign-in to the device expired.'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      final stored = await tester.runAsync(
        () => GatewaySessionStore().read('device:${rig.dev.deviceId}'),
      );
      expect(stored, isNull, reason: 'the refused token is dropped');
      expect(find.byType(LogicScreen), findsOneWidget);

      await tester.pageBack();
      await frames(tester);
      await rig.close(tester);
    });

    testWidgets('the link: a 401 on every read puts Sign in on the strip', (
      tester,
    ) async {
      final rig = await LkOnRig.open(tester);
      await tester.pumpWidget(rig.shell());
      await tester.pump();
      expect(find.text('Sign in to the device'), findsNothing);

      // The device refuses the token from now on, as captured.
      for (final route in [
        'GET /api/auth/check',
        'POST /api/read',
        'GET /api/alarms/summary',
        'GET /api/alarms/events',
      ]) {
        rig.dev.routes[route] = refusal(rig.dev, 'viewer_query_token_refused');
      }
      await networkUntilFound(tester, find.text('Sign in to the device'));

      expect(find.text('Sign in'), findsOneWidget);
      expect(rig.state.plcsNeedingSignIn, [rig.profile.plcs.single]);
      expect(
        rig.state.plcErrors[rig.plcId],
        contains('expired or was refused'),
      );
      await rig.close(tester);
    });
  });
}
