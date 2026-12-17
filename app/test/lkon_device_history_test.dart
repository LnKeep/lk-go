// History on device: the typed mapping of POST /api/data/batch (including
// [] and {"error"}), the request the app sends, and the screen's states —
// loading, chart, empty, the device's own error text, network error with
// Retry — plus the Pro rule (the same locked view as the History tab).
// The device is the fake one; the fixture is history_batch of
// test/fixtures/lkgo_source_examples.json.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/driver/gateway_driver.dart';
import 'package:plc_dashboard/screens/device_history_screen.dart';
import 'package:plc_dashboard/share/gateway_alarms.dart' show deviceErrorText;
import 'package:plc_dashboard/share/gateway_history.dart';
import 'package:plc_dashboard/share/gateway_sync.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/widgets/adaptive.dart' show AdaptiveSpinner;
import 'package:plc_dashboard/widgets/tiles.dart' show Sparkline;

import 'support/fake_lkon_device.dart';
import 'support/lkon_device_routes.dart';
import 'support/lkon_rig.dart';

void main() {
  setUp(() => HttpOverrides.global = null);

  group('mapping', () {
    final examples = loadLkgoExamples();
    final results =
        ((examples['history_batch'] as Map)['body'] as Map)['results'] as List;

    test('a list of points: oldest first, UTC', () {
      final h = DeviceHistory.fromJson(results[0]);
      expect(h.error, isNull);
      expect(h.points.map((p) => p.value), [1, 0, 1, 1]);
      expect(h.points.first.time, DateTime.utc(2026, 10, 4, 6, 37, 34, 16, 24));
      expect(h.points.every((p) => p.time.isUtc), true);
    });

    test('[] is no history, not an error', () {
      final h = DeviceHistory.fromJson(results[1]);
      expect(h.points, isEmpty);
      expect(h.error, isNull);
    });

    test('{"error"} keeps the device\'s text', () {
      final h = DeviceHistory.fromJson(results[2]);
      expect(h.error, 'unknown type: nonsense');
      expect(h.points, isEmpty);
      // An error without text still says something.
      expect(DeviceHistory.fromJson({'error': ''}).error, isNotEmpty);
    });

    test('tolerant: bad points are skipped, order is repaired', () {
      final h = DeviceHistory.fromJson([
        {'time': '2026-10-04T06:00:02+00:00', 'value': 2.5},
        'junk',
        {'time': 'never', 'value': 1},
        {'time': '2026-10-04T06:00:01+00:00', 'value': true},
        {'time': '2026-10-04T06:00:03+00:00', 'value': null},
        {'time': '2026-10-04T06:00:04+00:00', 'value': 'text'},
        {'time': '2026-10-04T06:00:00+00:00', 'value': 7, 'extra': 1},
      ]);
      expect(h.points.map((p) => p.value), [7, 1, 2.5]);
    });

    test('neither list nor error is a FormatException', () {
      expect(() => DeviceHistory.fromJson({}), throwsFormatException);
      expect(() => DeviceHistory.fromJson('x'), throwsFormatException);
    });

    test('the request is the contract\'s history item', () {
      expect(deviceHistoryBody('Line_Speed', '1h'), {
        'items': [
          {
            'tag': 'Line_Speed',
            'type': 'history',
            'range': '1h',
            'max_points': 200,
          },
        ],
      });
      expect(deviceHistoryRanges, ['15m', '1h', '8h', '24h', '7d', '30d']);
      expect(deviceHistoryDefaultRange, '1h');
    });
  });

  group('through the driver', () {
    late FakeLkOnDevice dev;
    setUp(() async {
      dev = await FakeLkOnDevice.start();
      installAlarmAndHistoryRoutes(dev);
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

    test('posts the item with the viewer token and reads the first', () async {
      final d = await connected();
      final h = await fetchDeviceHistory(
        d.authorizedRequest,
        'Gate_Extended',
        '15m',
      );
      expect(h.points.length, 4);
      final sent = dev.requests.singleWhere((r) => r.path == '/api/data/batch');
      expect(sent.method, 'POST');
      expect(sent.token, dev.validToken);
      expect(sent.body, deviceHistoryBody('Gate_Extended', '15m'));
    });

    test('an answer without results is unreadable, not a crash', () async {
      dev.routes['POST /api/data/batch'] = dev.authed(
        (_) => FakeReply(200, {'results': []}),
      );
      final d = await connected();
      await expectLater(
        fetchDeviceHistory(d.authorizedRequest, 'x', '1h'),
        throwsA(
          isA<GatewayException>().having(
            (e) => deviceErrorText(e),
            'text',
            'The device sent a reply the app cannot read.',
          ),
        ),
      );
    });
  });

  group('screen', () {
    Future<LkOnRig> openScreen(
      WidgetTester tester, {
      bool pro = true,
      void Function(FakeLkOnDevice dev)? configure,
      TrackedLkOnDriver Function(FakeLkOnDevice dev)? driver,
    }) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        pro: pro,
        configure: configure,
        driver: driver,
      );
      await tester.pumpWidget(
        rig.screen(
          DeviceHistoryScreen(
            plcId: rig.plcId,
            tag: 'Line_Speed',
            label: 'Line Speed',
          ),
        ),
      );
      return rig;
    }

    FakeReply points([List<double> values = const [1, 2, 3, 2, 5]]) =>
        historyReply([
          [
            for (var i = 0; i < values.length; i++)
              {
                'time':
                    '2026-10-04T06:${(10 + i).toString().padLeft(2, '0')}:00'
                    '+00:00',
                'value': values[i],
              },
          ],
        ]);

    bool selected(WidgetTester tester, String range) => tester
        .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, range))
        .selected;

    testWidgets('a chart of the device history, 1h to begin with', (
      tester,
    ) async {
      final rig = await openScreen(
        tester,
        configure: (dev) =>
            dev.routes['POST /api/data/batch'] = dev.authed((_) => points()),
      );
      await networkUntil(
        tester,
        () => find.byType(Sparkline).evaluate().isNotEmpty,
        reason: 'the chart',
      );

      expect(find.text('History on device'), findsOneWidget);
      expect(find.text('Line Speed · Line_Speed'), findsOneWidget);
      for (final range in ['15m', '1h', '8h', '24h', '7d', '30d']) {
        expect(find.widgetWithText(ChoiceChip, range), findsOneWidget);
      }
      expect(selected(tester, '1h'), true);
      expect(selected(tester, '24h'), false);
      expect(find.text('max 5'), findsOneWidget);
      expect(find.text('min 1'), findsOneWidget);
      expect(find.text('last 5'), findsOneWidget);
      expect(
        find.text('5 points, recorded by the LineKeeper device (Main PLC).'),
        findsOneWidget,
      );
      final sent = rig.dev.requests.where((r) => r.path == '/api/data/batch');
      expect(sent.length, 1);
      expect(sent.single.body, deviceHistoryBody('Line_Speed', '1h'));

      await rig.close(tester);
    });

    testWidgets('another range asks the device for that range', (tester) async {
      final rig = await openScreen(
        tester,
        configure: (dev) =>
            dev.routes['POST /api/data/batch'] = dev.authed((_) => points()),
      );
      await networkUntil(
        tester,
        () => find.byType(Sparkline).evaluate().isNotEmpty,
        reason: 'the chart',
      );

      await tester.tap(find.widgetWithText(ChoiceChip, '24h'));
      await tester.pump();
      await networkUntil(
        tester,
        () => rig.dev.count('POST', '/api/data/batch') == 2,
        reason: 'the second request',
      );
      await networkUntil(
        tester,
        () => find.byType(Sparkline).evaluate().isNotEmpty,
        reason: 'the chart again',
      );
      expect(selected(tester, '24h'), true);
      expect(selected(tester, '1h'), false);
      expect(
        rig.dev.requests.where((r) => r.path == '/api/data/batch').last.body,
        deviceHistoryBody('Line_Speed', '24h'),
      );

      await rig.close(tester);
    });

    testWidgets('loading shows a spinner until the device answers', (
      tester,
    ) async {
      late TrackedLkOnDriver held;
      final rig = await openScreen(
        tester,
        configure: (dev) =>
            dev.routes['POST /api/data/batch'] = dev.authed((_) => points()),
        driver: (dev) => held = TrackedLkOnDriver.holding(
          dev,
          holdPrefix: '/api/data/batch',
        ),
      );
      await networkUntil(
        tester,
        () => held.gates.length == 1,
        reason: 'the request to be out',
      );
      expect(find.byType(AdaptiveSpinner), findsOneWidget);
      expect(find.byType(Sparkline), findsNothing);

      held.gates.single.complete();
      await networkUntil(
        tester,
        () => find.byType(Sparkline).evaluate().isNotEmpty,
        reason: 'the chart',
      );
      expect(find.byType(AdaptiveSpinner), findsNothing);
      await rig.close(tester);
    });

    testWidgets('[] says there is no history for this tag in this range', (
      tester,
    ) async {
      final rig = await openScreen(
        tester,
        configure: (dev) => dev.routes['POST /api/data/batch'] = dev.authed(
          (_) => historyReply([[]]),
        ),
      );
      await networkUntil(
        tester,
        () => find
            .text('No history on the device for this tag in this range.')
            .evaluate()
            .isNotEmpty,
        reason: 'the empty state',
      );
      expect(find.byType(Sparkline), findsNothing);
      expect(find.text('Retry'), findsNothing);
      await rig.close(tester);
    });

    testWidgets('{"error"} shows the device\'s text', (tester) async {
      final rig = await openScreen(
        tester,
        configure: (dev) => dev.routes['POST /api/data/batch'] = dev.authed(
          (_) => historyReply([
            {'error': 'unknown tag: Line_Speed'},
          ]),
        ),
      );
      await networkUntil(
        tester,
        () => find.text('unknown tag: Line_Speed').evaluate().isNotEmpty,
        reason: 'the device error',
      );
      expect(find.byType(Sparkline), findsNothing);
      await rig.close(tester);
    });

    testWidgets('a network error offers Retry, and Retry reads again', (
      tester,
    ) async {
      final rig = await openScreen(
        tester,
        configure: (dev) => dev.routes['POST /api/data/batch'] = dev.authed(
          (_) => FakeReply(500, {'detail': 'Database is locked'}),
        ),
      );
      await networkUntil(
        tester,
        () => find.text('Database is locked').evaluate().isNotEmpty,
        reason: 'the failure',
      );
      expect(find.text('Retry'), findsOneWidget);
      expect(find.byType(Sparkline), findsNothing);

      rig.dev.routes['POST /api/data/batch'] = rig.dev.authed((_) => points());
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await networkUntil(
        tester,
        () => find.byType(Sparkline).evaluate().isNotEmpty,
        reason: 'the chart after Retry',
      );
      expect(find.text('Retry'), findsNothing);
      await rig.close(tester);
    });

    testWidgets('an unreachable device is a network error too', (tester) async {
      final rig = await openScreen(
        tester,
        configure: (dev) =>
            dev.routes['POST /api/data/batch'] = dev.authed((_) => points()),
      );
      await networkUntil(
        tester,
        () => find.byType(Sparkline).evaluate().isNotEmpty,
        reason: 'the chart',
      );
      await tester.runAsync(rig.dev.close);

      await tester.tap(find.widgetWithText(ChoiceChip, '7d'));
      await tester.pump();
      await networkUntil(
        tester,
        () => find.text('Cannot reach the device.').evaluate().isNotEmpty,
        reason: 'the network error',
      );
      expect(find.text('Retry'), findsOneWidget);
      await rig.close(tester);
    });

    testWidgets('without Pro: the locked view of the History tab, no request', (
      tester,
    ) async {
      final rig = await openScreen(tester, pro: false);
      expect(rig.state.historyRequiresPro, true);
      await network(tester, 600);

      expect(find.text('Machine history is part of Pro'), findsOneWidget);
      expect(find.text('Unlock Pro'), findsOneWidget);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.byType(Sparkline), findsNothing);
      expect(rig.dev.count('POST', '/api/data/batch'), 0);
      await rig.close(tester);
    });

    testWidgets('with Pro there is no lock', (tester) async {
      final rig = await openScreen(tester);
      expect(rig.state.historyRequiresPro, false);
      await networkUntil(
        tester,
        () => rig.dev.count('POST', '/api/data/batch') == 1,
        reason: 'the request',
      );
      expect(find.text('Machine history is part of Pro'), findsNothing);
      await rig.close(tester);
    });
  });

  testWidgets('Sparkline draws by time and with equal timestamps', (
    tester,
  ) async {
    final t = DateTime.utc(2026, 10, 4, 6);
    for (final points in [
      [
        TrendPoint(t, 1),
        TrendPoint(t.add(const Duration(minutes: 1)), 4),
        TrendPoint(t.add(const Duration(minutes: 30)), 2),
      ],
      [TrendPoint(t, 1), TrendPoint(t, 3)], // no time span: even spacing
      [TrendPoint(t, 1)], // one point: nothing to draw
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 300,
            height: 100,
            child: Sparkline(points: points, byTime: true),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    }
  });
}
