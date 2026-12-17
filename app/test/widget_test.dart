import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/main.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/screens/main_shell.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  testWidgets('connect screen shows demo card and add button', (tester) async {
    final state = AppState();
    await state.load();
    await tester.pumpWidget(PlcDashboardApp(state: state));
    await tester.pumpAndSettle();

    expect(find.text('Try the demo line'), findsOneWidget);
    expect(find.text('No equipment yet'), findsOneWidget);
  });

  // Real timers on purpose: the poller runs on Future.delayed loops that
  // deadlock under the widget tester's fake clock.
  test('demo connects both PLCs, browses tags and polls live values', () async {
    final state = AppState();
    await state.load();
    final demo = state.profiles.firstWhere((p) => p.isDemo);
    expect(demo.plcs.length, 2);

    expect(await state.connect(demo), true);
    expect(state.tagsByPlc['line'], isNotEmpty);
    expect(state.tagsByPlc['line']!.map((t) => t.name), contains('Line_Speed'));
    expect(
      state.tagsByPlc['pack']!.map((t) => t.name),
      contains('Boxes_Packed'),
    );

    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(state.latest['line/Line_Speed'], isNotNull);
    expect(state.latest['pack/Boxes_Packed'], isNotNull);
    expect(state.history['line/Line_Speed'], isNotEmpty);
    expect(state.linkUp, true);

    await state.disconnect();
    expect(state.isConnected, false);
    // Let the poller loops wake up and exit before the test ends.
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });

  testWidgets('dashboard renders live tiles for a connected demo', (
    tester,
  ) async {
    final state = AppState();
    await state.load();
    await tester.runAsync(() async {
      final demo = state.profiles.firstWhere((p) => p.isDemo);
      await state.connect(demo);
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(theme: buildAppTheme(), home: const MainShell()),
      ),
    );
    await tester.pump();

    expect(find.text('LINE SPEED'), findsOneWidget);
    expect(find.text('PART COUNT'), findsOneWidget);
    expect(find.text('Dashboard'), findsOneWidget);
    expect(find.text('Panel'), findsOneWidget);
    expect(find.text('Alarms'), findsOneWidget);
    expect(find.text('History'), findsOneWidget);
    expect(find.text('Machine'), findsOneWidget);

    await tester.runAsync(() async {
      await state.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    await tester.pumpAndSettle();
  });

  testWidgets('panel tab shows operator controls for the demo', (tester) async {
    final state = AppState();
    await state.load();
    await tester.runAsync(() async {
      final demo = state.profiles.firstWhere((p) => p.isDemo);
      await state.connect(demo);
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(theme: buildAppTheme(), home: const MainShell()),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Panel'));
    await tester.pump();

    expect(find.text('START'), findsOneWidget);
    expect(find.text('STOP'), findsOneWidget);
    expect(find.text('JOG FORWARD'), findsOneWidget);
    // At least start + stop are visible; reset-jam may sit below the
    // 800×600 test viewport in the lazily-built grid.
    expect(find.text('PUSH'), findsAtLeastNWidgets(2));
    expect(find.text('HOLD'), findsOneWidget);

    await tester.runAsync(() async {
      await state.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    await tester.pumpAndSettle();
  });

  test('start/stop pulses and jog hold drive the demo line', () async {
    final state = AppState();
    await state.load();
    final demo = state.profiles.firstWhere((p) => p.isDemo);
    expect(await state.connect(demo), true);

    final stop = demo.panel.firstWhere((w) => w.id == 'panel-stop');
    final start = demo.panel.firstWhere((w) => w.id == 'panel-start');
    final jog = demo.panel.firstWhere((w) => w.id == 'panel-jog');

    await state.pulseWidget(stop);
    var running = await state.readTag('line', 'Running');
    expect(running, false);
    // The pulse wrote 1 then 0 — the command bit must be reset.
    expect(await state.readTag('line', 'Stop_Command'), false);

    // Jog while stopped: line creeps at jog speed.
    await state.startHold(jog);
    expect(state.isHeld(jog), true);
    expect(await state.readTag('line', 'Line_Speed'), 12.0);
    await state.endHold(jog);
    expect(state.isHeld(jog), false);
    expect(await state.readTag('line', 'Line_Speed'), 0.0);

    await state.pulseWidget(start);
    running = await state.readTag('line', 'Running');
    expect(running, true);

    await state.disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });

  test('releaseAllHolds writes 0 for held momentary buttons', () async {
    final state = AppState();
    await state.load();
    final demo = state.profiles.firstWhere((p) => p.isDemo);
    expect(await state.connect(demo), true);

    final jog = demo.panel.firstWhere((w) => w.id == 'panel-jog');
    await state.startHold(jog);
    expect(await state.readTag('line', 'Jog_Forward'), true);

    await state.releaseAllHolds();
    expect(state.isHeld(jog), false);
    expect(await state.readTag('line', 'Jog_Forward'), false);

    await state.disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });

  test('profile share file round-trips and rejects foreign JSON', () {
    final profile = EquipmentProfile(
      id: 'x1',
      name: 'Mixer 3',
      plcs: [
        PlcConnection(id: 'a', name: 'Mixer PLC', host: '10.1.2.3', slot: 1),
        PlcConnection(id: 'b', name: 'Doser PLC', host: '10.1.2.4'),
      ],
      widgets: [
        DashboardWidgetConfig(
          id: 'w',
          plcId: 'b',
          tag: 'Speed',
          kind: WidgetKind.trend,
        ),
      ],
      panel: [
        DashboardWidgetConfig(
          id: 'p',
          plcId: 'a',
          tag: 'Start_Cmd',
          kind: WidgetKind.pulse,
          accent: WidgetAccent.green,
        ),
      ],
    );
    final text = profileToShareJson(profile);
    final parsed = profileFromShareJson(text);
    expect(parsed.name, 'Mixer 3');
    expect(parsed.plcs.length, 2);
    expect(parsed.plcs.first.host, '10.1.2.3');
    expect(parsed.widgets.single.plcId, 'b');
    expect(parsed.panel.single.kind, WidgetKind.pulse);
    expect(parsed.panel.single.accent, WidgetAccent.green);

    expect(
      () => profileFromShareJson('not json'),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => profileFromShareJson('{"type":"something-else"}'),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => profileFromShareJson('{"type":"plc-dashboard-profile"}'),
      throwsA(isA<FormatException>()),
    );
  });

  test('version-1 share files import as single-PLC equipment', () {
    const v1 = '''
    {
      "type": "plc-dashboard-profile",
      "version": 1,
      "profile": {
        "id": "old1",
        "name": "Packer",
        "host": "192.168.0.7",
        "slot": 3,
        "widgets": [
          {"id": "w1", "tag": "Speed", "kind": "gauge",
           "label": "Speed", "unit": "rpm", "min": 0, "max": 1800}
        ]
      }
    }''';
    final parsed = profileFromShareJson(v1);
    expect(parsed.plcs.single.host, '192.168.0.7');
    expect(parsed.plcs.single.slot, 3);
    expect(parsed.panel, isEmpty);
    // The legacy widget binds to the (only) migrated PLC.
    expect(parsed.widgets.single.plcId, parsed.plcs.single.id);
    expect(parsed.plcFor(parsed.widgets.single), isNotNull);
  });

  test('version-1 saved profiles migrate on load', () async {
    // Simulate an install that stored the old single-controller format.
    final prefs = SharedPreferencesAsync();
    await prefs.setString(
      'profiles.v1',
      jsonEncode([
        {
          'id': 'demo',
          'name': 'Demo PLC',
          'host': 'Virtual production line',
          'isDemo': true,
          'widgets': <Object>[],
        },
        {
          'id': '17',
          'name': 'Bottling line',
          'host': '10.9.8.7',
          'slot': 2,
          'widgets': [
            {'id': 'w1', 'tag': 'Level', 'kind': 'number'},
          ],
        },
      ]),
    );

    final state = AppState();
    await state.load();

    // The old demo is rebuilt into the two-PLC demo line.
    final demo = state.profiles.firstWhere((p) => p.isDemo);
    expect(demo.plcs.length, 2);
    expect(demo.panel, isNotEmpty);

    final line = state.profiles.firstWhere((p) => p.id == '17');
    expect(line.plcs.single.host, '10.9.8.7');
    expect(line.plcs.single.slot, 2);
    expect(line.widgets.single.plcId, line.plcs.single.id);
  });

  test('demo PLC accepts setpoint and start-command writes', () async {
    final state = AppState();
    await state.load();
    final demo = state.profiles.firstWhere((p) => p.isDemo);
    expect(demo.widgets.any((w) => w.kind == WidgetKind.input), true);
    expect(demo.panel.any((w) => w.kind == WidgetKind.pulse), true);

    expect(await state.connect(demo), true);
    await Future<void>.delayed(const Duration(milliseconds: 700));

    expect(state.canWriteTag('Line_Speed_Setpoint'), true);
    expect(state.canWriteTag('Part_Count'), false);

    await state.writeTag('line', 'Line_Speed_Setpoint', 55.0);
    expect(state.latest['line/Line_Speed_Setpoint']?.value, 55.0);

    await expectLater(
      state.writeTag('line', 'Part_Count', 1),
      throwsA(isA<Exception>()),
    );

    await state.disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });

  test('parseWriteValue converts and validates by type', () {
    final state = AppState();
    expect(state.parseWriteValue('55,5', 'REAL'), 55.5);
    expect(state.parseWriteValue('42', 'DINT'), 42);
    expect(state.parseWriteValue('42', 'DINT'), isA<int>());
    expect(
      () => state.parseWriteValue('1.5', 'DINT'),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => state.parseWriteValue('abc', 'REAL'),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => state.parseWriteValue('150', 'REAL', min: 0, max: 100),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => state.parseWriteValue('1', 'STRING'),
      throwsA(isA<FormatException>()),
    );
    // Scaled widgets take on-screen values and write the raw register:
    // a ÷10 display register holding 625 shows 62.5.
    expect(state.parseWriteValue('62.5', 'INT', scale: 0.1), 625);
    expect(state.parseWriteValue('62.5', 'INT', scale: 0.1), isA<int>());
    expect(
      () => state.parseWriteValue('62.55', 'INT', scale: 0.1),
      throwsA(isA<FormatException>()),
    );
  });

  test('equipment layout round-trips through JSON', () {
    final profile = EquipmentProfile(
      id: '1',
      name: 'Line 1',
      plcs: [PlcConnection(id: 'p1', name: 'Main', host: '10.0.0.5', slot: 2)],
      widgets: [
        DashboardWidgetConfig(
          id: 'w1',
          plcId: 'p1',
          tag: 'Speed',
          kind: WidgetKind.gauge,
          unit: 'rpm',
          min: 0,
          max: 1800,
          scale: 0.1,
        ),
      ],
      panel: [
        DashboardWidgetConfig(
          id: 'b1',
          plcId: 'p1',
          tag: 'Jog',
          kind: WidgetKind.button,
          accent: WidgetAccent.red,
        ),
      ],
    );
    final restored = EquipmentProfile.fromJson(profile.toJson());
    expect(restored.name, 'Line 1');
    expect(restored.plcs.single.slot, 2);
    expect(restored.widgets.single.kind, WidgetKind.gauge);
    expect(restored.widgets.single.max, 1800);
    expect(restored.widgets.single.scale, 0.1);
    // Additive JSON: unscaled widgets don't write the key at all, and
    // profiles from before the field load as unscaled.
    expect(profile.panel.single.toJson().containsKey('scale'), isFalse);
    expect(restored.panel.single.scale, 1);
    expect(restored.panel.single.kind, WidgetKind.button);
    expect(restored.panel.single.accent, WidgetAccent.red);
  });

  testWidgets('bit-array tile renders on the dashboard and survives polls', (
    tester,
  ) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await _connectedDemoWithBits(onPanel: false);
    });

    await tester.pumpWidget(_shell(state));
    await tester.pump();

    expect(find.text('CUP_TRACKER'), findsOneWidget);
    expect(find.text('27'), findsWidgets); // last station cell
    expect(find.text('28'), findsNothing); // capped by config.bits

    // A couple of live poll cycles must not blow up the tile.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1200)),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    await _teardown(tester, state);
  });

  testWidgets('bit-array tile renders on the operator panel', (tester) async {
    // Tall viewport so the tile lands inside the lazily built grid.
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late AppState state;
    await tester.runAsync(() async {
      state = await _connectedDemoWithBits(onPanel: true);
    });

    await tester.pumpWidget(_shell(state));
    await tester.pump();
    await tester.tap(find.text('Panel'));
    await tester.pump();

    expect(find.text('CUP_TRACKER'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _teardown(tester, state);
  });

  test(
    'bits over a DINT array polls elements and assembles the strip',
    () async {
      final state = AppState();
      await state.load();
      final demo = state.profiles.firstWhere((p) => p.isDemo);
      await state.connect(demo);
      final config = DashboardWidgetConfig(
        id: 'bits-array',
        plcId: 'line',
        tag: 'Shift_Regs',
        kind: WidgetKind.bits,
        bits: 100,
      );
      await state.addWidget(config);

      expect(state.bitSourceAddresses('line', config), [
        'Shift_Regs[0]',
        'Shift_Regs[1]',
        'Shift_Regs[2]',
        'Shift_Regs[3]',
      ]);

      await Future<void>.delayed(const Duration(milliseconds: 1200));
      final strip = state.bitsFor(config);
      expect(strip, hasLength(100));
      // Live values arrived for every element word.
      expect(strip.whereType<bool>().length, 100);
      // Ten cups spaced 13 apart -> at least 7 of them inside 100 stations.
      expect(strip.where((b) => b == true).length, greaterThanOrEqualTo(7));

      await state.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 700));
    },
  );

  test('bits widget round-trips through the saved profile', () async {
    final state = await _connectedDemoWithBits(onPanel: false);
    await state.disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 700));

    // A fresh AppState loads what the first one persisted — the restart
    // path a phone takes after the app is killed.
    final reloaded = AppState();
    await reloaded.load();
    final demo = reloaded.profiles.firstWhere((p) => p.isDemo);
    final widget = demo.widgets.firstWhere((w) => w.id == 'bits-1');
    expect(widget.kind, WidgetKind.bits);
    expect(widget.bits, 28);

    expect(await reloaded.connect(demo), true);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(reloaded.bitsFor(widget), hasLength(28));
    expect(reloaded.bitsFor(widget).whereType<bool>(), isNotEmpty);
    await reloaded.disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });
}

// --- Bit-array tile coverage (added after a field crash report) ---

Future<AppState> _connectedDemoWithBits({required bool onPanel}) async {
  final state = AppState();
  await state.load();
  final demo = state.profiles.firstWhere((p) => p.isDemo);
  await state.connect(demo);
  await state.addWidget(
    DashboardWidgetConfig(
      id: 'bits-1',
      plcId: 'line',
      tag: 'Cup_Tracker',
      kind: WidgetKind.bits,
      bits: 28,
    ),
    toPanel: onPanel,
  );
  await Future<void>.delayed(const Duration(milliseconds: 700));
  return state;
}

Widget _shell(AppState state) => AppScope(
  state: state,
  child: MaterialApp(theme: buildAppTheme(), home: const MainShell()),
);

Future<void> _teardown(WidgetTester tester, AppState state) async {
  await tester.runAsync(() async {
    await state.disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });
  await tester.pumpAndSettle();
}
