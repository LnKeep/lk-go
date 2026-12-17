import 'package:eip_client/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/screens/main_shell.dart';
import 'package:plc_dashboard/screens/tag_browser_screen.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// Multi-page dashboard and panel (stage 0.5): additive JSON, page
/// switching, the destination-page picker and page management.
void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  Future<AppState> connectedDemo() async {
    final state = AppState();
    await state.load();
    final demo = state.profiles.firstWhere((p) => p.isDemo);
    await state.connect(demo);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return state;
  }

  Future<void> teardown(WidgetTester tester, AppState state) async {
    await tester.runAsync(() async {
      await state.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }

  Widget shell(AppState state) => AppScope(
    state: state,
    child: MaterialApp(theme: buildAppTheme(), home: const MainShell()),
  );

  group('model', () {
    test('profiles from before pages load as one flat page', () {
      final profile = EquipmentProfile.fromJson({
        'id': '1',
        'name': 'Line 1',
        'plcs': [
          {'id': 'p1', 'name': 'Main', 'host': '10.0.0.5', 'slot': 0},
        ],
        'widgets': [
          {'id': 'w1', 'tag': 'Speed', 'kind': 'number'},
          {'id': 'w2', 'tag': 'Count', 'kind': 'number'},
        ],
        'panel': [
          {'id': 'b1', 'tag': 'Start', 'kind': 'pulse'},
        ],
      });
      expect(profile.pageCountOf(panel: false), 1);
      expect(profile.pageCountOf(panel: true), 1);
      expect(profile.widgetsOnPage(0, panel: false), hasLength(2));
      expect(profile.widgetsOnPage(0, panel: true), hasLength(1));
      // Still single-page, so nothing pages-related is written back.
      expect(profile.toJson().containsKey('dashboardPages'), isFalse);
      expect(profile.toJson().containsKey('panelPages'), isFalse);
    });

    test('pages and widget page indexes round-trip through JSON', () {
      final profile = EquipmentProfile(
        id: '1',
        name: 'Line 1',
        plcs: [PlcConnection(id: 'p1', name: 'Main', host: '10.0.0.5')],
        dashboardPages: ['Filler', 'Capper'],
        widgets: [
          DashboardWidgetConfig(id: 'w1', tag: 'A', kind: WidgetKind.number),
          DashboardWidgetConfig(
            id: 'w2',
            tag: 'B',
            kind: WidgetKind.number,
            page: 1,
          ),
        ],
      );
      final restored = EquipmentProfile.fromJson(profile.toJson());
      expect(restored.dashboardPages, ['Filler', 'Capper']);
      expect(restored.pageCountOf(panel: false), 2);
      expect(restored.widgetsOnPage(0, panel: false).single.id, 'w1');
      expect(restored.widgetsOnPage(1, panel: false).single.id, 'w2');
      // page 0 is the JSON default and is not written.
      expect(profile.widgets.first.toJson().containsKey('page'), isFalse);
    });

    test('a page index past the page list falls back to page 0', () {
      final profile = EquipmentProfile(
        id: '1',
        name: 'Line 1',
        plcs: [PlcConnection(id: 'p1', name: 'Main', host: 'h')],
        dashboardPages: ['One', 'Two'],
        widgets: [
          DashboardWidgetConfig(
            id: 'w1',
            tag: 'A',
            kind: WidgetKind.number,
            page: 7,
          ),
        ],
      );
      expect(profile.pageOf(profile.widgets.single, panel: false), 0);
      expect(profile.widgetsOnPage(0, panel: false), hasLength(1));
    });
  });

  group('page operations', () {
    test('movePage swaps names, widget indexes and the open page', () async {
      final state = await connectedDemo();
      final demo = state.active!;
      expect(demo.panelPages, ['Line', 'Packaging']);
      state.setCurrentPage(1, panel: true);

      await state.movePage(0, 1, panel: true);
      expect(demo.panelPages, ['Packaging', 'Line']);
      // The packager widgets moved to index 0 with their page.
      expect(
        demo.widgetsOnPage(0, panel: true).map((w) => w.id),
        contains('panel-reset-jam'),
      );
      expect(
        demo.widgetsOnPage(1, panel: true).map((w) => w.id),
        contains('panel-start'),
      );
      // The operator was looking at Packaging; still is.
      expect(state.panelPage, 0);
      await state.disconnect();
    });

    test('deletePage removes its widgets, remaps and collapses', () async {
      final state = await connectedDemo();
      final demo = state.active!;
      final packagerCount = demo.widgetsOnPage(1, panel: true).length;
      expect(packagerCount, greaterThan(0));

      await state.deletePage(1, panel: true);
      // Two pages collapsed back into an implicit single page.
      expect(demo.panelPages, isEmpty);
      expect(demo.pageCountOf(panel: true), 1);
      expect(demo.panel.map((w) => w.id), isNot(contains('panel-reset-jam')));
      expect(demo.panel.map((w) => w.id), contains('panel-start'));
      expect(demo.panel.every((w) => w.page == 0), isTrue);
      await state.disconnect();
    });

    test(
      'addPage names the implicit page and switches to the new one',
      () async {
        final state = await connectedDemo();
        final demo = state.active!;
        expect(demo.dashboardPages, isEmpty);
        await state.addPage('Conveyors', panel: false);
        expect(demo.dashboardPages, ['Main', 'Conveyors']);
        expect(state.dashboardPage, 1);
        await state.disconnect();
      },
    );
  });

  testWidgets('panel shows page chips and switches pages', (tester) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await connectedDemo();
    });

    await tester.pumpWidget(shell(state));
    await tester.pump();
    await tester.tap(find.text('Panel'));
    await tester.pump();

    // Two named pages; the line page is open.
    expect(find.text('Line'), findsOneWidget);
    expect(find.text('Packaging'), findsOneWidget);
    expect(find.text('START'), findsOneWidget);
    expect(find.text('RESET JAM'), findsNothing);

    // Tap the chip: the packager controls replace the line controls.
    await tester.tap(find.text('Packaging'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400)); // page animation
    expect(find.text('RESET JAM'), findsOneWidget);
    expect(find.text('BOXES PACKED'), findsOneWidget);
    expect(find.text('START'), findsNothing);
    expect(state.panelPage, 1);

    await teardown(tester, state);
  });

  testWidgets('kiosk mode keeps the page chips visible', (tester) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await connectedDemo();
      // Real async: the wakelock plugin call inside never resolves
      // under the widget tester's fake clock.
      await state.setPanelMode(true);
    });

    await tester.pumpWidget(shell(state));
    await tester.pump();

    expect(find.text('Line'), findsOneWidget);
    expect(find.text('Packaging'), findsOneWidget);
    // Management stays out of kiosk: no Pages button.
    expect(find.byTooltip('Pages'), findsNothing);

    // teardown()'s disconnect leaves panel mode as a side effect.
    await teardown(tester, state);
  });

  testWidgets('add-widget sheet picks a destination page', (tester) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await connectedDemo();
    });

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(
          theme: buildAppTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => AddWidgetSheet(
                      info: TagInfo(name: 'Boxes_Packed', typeName: 'DINT'),
                      state: state,
                      plcId: 'pack',
                      initialToPanel: true,
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    // The panel has two pages: the picker offers both, defaulting to
    // the open page (Line). Choose Packaging instead.
    expect(find.text('PAGE'), findsOneWidget);
    await tester.tap(find.text('Packaging'));
    await tester.pump();
    await tester.tap(find.text('Add to panel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    final added = state.active!.panel.last;
    expect(added.tag, 'Boxes_Packed');
    expect(added.page, 1);

    await teardown(tester, state);
  });
}
