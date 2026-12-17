// Direct-PLC connections do not change with remote control (contract
// REMOTE_CONTROL_CONTRACT.md §14, "Direct-PLC profiles are unchanged"):
// a profile that talks to its PLC itself, with Pro, writes 1 and 0 through
// its own driver exactly as before — `startHold` / `endHold`,
// `pulseWidget` (1, 600 ms, 0), `writeTag`, `releaseAllHolds` — and never
// calls the remote API, not even next to an LK On source that has it.
//
// The pulse / hold / releaseAllHolds tests of widget_test.dart and the
// serialisation test of lkon_model_test.dart keep guarding the same thing
// from the other side and are not touched by this change.
import 'dart:io';

import 'package:eip_client/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/driver/gateway_driver.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/share/gateway_sync.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/state/tag_cache.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'support/fake_lkon_device.dart';
import 'support/fake_remote_device.dart';
import 'support/lkon_device_routes.dart' show viewerSession;
import 'support/lkon_rig.dart' show realUntil;

/// A PLC that answers every read with `false` and records every write
/// with the time it was made.
class RecordingDriver extends PlcDriver {
  final List<(String, Object, int)> writes = [];
  final Stopwatch clock = Stopwatch()..start();
  bool _connected = false;

  @override
  Future<void> connect() async => _connected = true;

  @override
  Future<void> disconnect() async => _connected = false;

  @override
  bool get isConnected => _connected;

  @override
  Future<PlcValue> read(String address) async =>
      PlcValue(address: address, typeName: 'BOOL', value: false, raw: const []);

  @override
  Future<void> write(String address, Object value) async =>
      writes.add((address, value, clock.elapsedMilliseconds));

  @override
  Future<List<TagInfo>> browse() async => const [];

  /// What was written to [tag], as 1/0 or the value.
  List<Object> values(String tag) => [
    for (final (address, value, _) in writes)
      if (address == tag) value,
  ];
}

DashboardWidgetConfig control(String plcId, String tag, WidgetKind kind) =>
    DashboardWidgetConfig(
      id: 'w-$tag',
      plcId: plcId,
      tag: tag,
      kind: kind,
      label: tag,
    );

void main() {
  late Directory tempDir;
  late AppState state;
  late RecordingDriver plc;

  setUp(() async {
    HttpOverrides.global = null;
    // Pro is owned, as the rig of the LK On tests has it.
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.withData({'writeUnlock.owned.v1': true});
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('remote_direct');
    plc = RecordingDriver();
    state = AppState(
      tagCache: TagCacheStore(rootPathProvider: () async => tempDir.path),
      wakelock: (_) async {},
    );
    await state.load();
    await realUntil(() => state.pro.unlocked, reason: 'the cached Pro unlock');
    await state.acceptWriteDisclaimer();
  });

  tearDown(() async {
    await state.disconnect();
    tempDir.deleteSync(recursive: true);
  });

  /// A direct EtherNet/IP PLC with one control of every writing kind.
  Future<EquipmentProfile> directEquipment() async {
    final profile = await state.addEquipment('Line', 'PLC', '10.0.0.5', 0);
    final id = profile.plcs.single.id;
    profile.widgets.addAll([
      control(id, 'Run_Cmd', WidgetKind.toggle),
      control(id, 'SP', WidgetKind.input),
    ]);
    profile.panel.addAll([
      control(id, 'Start_PB', WidgetKind.pulse),
      control(id, 'Jog', WidgetKind.button),
      control(id, 'Latch', WidgetKind.latch),
    ]);
    state.debugDriverFactory = (_, _) => plc;
    await state.openEquipment(profile);
    await realUntil(() => state.plcLink[id] == true, reason: 'the link');
    return profile;
  }

  test('a direct PLC with Pro: the writes go through its own driver, 1 and '
      '0, exactly as before', () async {
    final profile = await directEquipment();
    final id = profile.plcs.single.id;
    final pulse = profile.panel[0];
    final jog = profile.panel[1];
    final latch = profile.panel[2];
    final toggle = profile.widgets[0];
    final input = profile.widgets[1];

    // Nothing here is view only, and nothing is remote.
    expect(state.writesRequirePro, false);
    for (final config in [pulse, jog, latch, toggle, input]) {
      expect(state.isViewOnly(config), false, reason: config.tag);
      expect(state.remoteCaptionFor(config), isNull, reason: config.tag);
      expect(state.remoteControlFor(config).enabled, true);
    }
    expect(state.canWriteTag('Start_PB', plcId: id), true);
    expect(state.isViewOnlyPlc(id), false);

    // Command pulse: 1, about 600 ms, 0 — two writes from the phone, as
    // always for a direct PLC.
    await state.pulseWidget(pulse);
    expect(plc.values('Start_PB'), [true, false]);
    final gap = plc.writes[1].$3 - plc.writes[0].$3;
    expect(gap, greaterThanOrEqualTo(550));
    expect(gap, lessThan(1500));

    // Hold to run: 1 on press, 0 on release.
    await state.startHold(jog);
    expect(state.isHeld(jog), true);
    expect(plc.values('Jog'), [true]);
    await state.endHold(jog);
    expect(state.isHeld(jog), false);
    expect(plc.values('Jog'), [true, false]);

    // A hold that is still down when the app leaves is written back to 0.
    await state.startHold(jog);
    await state.releaseAllHolds();
    expect(plc.values('Jog'), [true, false, true, false]);
    expect(state.isHeld(jog), false);

    // Switches, latches and numbers: one write each.
    await state.writeWidget(toggle, true);
    await state.writeWidget(latch, true);
    await state.writeWidget(input, 42);
    await state.writeTag(id, 'SP', 7);
    expect(plc.values('Run_Cmd'), [true]);
    expect(plc.values('Latch'), [true]);
    expect(plc.values('SP'), [42, 7]);
  });

  test('direct equipment has no remote control machinery at all', () async {
    final profile = await directEquipment();
    final id = profile.plcs.single.id;
    expect(plc, isNot(isA<GatewayDriver>()));
    expect(state.remoteAccessFor(id), isNull);
    expect(state.remoteSnapshot(id), isNull);
    expect(state.debugRemote, isNull);
    expect(state.remotePolling, false);
    expect(state.holdsRemoteControl, false);
    expect(state.connectedLkOnSources, isEmpty);
  });

  test(
    'next to an LK On source that has remote control, the direct PLC '
    'still writes through its own driver and the device sees no command',
    () async {
      final dev = await FakeLkOnDevice.start();
      addTearDown(dev.close);
      final remote = FakeRemoteDevice(dev)
        ..stateKey = 'remote_state_controlled_you';
      await GatewaySessionStore().write(
        'device:${dev.deviceId}',
        viewerSession(dev),
      );

      final profile = await state.addEquipment(
        'Mixed',
        'Direct',
        '10.0.0.5',
        0,
      );
      await state.addPlc(
        profile,
        'Via LK On',
        dev.host,
        0,
        protocol: 'lkon',
        port: dev.port,
        gatewayKey: 'device:${dev.deviceId}',
      );
      final direct = profile.plcs[0];
      final viaDevice = profile.plcs[1];
      profile.panel.addAll([
        control(direct.id, 'Start_PB', WidgetKind.pulse),
        control(direct.id, 'Jog', WidgetKind.button),
        // The same tag names the device lists as remote functions: bound to
        // the direct PLC they are still direct writes.
        control(direct.id, 'RC_Pulse', WidgetKind.pulse),
        control(direct.id, 'RC_Jog', WidgetKind.button),
      ]);
      state.debugDriverFactory = (_, p) => p.isLkOn
          ? GatewayDriver(p.host, port: p.lkOnPort, gatewayKey: p.gatewayKey)
          : plc;
      await state.openEquipment(profile);
      await realUntil(
        () =>
            state.plcLink[direct.id] == true &&
            state.plcLink[viaDevice.id] == true &&
            state.remoteSnapshot(viaDevice.id) != null,
        reason: 'both links and the device\'s remote state',
      );
      // The LK On side does hold control, so the test has teeth.
      expect(state.remoteSnapshot(viaDevice.id)?.state?.isHolder, true);

      final start = profile.panel[0];
      final jog = profile.panel[1];
      final rcPulse = profile.panel[2];
      final rcJog = profile.panel[3];
      for (final config in [start, jog, rcPulse, rcJog]) {
        expect(state.isViewOnly(config), false, reason: config.tag);
      }
      await state.pulseWidget(start);
      await state.pulseWidget(rcPulse);
      await state.startHold(jog);
      await state.startHold(rcJog);
      await state.releaseAllHolds();
      await state.writeTag(direct.id, 'SP', 5);

      expect(plc.values('Start_PB'), [true, false]);
      expect(plc.values('RC_Pulse'), [true, false]);
      expect(plc.values('Jog'), [true, false]);
      expect(plc.values('RC_Jog'), [true, false]);
      expect(plc.values('SP'), [5]);
      // The device was only ever read: no command, no socket.
      expect([
        for (final r in dev.requests)
          if (r.path.startsWith('/api/remote/') && r.method != 'GET') r.path,
      ], isEmpty);
      expect(dev.count('POST', '/api/write'), 0);
      expect(remote.sockets, isEmpty);
    },
  );
}
