import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/main.dart';
import 'package:plc_dashboard/screens/machine_screen.dart';
import 'package:plc_dashboard/screens/main_shell.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// The 1.10.0 navigation: five intent tabs (Dashboard / Panel / Alarms /
/// History / Machine), tags reached through the Machine tab's PLC rows,
/// and the home screen's Tools section.
void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  testWidgets('home screen has Tools with scan and fault lookup', (
    tester,
  ) async {
    final state = AppState();
    await state.load();
    await tester.pumpWidget(PlcDashboardApp(state: state));
    await tester.pumpAndSettle();

    expect(find.text('TOOLS'), findsOneWidget);
    expect(find.text('Scan network'), findsOneWidget);
    expect(find.text('Fault lookup'), findsOneWidget);
    // Structure moved off the home cards: no device rows on the demo.
    expect(find.text('Conveyor drive'), findsNothing);
  });

  testWidgets('machine tab lists PLCs and devices, opens per-PLC tags', (
    tester,
  ) async {
    final state = AppState();
    await state.load();
    final demo = state.profiles.firstWhere((p) => p.isDemo);
    await tester.runAsync(() async {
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

    await tester.tap(find.text('Machine'));
    await tester.pump();

    expect(find.text('Line PLC'), findsOneWidget);
    expect(find.text('Packaging PLC'), findsOneWidget);
    expect(find.text('Conveyor drive'), findsOneWidget);
    expect(find.text('Palletizer drive'), findsOneWidget);
    expect(find.text('Infeed scale'), findsOneWidget);

    // Management actions live at the bottom of the same tab.
    final machineList = find
        .descendant(
          of: find.byType(MachineScreen),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('Delete machine'),
      200,
      scrollable: machineList,
    );
    expect(find.text('Add PLC or device'), findsOneWidget);
    expect(find.text('Rename'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('PLCS'),
      -200,
      scrollable: machineList,
    );
    await tester.pump();

    // A PLC row opens that controller's tag browser.
    await tester.tap(find.text('Line PLC'), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Tags — Line PLC'), findsOneWidget);
    expect(find.text('Search tags'), findsOneWidget);

    await tester.runAsync(() async {
      await state.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('alarms tab shows the active list and journal', (tester) async {
    final state = AppState();
    await state.load();
    final demo = state.profiles.firstWhere((p) => p.isDemo);
    await tester.runAsync(() async {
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

    await tester.tap(find.text('Alarms'));
    await tester.pump();
    expect(find.text('ACTIVE'), findsOneWidget);
    expect(find.text('SESSION JOURNAL'), findsOneWidget);

    await tester.runAsync(() async {
      await state.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    await tester.pump(const Duration(seconds: 1));
  });
}
