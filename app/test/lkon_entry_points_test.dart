// Where "Why is it off?" and "History on device" start: the dashboard tile
// menu (long press) and the tag browser (long press and the add-widget
// sheet). They exist only for tags whose PLC is an LK On source, open the
// right screen with the right tag, and equipment with direct PLC
// connections keeps exactly the menus it had.
import 'dart:io';

import 'package:eip_client/core.dart' show SimulatorDriver, SimulatorVariant;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/screens/device_history_screen.dart';
import 'package:plc_dashboard/screens/dashboard_screen.dart';
import 'package:plc_dashboard/screens/logic_screen.dart';
import 'package:plc_dashboard/screens/tag_browser_screen.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'support/fake_lkon_device.dart';
import 'support/lkon_rig.dart';

const _why = 'Why is it off?';
const _deviceHistory = 'History on device';

void main() {
  setUp(() => HttpOverrides.global = null);

  /// The explanation route, so a pushed "Why is it off?" has an answer.
  void explain(FakeLkOnDevice dev) {
    dev.routes['GET /api/diagnose/explain'] = dev.authed(
      (_) => FakeReply(200, {
        'available': false,
        'tag': 'x',
        'message': 'No program on the device.',
      }),
    );
  }

  group('dashboard tile menu', () {
    testWidgets('an LK On tile offers both and opens the right screens', (
      tester,
    ) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        configure: explain,
        widgets: (rig) => [tile(rig.plcId, 'Line_Speed', label: 'Line Speed')],
      );
      await tester.pumpWidget(rig.shell());
      await tester.pump();

      await tester.longPress(find.text('LINE SPEED'));
      await frames(tester);
      // The menu it always had, plus the two device actions.
      expect(find.widgetWithText(ListTile, 'History'), findsOneWidget);
      expect(find.text(_why), findsOneWidget);
      expect(find.text(_deviceHistory), findsOneWidget);
      expect(find.text('Remove from dashboard'), findsOneWidget);

      await tester.tap(find.text(_why));
      await frames(tester);
      final logic = tester.widget<LogicScreen>(find.byType(LogicScreen));
      expect(logic.tag, 'Line_Speed');
      expect(
        logic.session.token,
        isEmpty,
        reason: 'no token reaches the screen',
      );
      await networkUntil(
        tester,
        () => rig.dev.count('GET', '/api/diagnose/explain') >= 1,
        reason: 'the explanation request',
      );
      expect(
        rig.dev.requests
            .where((r) => r.path == '/api/diagnose/explain')
            .every((r) => r.token == rig.dev.validToken),
        true,
      );
      await tester.pageBack();
      await frames(tester);

      await tester.longPress(find.text('LINE SPEED'));
      await frames(tester);
      await tester.tap(find.text(_deviceHistory));
      await frames(tester);
      final history = tester.widget<DeviceHistoryScreen>(
        find.byType(DeviceHistoryScreen),
      );
      expect(history.tag, 'Line_Speed');
      expect(history.plcId, rig.plcId);
      expect(history.label, 'Line Speed');
      await networkUntil(
        tester,
        () => rig.dev.count('POST', '/api/data/batch') == 1,
        reason: 'the history request',
      );
      await tester.pageBack();
      await frames(tester);

      await rig.close(tester);
    });

    testWidgets('an alarm-word tile explains its word', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        configure: explain,
        widgets: (rig) => [
          tile(rig.plcId, 'Drive_Fault_Code', kind: WidgetKind.alarms),
        ],
      );
      await tester.pumpWidget(rig.shell());
      await tester.pump();
      await tester.longPress(find.text('DRIVE_FAULT_CODE'));
      await frames(tester);
      await tester.tap(find.text(_why));
      await frames(tester);
      expect(
        tester.widget<LogicScreen>(find.byType(LogicScreen)).tag,
        'Drive_Fault_Code',
      );
      await tester.pageBack();
      await frames(tester);
      await rig.close(tester);
    });

    testWidgets('on mixed equipment only the LK On tile has them', (
      tester,
    ) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        directPlc: true,
        widgets: (rig) => [
          tile(rig.plcId, 'Line_Speed', label: 'Via device'),
          tile(rig.directPlcId, 'Line_Speed', label: 'Direct'),
        ],
      );
      await tester.pumpWidget(rig.shell());
      await tester.pump();

      await tester.longPress(find.text('DIRECT'));
      await frames(tester);
      expect(find.widgetWithText(ListTile, 'History'), findsOneWidget);
      expect(find.text(_why), findsNothing);
      expect(find.text(_deviceHistory), findsNothing);
      await tester.tapAt(const Offset(10, 10)); // dismiss the sheet
      await frames(tester);

      await tester.longPress(find.text('VIA DEVICE'));
      await frames(tester);
      expect(find.text(_why), findsOneWidget);
      expect(find.text(_deviceHistory), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await frames(tester);

      await rig.close(tester);
    });
  });

  group('direct PLC equipment', () {
    Future<AppState> directState(WidgetTester tester) async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.withData({
            'writeUnlock.owned.v1': true,
          });
      final state = AppState();
      await state.load();
      final profile = await state.addEquipment(
        'Direct line',
        'Main PLC',
        '10.0.0.9',
        0,
      );
      profile.widgets.add(
        tile(profile.plcs.single.id, 'Line_Speed', label: 'Line Speed'),
      );
      state.debugDriverFactory = (p, plc) =>
          SimulatorDriver(variant: SimulatorVariant.line);
      await tester.runAsync(() => state.connect(profile));
      return state;
    }

    testWidgets('the tile menu is the one it always had', (tester) async {
      tallScreen(tester);
      final state = await directState(tester);
      await tester.pumpWidget(
        AppScope(
          state: state,
          child: MaterialApp(
            theme: buildAppTheme(),
            home: const Scaffold(body: DashboardScreen()),
          ),
        ),
      );
      await tester.pump();
      await tester.longPress(find.text('LINE SPEED'));
      await frames(tester);
      expect(find.widgetWithText(ListTile, 'History'), findsOneWidget);
      expect(find.text('Remove from dashboard'), findsOneWidget);
      expect(find.text(_why), findsNothing);
      expect(find.text(_deviceHistory), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await frames(tester);
      expect(state.deviceAlarmsPolling, false);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => state.disconnect());
    });

    testWidgets('the tag browser has no device actions', (tester) async {
      tallScreen(tester);
      final state = await directState(tester);
      final plcId = state.active!.plcs.single.id;
      await tester.pumpWidget(
        AppScope(
          state: state,
          child: MaterialApp(
            theme: buildAppTheme(),
            home: TagBrowserScreen(plcId: plcId),
          ),
        ),
      );
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Line_Speed');
      await tester.pump();
      expect(find.widgetWithText(ListTile, 'Line_Speed'), findsOneWidget);

      // Without a long-press action a long press acts as a tap, as it
      // always did: the add-widget sheet, with no device actions in it.
      await tester.longPress(find.widgetWithText(ListTile, 'Line_Speed'));
      await frames(tester);
      expect(find.text('Add widget'), findsOneWidget);
      expect(find.text(_why), findsNothing);
      expect(find.text(_deviceHistory), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => state.disconnect());
    });
  });

  group('tag browser', () {
    Future<LkOnRig> openBrowser(WidgetTester tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(tester, configure: explain);
      await tester.runAsync(
        () => realUntil(
          () => (rig.state.tagsByPlc[rig.plcId] ?? const []).isNotEmpty,
          reason: 'the tag list',
        ),
      );
      await tester.pumpWidget(rig.screen(TagBrowserScreen(plcId: rig.plcId)));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Conveyor_Running');
      await tester.pump();
      return rig;
    }

    testWidgets('long press: both actions, each with the tag', (tester) async {
      final rig = await openBrowser(tester);

      await tester.longPress(find.widgetWithText(ListTile, 'Conveyor_Running'));
      await frames(tester);
      expect(find.text(_why), findsOneWidget);
      expect(find.text(_deviceHistory), findsOneWidget);

      await tester.tap(find.text(_why));
      await frames(tester);
      expect(
        tester.widget<LogicScreen>(find.byType(LogicScreen)).tag,
        'Conveyor_Running',
      );
      await tester.pageBack();
      await frames(tester);

      await tester.longPress(find.widgetWithText(ListTile, 'Conveyor_Running'));
      await frames(tester);
      await tester.tap(find.text(_deviceHistory));
      await frames(tester);
      final history = tester.widget<DeviceHistoryScreen>(
        find.byType(DeviceHistoryScreen),
      );
      expect(history.tag, 'Conveyor_Running');
      expect(history.plcId, rig.plcId);
      await tester.pageBack();
      await frames(tester);
      await rig.close(tester);
    });

    testWidgets('the add-widget sheet offers them and hands over', (
      tester,
    ) async {
      final rig = await openBrowser(tester);

      await tester.tap(find.widgetWithText(ListTile, 'Conveyor_Running'));
      await frames(tester);
      expect(find.text('Add widget'), findsOneWidget);
      await tester.tap(find.text(_why));
      await frames(tester);
      // The sheet is gone, the explanation is open.
      expect(find.text('Add widget'), findsNothing);
      expect(
        tester.widget<LogicScreen>(find.byType(LogicScreen)).tag,
        'Conveyor_Running',
      );
      await tester.pageBack();
      await frames(tester);

      await tester.tap(find.widgetWithText(ListTile, 'Conveyor_Running'));
      await frames(tester);
      await tester.tap(find.text(_deviceHistory));
      await frames(tester);
      expect(find.text('Add widget'), findsNothing);
      expect(
        tester
            .widget<DeviceHistoryScreen>(find.byType(DeviceHistoryScreen))
            .tag,
        'Conveyor_Running',
      );
      await tester.pageBack();
      await frames(tester);
      await rig.close(tester);
    });

    testWidgets('adding a widget still works from the same sheet', (
      tester,
    ) async {
      final rig = await openBrowser(tester);
      await tester.tap(find.widgetWithText(ListTile, 'Conveyor_Running'));
      await frames(tester);
      // No device action taken: the sheet is the add-widget sheet it was.
      expect(find.text('Dashboard'), findsOneWidget);
      expect(find.text('Panel'), findsOneWidget);
      await rig.close(tester);
    });
  });
}
