import 'dart:typed_data';

import 'package:eip_client/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/screens/alarms_screen.dart';
import 'package:plc_dashboard/screens/main_shell.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

PlcValue _dint(String address, int value) => PlcValue(
  address: address,
  typeName: 'DINT',
  value: value,
  raw: Uint8List(0),
);

/// Connects the demo and freezes polling so tests can drive `latest`.
Future<AppState> _connectedDemo() async {
  final state = AppState();
  await state.load();
  final demo = state.profiles.firstWhere((p) => p.isDemo);
  expect(await state.connect(demo), true);
  await Future<void>.delayed(const Duration(milliseconds: 700));
  state.suspendPolling();
  await Future<void>.delayed(const Duration(milliseconds: 600));
  return state;
}

DashboardWidgetConfig _alarmsWidget(AppState state) =>
    state.active!.widgets.firstWhere((w) => w.kind == WidgetKind.alarms);
DashboardWidgetConfig _statusWidget(AppState state) =>
    state.active!.widgets.firstWhere((w) => w.kind == WidgetKind.status);

void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test('messages round-trip through JSON; unknown kind degrades', () {
    final config = DashboardWidgetConfig(
      id: 'a1',
      tag: 'Alarm_Words',
      kind: WidgetKind.alarms,
      messages: {'0': 'Jam detected', '69': 'Guard open'},
    );
    final restored = DashboardWidgetConfig.fromJson(config.toJson());
    expect(restored.kind, WidgetKind.alarms);
    expect(restored.messages, {'0': 'Jam detected', '69': 'Guard open'});

    // A profile written by a NEWER app must not wipe the store: an
    // unknown kind falls back to a plain number tile.
    final json = config.toJson()..['kind'] = 'hologram';
    expect(DashboardWidgetConfig.fromJson(json).kind, WidgetKind.number);
  });

  // Real timers: the demo pollers deadlock under the fake clock.
  test('alarm bits resolve to messages, journal logs edges', () async {
    final state = await _connectedDemo();
    final alarms = _alarmsWidget(state);

    // Quiet machine: no active alarms on the demo at t=0.
    expect(state.activeAlarmsFor(alarms), isEmpty);

    // Bits 0 (named "Jam detected") and 2 (unnamed) fire.
    state.latest['pack/Alarm_Words[0]'] = _dint('Alarm_Words[0]', 0x5);
    state.trackAlarmEvents(DateTime(2026, 1, 1, 14, 32));
    final active = state.activeAlarmsFor(alarms);
    expect(active, hasLength(2));
    expect(state.alarmEntryText(active[0]), 'Jam detected');
    expect(state.alarmEntryText(active[1]), '[0].2 — unnamed');
    expect(active[0].since, DateTime(2026, 1, 1, 14, 32));
    expect(state.activeAlarms, hasLength(2));

    final onEvents = state.alarmJournal.where((e) => e.on == true).toList();
    expect(onEvents.map((e) => e.text), ['Jam detected', '[0].2 (unnamed)']);

    // Naming on fire: the unnamed bit gets its text.
    await state.setMessage(alarms, '2', 'Sealer overtemp');
    expect(
      state.alarmEntryText(state.activeAlarmsFor(alarms)[1]),
      'Sealer overtemp',
    );

    // Bit 2 clears — journal logs it with the new name.
    state.latest['pack/Alarm_Words[0]'] = _dint('Alarm_Words[0]', 0x1);
    state.trackAlarmEvents(DateTime(2026, 1, 1, 14, 35));
    expect(state.activeAlarmsFor(alarms), hasLength(1));
    final cleared = state.alarmJournal.where((e) => e.on == false).single;
    expect(cleared.text, 'Sealer overtemp');
    expect(cleared.time, DateTime(2026, 1, 1, 14, 35));

    await state.disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });

  test('status maps values to texts and logs transitions', () async {
    final state = await _connectedDemo();
    final status = _statusWidget(state);

    // The demo line starts running -> "RUNNING" from the dictionary.
    expect(state.statusTextFor(status), 'RUNNING');

    state.latest['line/Machine_State'] = PlcValue(
      address: 'Machine_State',
      typeName: 'INT',
      value: 7,
      raw: Uint8List(0),
    );
    state.trackAlarmEvents(DateTime(2026, 1, 1, 15, 0));
    expect(state.statusTextFor(status), null); // unknown value: name hint
    final event = state.alarmJournal.where((e) => e.on == null).single;
    expect(event.text, 'Line State: state 7');

    await state.setMessage(status, '7', 'CHANGEOVER');
    expect(state.statusTextFor(status), 'CHANGEOVER');

    await state.disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });

  test('an alarms widget covers its whole array by default', () async {
    final state = await _connectedDemo();
    // Shift_Regs is a DINT[4]: without a bit count the alarm scan must
    // span all four words, not the two-word default of bits tiles.
    final config = DashboardWidgetConfig(
      id: 'a-wide',
      plcId: 'line',
      tag: 'Shift_Regs',
      kind: WidgetKind.alarms,
    );
    state.active!.widgets.add(config);
    expect(state.bitSourceAddresses('line', config), [
      'Shift_Regs[0]',
      'Shift_Regs[1]',
      'Shift_Regs[2]',
      'Shift_Regs[3]',
    ]);
    expect(state.bitsFor(config), hasLength(128));

    // A bit in the LAST word fires and resolves to "[3].0".
    state.latest['line/Shift_Regs[3]'] = _dint('Shift_Regs[3]', 0x1);
    state.trackAlarmEvents(DateTime(2026, 1, 1, 16, 0));
    final wide = state.activeAlarmsFor(config);
    expect(wide.single.bit, 96);
    expect(state.alarmEntryText(wide.single), '[3].0 — unnamed');

    // Two alarm arrays = two widgets; the banner aggregate merges both.
    state.latest['pack/Alarm_Words[0]'] = _dint('Alarm_Words[0]', 0x1);
    state.trackAlarmEvents(DateTime(2026, 1, 1, 16, 0, 5));
    expect(state.activeAlarms, hasLength(2));

    await state.disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });

  testWidgets('messages sheet removes a mispicked alarms widget', (
    tester,
  ) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await _connectedDemo();
    });
    final alarms = _alarmsWidget(state);

    late BuildContext ctx;
    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(
          theme: buildAppTheme(),
          home: Builder(
            builder: (c) {
              ctx = c;
              return const Scaffold();
            },
          ),
        ),
      ),
    );
    await tester.pump();
    showMessagesSheet(ctx, state, alarms);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    await tester.tap(find.textContaining('Remove this widget'));
    await tester.pump();
    await tester.tap(find.text('Remove'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(
      state.active!.widgets
          .followedBy(state.active!.panel)
          .any((w) => w.id == alarms.id),
      isFalse,
    );

    await tester.runAsync(() async {
      await state.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('banner appears, opens the Alarms screen, names a bit', (
    tester,
  ) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await _connectedDemo();
    });
    final alarms = _alarmsWidget(state);

    // Jam bit + the unnamed sealer bit are active.
    state.latest['pack/Alarm_Words[0]'] = _dint('Alarm_Words[0]', 0x5);
    state.trackAlarmEvents(DateTime(2026, 1, 1, 14, 32));

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(theme: buildAppTheme(), home: const MainShell()),
      ),
    );
    await tester.pump();

    // The red strip is up and carries the first alarm text.
    expect(find.text('2 alarms — Jam detected…'), findsOneWidget);

    await tester.tap(find.text('2 alarms — Jam detected…'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('ACTIVE'), findsOneWidget);
    expect(find.text('Jam detected'), findsWidgets);
    // Twice: on the alarms tile behind the route and on this screen.
    expect(find.text('[0].2 — unnamed'), findsWidgets);

    // Name it right on the screen.
    await tester.tap(find.text('Name'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Sealer overtemp');
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(alarms.messages['2'], 'Sealer overtemp');
    expect(find.text('Sealer overtemp'), findsWidgets);

    await tester.runAsync(() async {
      await state.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    await tester.pump(const Duration(seconds: 1));
  });
}
