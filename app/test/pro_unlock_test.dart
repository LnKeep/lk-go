/// LineKeeper Pro purchase: entitlement logic against a fake store, and
/// the paywall gate in front of write controls (real PLCs pay, the demo
/// line stays free).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/screens/connect_screen.dart';
import 'package:plc_dashboard/screens/main_shell.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/state/iap_store.dart';
import 'package:plc_dashboard/state/pro_unlock.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

class FakeIapStore implements IapStore {
  final events_ = StreamController<IapEvent>.broadcast();
  String? price = r'$59.99';
  bool available = true;
  int buyCalls = 0;
  int restoreCalls = 0;

  void emit(IapEvent event) => events_.add(event);

  @override
  bool get supported => true;

  @override
  Stream<IapEvent> get events => events_.stream;

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<String?> loadPrice(String productId) async => price;

  @override
  Future<void> buy(String productId) async {
    buyCalls++;
  }

  @override
  Future<void> restore() async {
    restoreCalls++;
  }

  @override
  void dispose() {}
}

ProUnlock makeUnlock(FakeIapStore store) =>
    ProUnlock(store: store, restoreTimeout: const Duration(milliseconds: 50));

void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  group('ProUnlock', () {
    test('loads price and starts locked', () async {
      final unlock = makeUnlock(FakeIapStore());
      await unlock.init();
      expect(unlock.unlocked, false);
      expect(unlock.storeReady, true);
      expect(unlock.price, r'$59.99');
    });

    test('purchase event unlocks and persists', () async {
      final store = FakeIapStore();
      final unlock = makeUnlock(store);
      await unlock.init();
      await unlock.buy();
      expect(store.buyCalls, 1);
      store.emit(
        IapEvent(IapEventKind.purchased, productId: ProUnlock.productId),
      );
      await Future<void>.delayed(Duration.zero);
      expect(unlock.unlocked, true);
      expect(unlock.busy, false);

      // A fresh instance (new launch) sees the cached entitlement even
      // before the store answers.
      final relaunch = makeUnlock(FakeIapStore());
      await relaunch.init();
      expect(relaunch.unlocked, true);
    });

    test('cancel clears busy without unlocking', () async {
      final store = FakeIapStore();
      final unlock = makeUnlock(store);
      await unlock.init();
      await unlock.buy();
      store.emit(const IapEvent(IapEventKind.canceled));
      await Future<void>.delayed(Duration.zero);
      expect(unlock.unlocked, false);
      expect(unlock.busy, false);
      expect(unlock.error, isNull);
    });

    test('store error surfaces as a message', () async {
      final store = FakeIapStore();
      final unlock = makeUnlock(store);
      await unlock.init();
      await unlock.buy();
      store.emit(const IapEvent(IapEventKind.error, message: 'Declined'));
      await Future<void>.delayed(Duration.zero);
      expect(unlock.unlocked, false);
      expect(unlock.error, 'Declined');
    });

    test('product missing from the store blocks the purchase', () async {
      final store = FakeIapStore()..price = null;
      final unlock = makeUnlock(store);
      await unlock.init();
      expect(unlock.storeReady, false);
      await unlock.buy();
      expect(store.buyCalls, 0);
      expect(unlock.error, isNotNull);
    });

    test('restore replays the purchase', () async {
      final store = FakeIapStore();
      final unlock = makeUnlock(store);
      await unlock.init();
      final pending = unlock.restore();
      store.emit(
        IapEvent(IapEventKind.restored, productId: ProUnlock.productId),
      );
      await pending;
      expect(store.restoreCalls, 1);
      expect(unlock.unlocked, true);
    });

    test('restore with no purchases says so', () async {
      final unlock = makeUnlock(FakeIapStore());
      await unlock.init();
      await unlock.restore();
      expect(unlock.unlocked, false);
      expect(unlock.busy, false);
      expect(unlock.restoreFoundNothing, true);
    });
  });

  group('write gate', () {
    testWidgets('real PLC shows the paywall; purchase lets the write through', (
      tester,
    ) async {
      final store = FakeIapStore();
      final state = AppState(
        pro: ProUnlock(store: store, preferences: SharedPreferencesAsync()),
      );
      await state.load();
      await state.acceptWriteDisclaimer();
      await tester.runAsync(() async {
        final demo = state.profiles.firstWhere((p) => p.isDemo);
        await state.connect(demo);
        await Future<void>.delayed(const Duration(milliseconds: 700));
      });
      final demo = state.profiles.firstWhere((p) => p.isDemo);
      // Same live drivers, but presented as NON-demo equipment: the gate
      // must treat it as a real controller.
      state.active = EquipmentProfile(
        id: 'real',
        name: 'Real line',
        plcs: demo.plcs,
        panel: [
          DashboardWidgetConfig(
            id: 't-latch',
            plcId: 'line',
            tag: 'Running',
            kind: WidgetKind.latch,
            label: 'Line power',
          ),
        ],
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
      expect((await driver.read('Running')).value, true);

      // Locked: tapping the button opens the paywall, nothing is written.
      await tester.tap(find.text('LINE POWER'));
      await tester.pumpAndSettle();
      expect(find.text('Unlock LineKeeper Pro'), findsOneWidget);
      expect((await driver.read('Running')).value, true);

      // Buy from the sheet; the purchase lands and the sheet closes.
      await tester.tap(find.textContaining('Unlock Pro'));
      await tester.pump();
      store.emit(
        IapEvent(IapEventKind.purchased, productId: ProUnlock.productId),
      );
      await tester.pumpAndSettle();
      expect(find.text('Unlock LineKeeper Pro'), findsNothing);

      // The press that hit the paywall goes through once unlocked.
      expect((await driver.read('Running')).value, false);

      // And later presses write directly.
      await tester.tap(find.text('LINE POWER'));
      await tester.pump();
      expect((await driver.read('Running')).value, true);

      await tester.runAsync(() async {
        await state.disconnect();
        await Future<void>.delayed(const Duration(milliseconds: 700));
      });
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('demo line writes stay free while locked', (tester) async {
      final state = AppState(
        pro: ProUnlock(
          store: FakeIapStore(),
          preferences: SharedPreferencesAsync(),
        ),
      );
      await state.load();
      await state.acceptWriteDisclaimer();
      await tester.runAsync(() async {
        final demo = state.profiles.firstWhere((p) => p.isDemo);
        await state.connect(demo);
        await Future<void>.delayed(const Duration(milliseconds: 700));
      });
      final demo = state.profiles.firstWhere((p) => p.isDemo);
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
      expect((await driver.read('Running')).value, true);

      await tester.tap(find.text('LINE POWER'));
      await tester.pump();
      expect(find.text('Unlock LineKeeper Pro'), findsNothing);
      expect((await driver.read('Running')).value, false);

      await tester.runAsync(() async {
        await state.disconnect();
        await Future<void>.delayed(const Duration(milliseconds: 700));
      });
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('history gate', () {
    test('locked on real equipment, free on demo, open once owned', () async {
      final store = FakeIapStore();
      final state = AppState(
        pro: ProUnlock(store: store, preferences: SharedPreferencesAsync()),
      );
      await state.load();
      await state.pro.init();

      state.active = EquipmentProfile(
        id: 'real',
        name: 'Real line',
        plcs: [PlcConnection(id: 'p1', name: 'Main', host: '10.0.0.9')],
      );
      expect(state.historyRequiresPro, isTrue);
      expect(state.writesRequirePro, isTrue);

      state.active = state.profiles.firstWhere((p) => p.isDemo);
      expect(state.historyRequiresPro, isFalse);

      state.active = EquipmentProfile(
        id: 'real',
        name: 'Real line',
        plcs: [PlcConnection(id: 'p1', name: 'Main', host: '10.0.0.9')],
      );
      await state.pro.buy();
      store.emit(
        IapEvent(IapEventKind.purchased, productId: ProUnlock.productId),
      );
      await Future<void>.delayed(Duration.zero);
      expect(state.historyRequiresPro, isFalse);
      expect(state.writesRequirePro, isFalse);
    });

    test('entitlement changes notify AppState listeners', () async {
      // The History tab and write gates rebuild off AppState (via
      // AppScope), not off ProUnlock — a restore that only notified
      // ProUnlock left the paywall on screen until an unrelated rebuild.
      final store = FakeIapStore();
      final state = AppState(
        pro: ProUnlock(store: store, preferences: SharedPreferencesAsync()),
      );
      await state.load();
      await state.pro.init();

      var notified = 0;
      state.addListener(() => notified++);
      store.emit(
        IapEvent(IapEventKind.restored, productId: ProUnlock.productId),
      );
      await Future<void>.delayed(Duration.zero);
      expect(state.pro.unlocked, isTrue);
      expect(notified, greaterThan(0));
    });
  });

  group('equipment screen entry', () {
    // App Review (2.1a) requires the purchase and restore to be reachable
    // without a PLC on the network — the lock button on the equipment
    // screen is that path.
    testWidgets('paywall opens from the equipment screen without a PLC', (
      tester,
    ) async {
      final state = AppState(
        pro: ProUnlock(
          store: FakeIapStore(),
          preferences: SharedPreferencesAsync(),
        ),
      );
      await state.load();

      await tester.pumpWidget(
        AppScope(
          state: state,
          child: MaterialApp(
            theme: buildAppTheme(),
            home: const ConnectScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(state.active, isNull);
      await tester.tap(find.byTooltip('LineKeeper Pro'));
      await tester.pumpAndSettle();
      expect(find.text('Unlock LineKeeper Pro'), findsOneWidget);
      expect(find.text('Restore purchase'), findsOneWidget);
    });

    testWidgets('owned purchase shows a confirmation, not the paywall', (
      tester,
    ) async {
      // Same literal as ProUnlock._ownedKey — the historical key existing
      // buyers' entitlement is cached under; it must never change.
      await SharedPreferencesAsync().setBool('writeUnlock.owned.v1', true);
      final state = AppState(
        pro: ProUnlock(
          store: FakeIapStore(),
          preferences: SharedPreferencesAsync(),
        ),
      );
      await state.load();

      await tester.pumpWidget(
        AppScope(
          state: state,
          child: MaterialApp(
            theme: buildAppTheme(),
            home: const ConnectScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('LineKeeper Pro'));
      await tester.pumpAndSettle();
      expect(find.text('LineKeeper Pro is unlocked'), findsOneWidget);
      expect(find.text('Unlock LineKeeper Pro'), findsNothing);

      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.text('LineKeeper Pro is unlocked'), findsNothing);
    });
  });
}
