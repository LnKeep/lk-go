// A rig for widget tests of the LK On features that sit on top of the data
// source: a fake device with the alarm and history routes, a session in the
// in-memory store, and an AppState with equipment that reads through the
// device. Mirrors the setup of test/lkon_source_widgets_test.dart.
//
// No wait here is a guess at how long something takes. Every wait returns
// as soon as its condition holds; the durations are failsafes that turn a
// hang into a readable failure. The one thing time cannot be allowed to
// decide is the widget tester's fake clock running ahead of a real socket:
// requests started by widgets run in the fake-async zone with fake
// timeouts (4 s connect, 8 s answer), so the clock is only moved while no
// such request is in flight (see [TrackedLkOnDriver], [advance], [settle]).
import 'dart:async';
import 'dart:io';

import 'package:eip_client/core.dart' show SimulatorDriver, SimulatorVariant;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/driver/gateway_driver.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/screens/main_shell.dart';
import 'package:plc_dashboard/share/gateway_sync.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/state/tag_cache.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'fake_lkon_device.dart';
import 'fake_remote_device.dart';
import 'lkon_device_routes.dart';

/// The preferences key the Pro entitlement is cached under (historical
/// name, see ProUnlock).
const _proOwnedKey = 'writeUnlock.owned.v1';

/// Failsafe for the waits below.
const patience = Duration(seconds: 30);

/// Requests made through the LK On driver's authorised door that are out
/// right now, across the rig's drivers (see [TrackedLkOnDriver]).
int lkOnRequestsInFlight = 0;

/// Lets real sockets make progress. The fake device answers on the real
/// event loop, but the app code under test runs in the widget tester's
/// fake-async zone, which only continues when pumped: alternate real
/// waiting and pumping until [ms] have passed. For "give it a moment" —
/// use [networkUntil] or [settle] when there is something to wait for.
Future<void> network(WidgetTester tester, [int ms = 600]) async {
  for (var waited = 0; waited < ms; waited += 30) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
}

/// Waits (real time, pumping a little fake time per step) until every
/// request made through the authorised door has been answered. A request a
/// widget started this frame is counted already: the driver counts it
/// synchronously at the call.
Future<void> settle(WidgetTester tester) async {
  final clock = Stopwatch()..start();
  while (lkOnRequestsInFlight > 0) {
    if (clock.elapsed > patience) fail('Timed out waiting for requests.');
    await network(tester, 30);
  }
}

/// The frames of a route transition, without settling: a screen that
/// starts a request shows a spinner, and pumpAndSettle would keep pumping
/// (and running the app's request timeouts out on the fake clock) until it
/// is gone.
Future<void> frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

/// Moves the widget tester's clock forward [seconds] in one-second steps.
/// After each step it waits for the requests that step started (a timer
/// tick starts one) to be answered: the app's request timeouts are fake
/// timers, and a clock that runs on while a real socket is still
/// answering would time the request out.
Future<void> advance(WidgetTester tester, int seconds) async {
  for (var i = 0; i < seconds; i++) {
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);
  }
}

/// Like [network], but returns as soon as [condition] holds (checked
/// after every step); fails after [patience].
Future<void> networkUntil(
  WidgetTester tester,
  bool Function() condition, {
  String reason = 'condition',
}) async {
  final clock = Stopwatch()..start();
  while (!condition()) {
    if (clock.elapsed > patience) fail('Timed out waiting for $reason.');
    await network(tester, 60);
  }
}

/// Real-time wait for a condition on app state (no pumping): for
/// AppState-level checks inside [WidgetTester.runAsync].
Future<void> realUntil(
  bool Function() condition, {
  String reason = 'condition',
}) async {
  final clock = Stopwatch()..start();
  while (!condition()) {
    if (clock.elapsed > patience) fail('Timed out waiting for $reason.');
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

/// Real time counted in beats of a poll: completes after [n] ticks of a
/// real periodic timer of [interval], the beats a poll with that interval
/// would have had. For "nothing more arrives" assertions, which no
/// condition can end early: the wait is bounded by the event that would
/// have made the thing happen (the next tick), not by a guessed duration.
/// Call it inside [WidgetTester.runAsync].
Future<void> realTicks(Duration interval, [int n = 2]) {
  final done = Completer<void>();
  var ticks = 0;
  Timer.periodic(interval, (timer) {
    if (++ticks < n) return;
    timer.cancel();
    done.complete();
  });
  return done.future;
}

/// Like [networkUntil], for a widget: returns as soon as [finder] matches
/// something.
Future<void> networkUntilFound(
  WidgetTester tester,
  Finder finder, {
  String? reason,
}) => networkUntil(
  tester,
  () => finder.evaluate().isNotEmpty,
  reason: reason ?? '${finder.describeMatch(Plurality.many)} to appear',
);

/// Like [networkUntil], for a widget: returns as soon as [finder] matches
/// nothing.
Future<void> networkUntilGone(
  WidgetTester tester,
  Finder finder, {
  String? reason,
}) => networkUntil(
  tester,
  () => finder.evaluate().isEmpty,
  reason: reason ?? '${finder.describeMatch(Plurality.many)} to go',
);

class LkOnRig {
  LkOnRig._(
    this.dev,
    this.state,
    this.profile,
    this.tempDir,
    this.remote,
    this.wakelock,
  );

  final FakeLkOnDevice dev;
  final AppState state;
  final EquipmentProfile profile;
  final Directory tempDir;

  /// The remote control side of the device (release 2); null for a device
  /// of release 1, which answers 404 to `/api/remote/state`.
  final FakeRemoteDevice? remote;

  /// Every call of the wakelock stand-in (true: keep the screen awake), in
  /// order: the real plugin never answers in tests.
  final List<bool> wakelock;

  /// The LK On source (the first PLC of the equipment).
  String get plcId => profile.plcs.first.id;

  /// The direct PLC added by `directPlc: true`.
  String get directPlcId => profile.plcs.last.id;

  /// Starts the fake device (with the alarm and history routes), stores
  /// the viewer session, and opens equipment "Packaging line" that reads
  /// through the device. [pro] caches the Pro entitlement. [widgets] are
  /// put on the dashboard, [panel] ones on the panel.
  ///
  /// [session] is what the session store holds for the device: the viewer
  /// session by default, null for "never signed in", or any other session
  /// (an expired token). With [waitForLink] false the call returns once the
  /// equipment is opened, without waiting for the link to come up (for a
  /// source that cannot come up). [viaConnect] opens the equipment through
  /// [AppState.connect] (which waits for the answer, and must get it)
  /// instead of [AppState.openEquipment].
  ///
  /// [remoteState] makes it a device of release 2: the routes of remote
  /// control and its command socket, in that `remote_state_*` example (see
  /// fake_remote_device.dart). Its state is read when the link comes up and
  /// after every command; with [remoteInterval] (an hour by default, i.e.
  /// never during a test) also on a timer.
  ///
  /// HttpOverrides must have been cleared (`HttpOverrides.global = null`)
  /// in the test's setUp.
  static Future<LkOnRig> open(
    WidgetTester tester, {
    bool pro = true,
    String? remoteState,
    Duration remoteInterval = const Duration(hours: 1),
    Duration alarmInterval = const Duration(seconds: 10),
    void Function(FakeLkOnDevice dev)? configure,
    List<DashboardWidgetConfig> Function(LkOnRig rig)? widgets,
    TrackedLkOnDriver Function(FakeLkOnDevice dev)? driver,
    bool directPlc = false,
    List<DashboardWidgetConfig> Function(LkOnRig rig)? panel,
    GatewaySession? Function(FakeLkOnDevice dev) session = viewerSession,
    bool waitForLink = true,
    bool viaConnect = false,
  }) async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.withData({if (pro) _proOwnedKey: true});
    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('lkon_rig');
    addTearDown(() {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    lkOnRequestsInFlight = 0;

    final dev = (await tester.runAsync(FakeLkOnDevice.start))!;
    addTearDown(() => dev.close());
    installAlarmAndHistoryRoutes(dev);
    final remote = remoteState == null
        ? null
        : (FakeRemoteDevice(dev)..stateKey = remoteState);
    configure?.call(dev);
    final stored = session(dev);
    if (stored != null) {
      await tester.runAsync(
        () => GatewaySessionStore().write('device:${dev.deviceId}', stored),
      );
    }

    final wakelock = <bool>[];
    final state = AppState(
      tagCache: TagCacheStore(rootPathProvider: () async => tempDir.path),
      deviceAlarmInterval: alarmInterval,
      remoteInterval: remoteInterval,
      wakelock: (on) async => wakelock.add(on),
    );
    await state.load();
    final profile = await state.addEquipment(
      'Packaging line',
      'Main PLC',
      dev.host,
      0,
      protocol: 'lkon',
      port: dev.port,
      gatewayKey: 'device:${dev.deviceId}',
    );
    // A second PLC the phone talks to directly (the simulator stands in).
    // Built here, not with AppState.addPlc, so that it has a fixed id the
    // tests can name it by (`directPlcId`).
    if (directPlc) {
      profile.plcs.add(
        PlcConnection(id: 'direct-plc', name: 'Direct PLC', host: '10.0.0.9'),
      );
    }
    final rig = LkOnRig._(dev, state, profile, tempDir, remote, wakelock);
    profile.widgets.addAll(widgets?.call(rig) ?? const []);
    profile.panel.addAll(panel?.call(rig) ?? const []);
    // Every LK On driver of a rig is a tracked one (and may hold requests);
    // a direct PLC is the simulator.
    state.debugDriverFactory = (p, plc) => plc.isLkOn
        ? (driver?.call(dev) ??
              TrackedLkOnDriver(
                plc.host,
                port: plc.lkOnPort,
                gatewayKey: plc.gatewayKey,
              ))
        : SimulatorDriver(variant: SimulatorVariant.line);
    await tester.runAsync(() async {
      if (viaConnect) {
        expect(await state.connect(profile), true, reason: 'connect()');
      } else {
        await state.openEquipment(profile);
      }
      if (!waitForLink) return;
      await realUntil(
        () => state.plcLink[rig.plcId] == true,
        reason: 'the LK On link',
      );
    });
    return rig;
  }

  /// MainShell over this rig's state.
  Widget shell() => AppScope(
    state: state,
    child: MaterialApp(theme: buildAppTheme(), home: const MainShell()),
  );

  /// [child] as a screen over this rig's state.
  Widget screen(Widget child) => AppScope(
    state: state,
    child: MaterialApp(theme: buildAppTheme(), home: child),
  );

  /// Closes the session. Requests still out are waited for first, then the
  /// widgets go (nothing starts a request after that), then the fake clock
  /// runs past every request timeout so no timer outlives the test, and
  /// the equipment is disconnected. Nothing here waits a fixed time.
  Future<void> close(WidgetTester tester) async {
    // The remote state poll stops first: the clock run below would start
    // one request per interval.
    state.pauseRemoteControl();
    await settle(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 30));
    await tester.runAsync(state.disconnect);
    await tester.pump();
  }
}

/// Makes the phone tall enough for long lists.
void tallScreen(WidgetTester tester) {
  tester.view.physicalSize = const Size(900, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// A dashboard tile config on [plcId].
DashboardWidgetConfig tile(
  String plcId,
  String tag, {
  WidgetKind kind = WidgetKind.number,
  String? label,
}) => DashboardWidgetConfig(
  id: 'w-$plcId-$tag',
  plcId: plcId,
  tag: tag,
  kind: kind,
  label: label ?? tag,
);

/// The LK On driver of the rig's tests. It counts the requests that go out
/// through the authorised door ([lkOnRequestsInFlight]) — the ones widgets
/// make, in the fake-async zone, with fake timeouts — so a test can keep
/// the fake clock from running ahead of them. With a [holdPrefix] it also
/// holds the requests whose path starts with it, until the test completes
/// the gate (a held request is not counted: it has not gone out).
class TrackedLkOnDriver extends GatewayDriver {
  TrackedLkOnDriver(super.host, {required super.port, super.gatewayKey})
    : holdPrefix = null;

  /// A driver for [dev] that holds the requests under [holdPrefix].
  TrackedLkOnDriver.holding(FakeLkOnDevice dev, {required this.holdPrefix})
    : super(dev.host, port: dev.port, gatewayKey: 'device:${dev.deviceId}');

  final String? holdPrefix;
  final List<Completer<void>> gates = [];

  /// Held requests in flight now, and the most there were at once.
  int held = 0;
  int maxHeld = 0;

  @override
  Future<dynamic> authorizedRequest(
    String method,
    String path, {
    Object? body,
  }) async {
    final prefix = holdPrefix;
    final isHeld = prefix != null && path.startsWith(prefix);
    if (isHeld) {
      held++;
      if (held > maxHeld) maxHeld = held;
      final gate = Completer<void>();
      gates.add(gate);
      await gate.future;
    }
    lkOnRequestsInFlight++;
    try {
      return await super.authorizedRequest(method, path, body: body);
    } finally {
      lkOnRequestsInFlight--;
      if (isHeld) held--;
    }
  }

  /// The commands of remote control (take, release, pulse, set) count the
  /// same way.
  @override
  Future<dynamic> commandRequest(
    String method,
    String path, {
    Object? body,
    Duration? timeout,
  }) async {
    final prefix = holdPrefix;
    final isHeld = prefix != null && path.startsWith(prefix);
    if (isHeld) {
      held++;
      if (held > maxHeld) maxHeld = held;
      final gate = Completer<void>();
      gates.add(gate);
      await gate.future;
    }
    lkOnRequestsInFlight++;
    try {
      return await super.commandRequest(
        method,
        path,
        body: body,
        timeout: timeout,
      );
    } finally {
      lkOnRequestsInFlight--;
      if (isHeld) held--;
    }
  }
}
