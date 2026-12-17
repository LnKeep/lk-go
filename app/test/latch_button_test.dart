import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/screens/main_shell.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// The latch (maintained) button: one tap writes the opposite value and
/// it stays — switch semantics with a panel-button face.
void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  testWidgets('latch button toggles the tag and the value holds', (
    tester,
  ) async {
    final state = AppState();
    await state.load();
    await state.acceptWriteDisclaimer();
    await tester.runAsync(() async {
      final demo = state.profiles.firstWhere((p) => p.isDemo);
      await state.connect(demo);
      // One poll cycle so `latest` holds Running's live value.
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    final demo = state.profiles.firstWhere((p) => p.isDemo);
    // First in the grid — appended tiles fall below the 800x600 test
    // viewport and the lazy grid never builds them.
    demo.panel.insert(
      0,
      DashboardWidgetConfig(
        id: 't-latch',
        plcId: 'line',
        tag: 'Running',
        kind: WidgetKind.latch,
        label: 'Line power',
      ),
    );

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(theme: buildAppTheme(), home: const MainShell()),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Panel'));
    await tester.pump();

    final driver = state.driverFor('line')!;
    expect(
      (await driver.read('Running')).value,
      true,
      reason: 'demo line starts running',
    );

    // Tap 1: ON -> OFF, and it stays OFF (no pulse back).
    await tester.tap(find.text('LINE POWER'));
    await tester.pump();
    expect((await driver.read('Running')).value, false);
    await tester.pump(const Duration(seconds: 1));
    expect(
      (await driver.read('Running')).value,
      false,
      reason: 'latch holds — nothing writes it back',
    );

    // Tap 2: OFF -> ON.
    await tester.tap(find.text('LINE POWER'));
    await tester.pump();
    expect((await driver.read('Running')).value, true);

    await tester.runAsync(() async {
      await state.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    await tester.pump(const Duration(seconds: 1));
  });
}
