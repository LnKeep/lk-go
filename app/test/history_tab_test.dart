import 'dart:async';
import 'dart:io';

import 'package:eip_client/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/screens/history_screen.dart';
import 'package:plc_dashboard/screens/main_shell.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/state/history_store.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:plc_dashboard/widgets/adaptive.dart' show AdaptiveSpinner;
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// The History tab UI: locked state for real machines without the
/// unlock, free content on the demo line, tag rows into the change log,
/// snapshot search, and the tile/long-press entry points.
///
/// The screens read real files, so every pump that lets that I/O finish
/// runs inside [WidgetTester.runAsync] — under the fake-async test zone
/// the reads would never complete and the spinners would spin forever.
///
/// No wait below is a fixed delay: each one returns when its condition
/// holds (first demo samples in, spinners gone), so a machine loaded by
/// parallel test files only makes a test slower, never red.
void main() {
  /// Failsafe for the waits: turns a hang into a readable failure. Not
  /// a timing assumption — the waits return as soon as they can.
  const patience = Duration(seconds: 30);

  late Directory temp;
  late HistoryStore store;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    temp = Directory.systemTemp.createTempSync('history_tab_test');
    store = HistoryStore(rootPathProvider: () async => temp.path);
  });

  tearDown(() {
    try {
      temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Widget shell(AppState state) => AppScope(
    state: state,
    child: MaterialApp(theme: buildAppTheme(), home: const MainShell()),
  );

  /// A fresh state whose session is closed even when the test fails
  /// midway — a live poller must not keep running into the next test.
  Future<AppState> newState() async {
    final state = AppState(historyStore: store);
    await state.load();
    addTearDown(state.disconnect);
    return state;
  }

  /// Runs the real event loop until [condition] holds, re-checked on
  /// every AppState notification (each poll cycle notifies).
  Future<void> untilState(
    WidgetTester tester,
    AppState state,
    bool Function() condition,
  ) async {
    final reached = await tester.runAsync(() async {
      if (condition()) return true;
      final done = Completer<bool>();
      void check() {
        if (!done.isCompleted && condition()) done.complete(true);
      }

      state.addListener(check);
      try {
        return await done.future.timeout(patience, onTimeout: () => false);
      } finally {
        state.removeListener(check);
      }
    });
    if (reached != true) {
      fail('AppState did not get there in ${patience.inSeconds} s');
    }
  }

  Future<AppState> demoState(WidgetTester tester) async {
    final state = await newState();
    final connected = await tester.runAsync(
      () => state.connect(state.profiles.firstWhere((p) => p.isDemo)),
    );
    expect(connected, isTrue);
    // The first poll cycle of both PLCs is in: live tile values, and the
    // recorder holds its session-first records.
    await untilState(
      tester,
      state,
      () =>
          state.latest.containsKey(AppState.valueKey('line', 'Line_Speed')) &&
          state.latest.containsKey(AppState.valueKey('pack', 'Boxes_Packed')),
    );
    return state;
  }

  /// Pumps until the screens' file reads have landed — no loading
  /// spinner left — and no frame is pending. Frames advance the fake
  /// clock (route transitions); the real-time gaps between them let the
  /// reads complete, however many rounds that takes.
  Future<void> settleIo(WidgetTester tester) async {
    final settled = await tester.runAsync(() async {
      final deadline = DateTime.now().add(patience);
      while (DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 50));
        if (find.byType(AdaptiveSpinner).evaluate().isEmpty &&
            !tester.binding.hasScheduledFrame) {
          return true;
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      return false;
    });
    if (settled != true) {
      fail('screens still loading after ${patience.inSeconds} s');
    }
    await tester.pump();
  }

  Future<void> teardownState(WidgetTester tester, AppState state) async {
    await tester.runAsync(state.disconnect);
    await tester.pumpAndSettle();
  }

  testWidgets('demo shows snapshot cards and recorded tag history', (
    tester,
  ) async {
    final state = await demoState(tester);
    await tester.pumpWidget(shell(state));
    await tester.pump();

    await tester.tap(find.text('History'));
    await settleIo(tester);

    expect(find.text('MACHINE PARAMETERS'), findsOneWidget);
    expect(find.text('TAG HISTORY'), findsOneWidget);
    // Demo has two PLCs -> two snapshot cards, none taken automatically.
    expect(find.text('No snapshot yet'), findsNWidgets(2));
    // The demo line polls fast; session-first records exist already.
    // Rows sort newest change first and the list builds lazily, so the
    // row's place depends on how many poll cycles ran — scroll to it.
    await tester.scrollUntilVisible(
      find.text('Line Speed'),
      200,
      scrollable: find.descendant(
        of: find.byType(HistoryScreen),
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.text('Line Speed'), findsWidgets);

    // Open one tag's change log.
    await tester.tap(find.text('Line Speed').first);
    await settleIo(tester);
    expect(find.text('first seen'), findsWidgets);

    await teardownState(tester, state);
  });

  testWidgets('a real machine without the unlock sees the locked view', (
    tester,
  ) async {
    final state = await newState();
    state.profiles.add(
      EquipmentProfile(
        id: 'mill',
        name: 'Mill',
        plcs: [PlcConnection(id: 'p1', name: 'Main', host: '10.0.0.9')],
      ),
    );
    state.debugDriverFactory = (profile, plc) =>
        SimulatorDriver(variant: SimulatorVariant.line);
    final connected = await tester.runAsync(
      () => state.connect(state.profiles.last),
    );
    expect(connected, isTrue);

    await tester.pumpWidget(shell(state));
    await tester.pump();
    await tester.tap(find.text('History'));
    await tester.pump();

    expect(find.text('Machine history is part of Pro'), findsOneWidget);
    expect(find.text('Unlock Pro'), findsOneWidget);
    expect(find.text('MACHINE PARAMETERS'), findsNothing);

    await teardownState(tester, state);
  });

  testWidgets('snapshot screen searches and shows values', (tester) async {
    final state = await demoState(tester);
    final taken = await tester.runAsync(() => state.retakeSnapshot('line'));
    expect(taken, isTrue);

    await tester.pumpWidget(shell(state));
    await tester.pump();
    await tester.tap(find.text('History'));
    await settleIo(tester);

    // The line PLC's card now shows the take date; open it.
    await tester.tap(find.textContaining('Taken '));
    await settleIo(tester);

    expect(find.text('Line_Speed'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Oil');
    await tester.pump();
    expect(find.text('Line_Speed'), findsNothing);
    expect(find.text('Oil_Temperature'), findsOneWidget);

    await teardownState(tester, state);
  });

  testWidgets('long-press menu and tile tap open the change log', (
    tester,
  ) async {
    final state = await demoState(tester);
    await tester.pumpWidget(shell(state));
    await tester.pump();

    // Long-press a dashboard tile -> History action in the sheet.
    await tester.longPress(find.text('LINE SPEED'));
    await tester.pumpAndSettle();
    expect(find.text('History'), findsWidgets);
    await tester.tap(find.text('History').last);
    await settleIo(tester);
    expect(find.byType(TagHistoryScreen), findsOneWidget);
    expect(find.text('Line_Speed'), findsOneWidget); // subtitle tag name
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Plain tap on a number/gauge tile goes straight there.
    await tester.tap(find.text('PART COUNT'));
    await settleIo(tester);
    expect(find.byType(TagHistoryScreen), findsOneWidget);

    await teardownState(tester, state);
  });
}
