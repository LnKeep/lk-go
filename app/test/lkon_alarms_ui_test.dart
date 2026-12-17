// The device's alarms in the app: the "On the device" section of the
// Alarms screen (active, then cleared), its refresh rules, a tap into
// "Why is it off?", and the alarm banner counting the device's alarms.
// The device is the fake one, answering from
// test/fixtures/lkgo_source_examples.json (alarm_events_latest,
// alarm_summary). Direct-PLC equipment must show none of it.
import 'dart:io';

import 'package:eip_client/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/screens/alarms_screen.dart';
import 'package:plc_dashboard/screens/logic_screen.dart';
import 'package:plc_dashboard/share/gateway_sync.dart' show GatewaySessionStore;
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/widgets/gateway_flows.dart'
    show GatewaySignInSheet;
import 'package:plc_dashboard/widgets/device_alarms_section.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'support/fake_lkon_device.dart';
import 'support/lkon_rig.dart';

void main() {
  setUp(() {
    // flutter_test swaps in an HttpClient that answers 400 to everything;
    // these tests talk to a real (local) fake device.
    HttpOverrides.global = null;
  });

  /// Selects the Alarms tab.
  Future<void> openAlarmsTab(WidgetTester tester) async {
    await tester.tap(find.text('Alarms'));
    await tester.pump();
  }

  double top(WidgetTester tester, Finder f) => tester.getTopLeft(f).dy;

  group('"On the device" section', () {
    testWidgets('active ones first, then the cleared ones, from the device', (
      tester,
    ) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(tester);
      await tester.pumpWidget(rig.shell());
      await openAlarmsTab(tester);
      await networkUntil(
        tester,
        () => find.text('Drive fault').evaluate().isNotEmpty,
        reason: 'the device alarms',
      );

      expect(find.text('On the device'), findsOneWidget);
      // alarm_events_latest: event 2 is active, event 1 was cleared.
      final active = find.text('Line speed low');
      final cleared = find.text('Drive fault');
      final divider = find.text('Cleared recently');
      expect(active, findsOneWidget);
      expect(cleared, findsOneWidget);
      expect(top(tester, active), lessThan(top(tester, divider)));
      expect(top(tester, divider), lessThan(top(tester, cleared)));

      // The device alarms lead; the app's own ACTIVE list stays below.
      expect(
        top(tester, find.text('On the device')),
        lessThan(top(tester, find.text('ACTIVE'))),
      );

      // The tag it watches, and since when, in the phone's local time.
      final on = DateTime.utc(2026, 10, 4, 6, 37, 6, 536, 814);
      expect(
        find.text('Line_Speed · since ${deviceTimeText(on)}'),
        findsOneWidget,
      );
      final off = DateTime.utc(2026, 10, 4, 6, 33, 36, 536, 814);
      final onOld = DateTime.utc(2026, 10, 4, 6, 32, 36, 536, 814);
      expect(
        find.text(
          'Drive faulted · Drive_Fault · '
          'on ${deviceTimeText(onOld)} · off ${deviceTimeText(off)}',
        ),
        findsOneWidget,
      );
      // Local, not UTC: the clock face is the local one.
      final local = on.toLocal();
      String two(int v) => v.toString().padLeft(2, '0');
      expect(
        deviceTimeText(on),
        endsWith('${two(local.hour)}:${two(local.minute)}:06'),
      );

      await rig.close(tester);
    });

    testWidgets('no alarms on the device says so', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        configure: (dev) => dev.routes['GET /api/alarms/events'] = dev.authed(
          (_) => FakeReply(200, {'events': [], 'next': 0}),
        ),
      );
      await tester.pumpWidget(rig.shell());
      await openAlarmsTab(tester);
      await networkUntil(
        tester,
        () => find.text('No active alarms on the device').evaluate().isNotEmpty,
        reason: 'the empty device list',
      );
      expect(find.text('Cleared recently'), findsNothing);
      await rig.close(tester);
    });

    testWidgets('a device that fails shows its text, not a crash', (
      tester,
    ) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        configure: (dev) => dev.routes['GET /api/alarms/events'] = dev.authed(
          (_) => FakeReply(500, {'detail': 'Database is locked'}),
        ),
      );
      await tester.pumpWidget(rig.shell());
      await openAlarmsTab(tester);
      await networkUntil(
        tester,
        () => find.text('Database is locked').evaluate().isNotEmpty,
        reason: 'the device error',
      );
      expect(find.text('On the device'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await rig.close(tester);
    });

    testWidgets('reads when opened, then every 10 s, only while visible', (
      tester,
    ) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(tester);
      int reads() => rig.dev.count('GET', '/api/alarms/events');
      await tester.pumpWidget(rig.shell());

      // The Dashboard tab is in front: the section is mounted but hidden.
      await network(tester, 300);
      await advance(tester, 25);
      expect(reads(), 0, reason: 'a hidden tab asks nothing');

      await openAlarmsTab(tester);
      await networkUntil(tester, () => reads() == 1, reason: 'the first read');
      await network(tester, 300);
      expect(reads(), 1);

      await advance(tester, 10);
      await networkUntil(tester, () => reads() == 2, reason: 'the 10 s read');
      await advance(tester, 10);
      await networkUntil(tester, () => reads() == 3, reason: 'the next read');

      // Leaving the tab stops it.
      await tester.tap(find.text('Dashboard'));
      await tester.pump();
      await advance(tester, 30);
      expect(reads(), 3);

      // Coming back reads at once.
      await openAlarmsTab(tester);
      await networkUntil(
        tester,
        () => reads() == 4,
        reason: 'the read on return',
      );
      await rig.close(tester);
    });

    testWidgets('never more than one request in flight', (tester) async {
      tallScreen(tester);
      late TrackedLkOnDriver held;
      final rig = await LkOnRig.open(
        tester,
        driver: (dev) => held = TrackedLkOnDriver.holding(
          dev,
          holdPrefix: '/api/alarms/events',
        ),
      );
      await tester.pumpWidget(rig.shell());
      await openAlarmsTab(tester);
      await networkUntil(
        tester,
        () => held.gates.length == 1,
        reason: 'the first request',
      );

      // Three ticks of the 10 s timer while the first request is out.
      await advance(tester, 30);
      expect(
        held.gates.length,
        1,
        reason: 'a tick waits for the one in flight',
      );
      expect(held.maxHeld, 1);

      // Let it answer; the next tick then reads again.
      held.gates.first.complete();
      await networkUntil(
        tester,
        () => find.text('Line speed low').evaluate().isNotEmpty,
        reason: 'the list',
      );
      await advance(tester, 10);
      await networkUntil(
        tester,
        () => held.gates.length == 2,
        reason: 'the next request',
      );
      expect(held.maxHeld, 1);
      held.gates.last.complete();
      await rig.close(tester);
    });
  });

  group('tap on a device alarm', () {
    testWidgets('opens Why is it off? for its tag, without a token', (
      tester,
    ) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        configure: (dev) {
          dev.routes['GET /api/diagnose/explain'] = dev.authed(
            (_) => FakeReply(200, {
              'available': false,
              'tag': 'Line_Speed',
              'message': 'No program on the device.',
            }),
          );
        },
      );
      await tester.pumpWidget(rig.shell());
      await openAlarmsTab(tester);
      await networkUntil(
        tester,
        () => find.text('Line speed low').evaluate().isNotEmpty,
        reason: 'the device alarms',
      );

      await tester.tap(find.text('Line speed low'));
      await tester.pumpAndSettle();
      expect(find.byType(LogicScreen), findsOneWidget);
      final screen = tester.widget<LogicScreen>(find.byType(LogicScreen));
      expect(screen.tag, 'Line_Speed');
      // The screen is handed no token: the driver's door carries it.
      expect(screen.session.token, isEmpty);

      await networkUntil(
        tester,
        () => find.text('No program on the device.').evaluate().isNotEmpty,
        reason: 'the explanation',
      );
      final asked = rig.dev.requests.where(
        (r) => r.path == '/api/diagnose/explain',
      );
      expect(asked, isNotEmpty);
      expect(asked.every((r) => r.token == rig.dev.validToken), true);

      // A cleared alarm opens it for its own tag.
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Drive fault'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<LogicScreen>(find.byType(LogicScreen)).tag,
        'Drive_Fault',
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      await rig.close(tester);
    });
  });

  group('an expired sign-in', () {
    testWidgets('is renewed inside Why is it off?, which then reads again', (
      tester,
    ) async {
      tallScreen(tester);
      var refuse = true;
      final rig = await LkOnRig.open(
        tester,
        configure: (dev) {
          dev.routes['GET /api/diagnose/explain'] = dev.authed(
            (_) => refuse
                ? FakeReply(401, {'detail': 'Invalid or expired token'})
                : FakeReply(200, {
                    'available': false,
                    'tag': 'Line_Speed',
                    'message': 'No program on the device.',
                  }),
          );
        },
      );
      await tester.pumpWidget(rig.shell());
      await openAlarmsTab(tester);
      await networkUntil(
        tester,
        () => find.text('Line speed low').evaluate().isNotEmpty,
        reason: 'the device alarms',
      );
      await tester.tap(find.text('Line speed low'));
      await frames(tester);
      await networkUntil(
        tester,
        () => find.text('Sign in again').evaluate().isNotEmpty,
        reason: 'the sign-in action',
      );

      // The device accepts a new sign-in now; the person signs in.
      refuse = false;
      await tester.tap(find.text('Sign in again'));
      await frames(tester);
      await tester.enterText(
        find.descendant(
          of: find.byType(GatewaySignInSheet),
          matching: find.byType(TextField),
        ),
        rig.dev.viewerPassword,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await networkUntil(
        tester,
        () => find.text('No program on the device.').evaluate().isNotEmpty,
        reason: 'the explanation after signing in',
      );
      expect(rig.dev.count('POST', '/api/auth/login'), 1);
      final stored = await tester.runAsync(
        () => GatewaySessionStore().read('device:${rig.dev.deviceId}'),
      );
      expect(stored?.token, rig.dev.validToken);

      await tester.pageBack();
      await frames(tester);
      await rig.close(tester);
    });
  });

  group('alarm banner', () {
    const interval = Duration(milliseconds: 250);

    testWidgets('counts the device alarms from the summary', (tester) async {
      final rig = await LkOnRig.open(tester, alarmInterval: interval);
      await tester.runAsync(
        () => realUntil(
          () => rig.state.deviceAlarmCount == 1,
          reason: 'the summary count',
        ),
      );
      await tester.pumpWidget(rig.shell());
      await tester.pump();

      expect(rig.state.alarmCount, 1);
      // One alarm, only on the device: named as such.
      expect(find.text('On the device: Line speed low'), findsOneWidget);

      // The device raises more: the count follows the next summary.
      rig.dev.routes['GET /api/alarms/summary'] = rig.dev.authed(
        (_) => FakeReply(200, {
          'active': 3,
          'unacked': 3,
          'by_severity': {'info': 0, 'warning': 3, 'critical': 0},
          'latest': [
            {
              'id': 9,
              'rule_name': 'Oven too hot',
              'tag_name': 'Oven_Temp',
              'severity': 'critical',
              'ts_on': '2026-10-04T06:40:00',
              'ts_off': null,
              'active': true,
            },
          ],
        }),
      );
      await tester.runAsync(
        () => realUntil(
          () => rig.state.deviceAlarmCount == 3,
          reason: 'the new count',
        ),
      );
      await tester.pump();
      expect(find.text('3 alarms — Oven too hot…'), findsOneWidget);
      // The Alarms tab badge counts them too.
      expect(find.text('3'), findsWidgets);

      await rig.close(tester);
    });

    testWidgets('stops when the equipment is disconnected', (tester) async {
      final rig = await LkOnRig.open(tester, alarmInterval: interval);
      await tester.runAsync(
        () => realUntil(
          () => rig.state.deviceAlarmCount == 1,
          reason: 'the summary count',
        ),
      );
      expect(rig.state.deviceAlarmsPolling, true);

      final monitor = rig.state.debugDeviceAlarms!;
      await tester.runAsync(() async {
        await rig.state.disconnect();
        // A round that was already out is over before counting.
        await monitor.idle;
      });
      final asked = rig.dev.count('GET', '/api/alarms/summary');
      // Three ticks of the poll's period: a timer left running would have
      // asked again by now.
      await tester.runAsync(() => realTicks(interval, 3));
      expect(rig.dev.count('GET', '/api/alarms/summary'), asked);
      expect(rig.state.deviceAlarmsPolling, false);
      expect(rig.state.deviceAlarmCount, 0);
      await rig.close(tester);
    });

    testWidgets('stops while the app is in the background', (tester) async {
      final rig = await LkOnRig.open(tester, alarmInterval: interval);
      await tester.runAsync(
        () => realUntil(
          () => rig.state.deviceAlarmCount == 1,
          reason: 'the summary count',
        ),
      );

      final monitor = rig.state.debugDeviceAlarms!;
      rig.state.pauseDeviceAlarms();
      expect(rig.state.deviceAlarmsPolling, false);
      // A round that was already out is over before counting.
      await tester.runAsync(() => monitor.idle);
      final asked = rig.dev.count('GET', '/api/alarms/summary');
      await tester.runAsync(() => realTicks(interval, 3));
      expect(rig.dev.count('GET', '/api/alarms/summary'), asked);

      // The app comes back to the front (in the real zone, like the
      // lifecycle callback).
      await tester.runAsync(() async {
        rig.state.resumeDeviceAlarms();
        expect(rig.state.deviceAlarmsPolling, true);
        await realUntil(
          () => rig.dev.count('GET', '/api/alarms/summary') > asked,
          reason: 'the poll after resume',
        );
      });
      await rig.close(tester);
    });

    testWidgets('a source that loses its sign-in drops out of the count', (
      tester,
    ) async {
      final rig = await LkOnRig.open(tester, alarmInterval: interval);
      await tester.runAsync(
        () => realUntil(
          () => rig.state.deviceAlarmCount == 1,
          reason: 'the summary count',
        ),
      );

      // The device refuses the token from now on, everywhere.
      for (final route in [
        'GET /api/auth/check',
        'POST /api/read',
        'GET /api/alarms/summary',
        'GET /api/alarms/events',
      ]) {
        rig.dev.routes[route] = (_) => FakeReply(401, {'detail': 'expired'});
      }
      await tester.runAsync(
        () => realUntil(
          () => rig.state.plcLink[rig.plcId] == false,
          reason: 'the link to go down',
        ),
      );
      await tester.runAsync(
        () => realUntil(
          () => rig.state.deviceAlarmCount == 0,
          reason: 'the count to drop',
        ),
      );
      expect(rig.state.connectedLkOnSources, isEmpty);

      // No more summary requests while it is down (the round that saw it
      // go down is over before counting).
      await tester.runAsync(() => rig.state.debugDeviceAlarms!.idle);
      final asked = rig.dev.count('GET', '/api/alarms/summary');
      await tester.runAsync(() => realTicks(interval, 3));
      expect(rig.dev.count('GET', '/api/alarms/summary'), asked);
      await rig.close(tester);
    });
  });

  group('AppState.connect() and the device alarm poll', () {
    const interval = Duration(milliseconds: 100);

    testWidgets('connect() starts it, disconnect() stops it', (tester) async {
      // Opened through connect() itself (not openEquipment): nothing but
      // the connect call can have started the poll.
      final rig = await LkOnRig.open(
        tester,
        alarmInterval: interval,
        viaConnect: true,
      );
      final dev = rig.dev;
      int summaries() => dev.count('GET', '/api/alarms/summary');
      expect(rig.state.deviceAlarmsPolling, true);

      // The device is asked at once and then on every tick (three reads:
      // a poll, not a single look), and the app state shows what it said.
      await tester.runAsync(
        () => realUntil(
          () => rig.state.deviceAlarmCount == 1 && summaries() >= 3,
          reason: 'the device alarm count after repeated reads',
        ),
      );
      expect(rig.state.alarmCount, 1);
      expect(rig.state.deviceAlarmHeadline?.ruleName, 'Line speed low');
      expect(rig.state.deviceAlarmHeadline?.tagName, 'Line_Speed');
      expect(
        dev.requests
            .where((r) => r.path == '/api/alarms/summary')
            .every((r) => r.token == dev.validToken),
        true,
        reason: 'every read carries the viewer session',
      );
      // The list is for the Alarms screen, which is not open: the banner
      // count comes from the summary alone.
      expect(dev.count('GET', '/api/alarms/events'), 0);

      // Disconnect: the timer is gone, the counts are forgotten, and no
      // tick that comes after it asks again.
      final monitor = rig.state.debugDeviceAlarms!;
      await tester.runAsync(() async {
        await rig.state.disconnect();
        // A round that was already out is over before counting.
        await monitor.idle;
      });
      expect(rig.state.deviceAlarmsPolling, false);
      expect(monitor.isPolling, false);
      expect(rig.state.debugDeviceAlarms, isNull);
      expect(rig.state.deviceAlarmCount, 0);
      expect(rig.state.alarmCount, 0);
      final asked = summaries();
      // Two beats of the poll's own period after the disconnect.
      await tester.runAsync(() => realTicks(interval));
      expect(summaries(), asked);
      expect(dev.count('GET', '/api/alarms/events'), 0);

      await rig.close(tester);
    });

    testWidgets('connect() on a direct PLC starts none', (tester) async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final dev = (await tester.runAsync(FakeLkOnDevice.start))!;
      addTearDown(() => dev.close());

      final state = AppState(deviceAlarmInterval: interval);
      await state.load();
      // Direct PLC equipment whose address happens to be the fake device:
      // were anything to poll it, the device would see the request.
      final profile = await state.addEquipment(
        'Direct line',
        'Main PLC',
        dev.host,
        0,
      );
      state.debugDriverFactory = (p, plc) =>
          SimulatorDriver(variant: SimulatorVariant.line);
      await tester.runAsync(() async {
        expect(await state.connect(profile), true);
        // Two beats of the period an LK On poll would have had.
        await realTicks(interval);
      });

      expect(state.active, profile);
      expect(state.deviceAlarmsPolling, false);
      expect(state.debugDeviceAlarms, isNull);
      expect(state.deviceAlarmCount, 0);
      expect(state.alarmCount, state.activeAlarms.length);
      expect(dev.requests, isEmpty);

      await tester.runAsync(state.disconnect);
    });
  });

  group('equipment without an LK On source', () {
    testWidgets('has none of it', (tester) async {
      tallScreen(tester);
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final dev = (await tester.runAsync(FakeLkOnDevice.start))!;
      addTearDown(() => dev.close());

      final state = AppState(
        deviceAlarmInterval: const Duration(milliseconds: 100),
      );
      await state.load();
      final profile = await state.addEquipment(
        'Direct line',
        'Main PLC',
        '10.0.0.9',
        0,
      );
      state.debugDriverFactory = (p, plc) =>
          SimulatorDriver(variant: SimulatorVariant.line);
      await tester.runAsync(() => state.connect(profile));

      await tester.pumpWidget(
        AppScope(
          state: state,
          child: const MaterialApp(home: AlarmsScreen()),
        ),
      );
      await network(tester, 600);
      expect(find.text('On the device'), findsNothing);
      expect(find.text('Cleared recently'), findsNothing);
      expect(find.text('ACTIVE'), findsOneWidget);
      expect(state.deviceAlarmsPolling, false);
      expect(state.deviceAlarmCount, 0);
      expect(state.alarmCount, state.activeAlarms.length);
      expect(state.connectedLkOnSources, isEmpty);
      expect(dev.requests, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => state.disconnect());
    });
  });
}
