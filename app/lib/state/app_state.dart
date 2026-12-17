import 'dart:async';
import 'dart:convert';

import 'package:eip_client/core.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, visibleForTesting;
import 'package:modbus_client/core.dart' show ModbusAddress, ModbusError;
import 'package:s7_client/core.dart' show S7Address;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../driver/driver_factory_stub.dart'
    if (dart.library.io) '../driver/driver_factory_io.dart';
import '../model/models.dart';
import '../model/scan_result.dart';
import '../share/gateway_access.dart';
import '../share/gateway_alarms.dart' show DeviceAlarm;
import '../share/gateway_errors.dart';
import '../share/gateway_remote.dart';
import '../share/profile_share_stub.dart'
    if (dart.library.io) '../share/profile_share_io.dart';
import 'device_history.dart';
import 'device_params_store.dart';
import 'diag_log.dart';
import 'seen_devices.dart';
import 'crash_log.dart';
import 'device_alarm_monitor.dart';
import 'history_recorder.dart';
import 'history_store.dart';
import 'pro_unlock.dart';
import 'remote_monitor.dart';
import 'snapshot.dart';
import 'tag_cache.dart';

class TrendPoint {
  const TrendPoint(this.time, this.value);
  final DateTime time;
  final double value;
}

/// One active alarm line: a set bit of an alarms widget.
class AlarmEntry {
  const AlarmEntry({
    required this.config,
    required this.bit,
    required this.label,
    required this.since,
  });

  final DashboardWidgetConfig config;
  final int bit;

  /// Dictionary text; null = not named yet ("name on fire" material).
  final String? label;

  /// When the bit was first seen on during this session.
  final DateTime? since;
}

/// One journal line: an alarm appeared/cleared, or a status changed.
class AlarmEvent {
  const AlarmEvent({
    required this.time,
    required this.config,
    required this.key,
    required this.text,
    required this.on,
  });

  final DateTime time;
  final DashboardWidgetConfig config;

  /// Dictionary key at event time: bit number or status value.
  final String key;

  /// Human line resolved at event time.
  final String text;

  /// true = appeared, false = cleared, null = status transition.
  final bool? on;
}

/// Single source of truth: saved equipment, the active connections (one
/// per PLC of the equipment), live values and short in-memory trends.
class AppState extends ChangeNotifier {
  AppState({
    SharedPreferencesAsync? preferences,
    ProUnlock? pro,
    TagCacheStore? tagCache,
    HistoryStore? historyStore,
    this.deviceAlarmInterval = const Duration(seconds: 10),
    this.remoteInterval = const Duration(seconds: 1),
    Future<void> Function(bool enable)? wakelock,
  }) : _preferences = preferences ?? SharedPreferencesAsync(),
       _tagCache = tagCache ?? TagCacheStore(),
       historyStore = historyStore ?? HistoryStore(),
       _setWakelock = wakelock ?? _platformWakelock,
       pro =
           pro ??
           ProUnlock(preferences: preferences ?? SharedPreferencesAsync()) {
    // ProUnlock notifies on its own; without this relay the gates reading
    // writesRequirePro/historyRequiresPro through AppScope never rebuild
    // when the entitlement lands (restore, purchase, or the cached-unlock
    // read in pro.init() finishing after the first frame).
    this.pro.addListener(notifyListeners);
  }

  final SharedPreferencesAsync _preferences;
  final TagCacheStore _tagCache;

  /// How often the alarm summary of a connected LK On source is read for
  /// the alarm banner (tests shorten it).
  final Duration deviceAlarmInterval;

  /// How often the remote control state of a connected LK On source is
  /// read (tests change it).
  final Duration remoteInterval;

  /// Keeps the screen awake (or lets it sleep): the wakelock plugin, or a
  /// stand-in in tests, where the platform call never answers.
  final Future<void> Function(bool enable) _setWakelock;

  static Future<void> _platformWakelock(bool enable) =>
      enable ? WakelockPlus.enable() : WakelockPlus.disable();

  /// Machine history on disk — the History tab reads it directly.
  final HistoryStore historyStore;
  HistoryRecorder? _recorder;
  DeviceHistoryService? _deviceHistory;

  /// One-time LineKeeper Pro purchase; gates writes and machine history
  /// on real controllers.
  final ProUnlock pro;
  static const _profilesKeyV1 = 'profiles.v1';
  static const _profilesKey = 'profiles.v2';
  static const _writeDisclaimerKey = 'writeDisclaimerAccepted.v1';
  static const _remoteNameKey = 'remoteControlName.v1';
  static const _demoRevKey = 'demoRev';

  /// Bump to rebuild the built-in demo on installs that saved an older one.
  static const _demoRev = 5;
  static const int _historyLength = 240;

  final List<EquipmentProfile> profiles = [];

  EquipmentProfile? active;
  final Map<String, PlcDriver> _drivers = {};
  final Map<String, TagPoller> _pollers = {};
  final Map<String, StreamSubscription<PollSample>> _subscriptions = {};
  final Set<String> _browsePending = {};

  bool connecting = false;

  /// Per-PLC link state and last error, keyed by [PlcConnection.id].
  final Map<String, bool> plcLink = {};
  final Map<String, String?> plcErrors = {};

  /// PLCs (LK On sources) whose link is down because the device wants a
  /// sign-in: no stored session, or the token was refused or expired.
  final Set<String> _signInNeeded = {};

  /// Records why a PLC's link failed, so the offline strip can offer
  /// "Sign in" when the reason is a missing or refused sign-in.
  void _noteLinkError(String plcId, Object? error) {
    if (needsGatewaySignIn(error)) {
      _signInNeeded.add(plcId);
    } else {
      _signInNeeded.remove(plcId);
    }
  }

  /// LK On sources of the active equipment that are down for want of a
  /// sign-in. Each needs the sign-in sheet, then a reconnect.
  List<PlcConnection> get plcsNeedingSignIn => [
    for (final plc in active?.plcs ?? const <PlcConnection>[])
      if (_signInNeeded.contains(plc.id) && plcLink[plc.id] == false) plc,
  ];

  /// Browsed tags per PLC.
  final Map<String, List<TagInfo>> tagsByPlc = {};

  /// PLCs whose [tagsByPlc] entry came from the disk cache, not a live
  /// browse, and when that cache was saved. A successful browse clears
  /// the flag and refreshes the cache.
  final Set<String> _cachedTagPlcs = {};
  final Map<String, DateTime> tagCacheTimes = {};

  bool tagsFromCache(String plcId) => _cachedTagPlcs.contains(plcId);

  /// Only real EIP browses are worth caching: the simulator browses
  /// instantly, and Modbus/S7 have no browse — their address books
  /// already persist inside the profile.
  bool _cacheable(EquipmentProfile profile, PlcConnection plc) =>
      !profile.isDemo && !plc.isAddressBased;

  /// Live values and trends, keyed by [valueKey] ("plcId/tag").
  final Map<String, PlcValue> latest = {};
  final Map<String, List<TrendPoint>> history = {};

  bool get isConnected => active != null;

  /// The scan/add flow is walkable everywhere: where real sockets are
  /// missing (web) the scan and EtherNet/IP drivers answer from the
  /// demo simulator instead.
  bool get canConnectRealPlc => true;

  /// True when every PLC of the active equipment is answering.
  bool get linkUp => plcLink.isNotEmpty && plcLink.values.every((up) => up);

  /// Names of PLCs that are currently down, for the banner.
  List<String> get downPlcNames => [
    for (final plc in active?.plcs ?? const <PlcConnection>[])
      if (plcLink[plc.id] == false) plc.name,
  ];

  /// One user-presentable error for the banner (first down PLC's).
  String? get connectionError {
    for (final plc in active?.plcs ?? const <PlcConnection>[]) {
      if (plcLink[plc.id] == false) {
        final error = plcErrors[plc.id];
        final prefix = (active?.plcs.length ?? 0) > 1 ? '${plc.name}: ' : '';
        return '$prefix${error ?? 'connection lost'}';
      }
    }
    return null;
  }

  static String valueKey(String plcId, String tag) => '$plcId/$tag';

  /// Value/history lookup for a widget.
  PlcValue? valueFor(DashboardWidgetConfig config) =>
      latest[valueKey(_resolvePlcId(config), config.tag)];
  List<TrendPoint> historyFor(DashboardWidgetConfig config) =>
      history[valueKey(_resolvePlcId(config), config.tag)] ?? const [];

  /// Whether the widget's own PLC is answering (tiles dim per PLC).
  bool plcUpFor(DashboardWidgetConfig config) =>
      plcLink[_resolvePlcId(config)] ?? false;

  String _resolvePlcId(DashboardWidgetConfig config) =>
      active?.plcFor(config)?.id ?? config.plcId;

  /// Host of a PLC id for journal lines; the raw id when unknown.
  String _plcLabel(String plcId) {
    for (final plc in active?.plcs ?? const <PlcConnection>[]) {
      if (plc.id == plcId) return plc.host;
    }
    return plcId;
  }

  /// Multi-protocol network scan (EtherNet/IP + Modbus + S7 + open-port
  /// fingerprints). Also the natural trigger for the iOS Local Network
  /// permission prompt.
  Future<MultiScanResult> scanNetwork() => scanForPlcsMulti();

  /// Streaming scan: stage descriptions and per-device hits as the
  /// sweep runs. Cancelling the subscription aborts the scan.
  Stream<MultiScanUpdate> scanNetworkLive() {
    DiagLog.instance.add('scan', 'network scan started');
    // A new scan may run on a different network — the remembered list
    // from the previous one is stale the moment this sweep starts.
    unawaited(SeenDeviceStore.instance.clear());
    return scanForPlcsMultiLive().map((update) {
      final device = update.device;
      if (device != null) _rememberSeenDevice(device, DateTime.now());
      final done = update.done;
      if (done != null) {
        final found = done.devices.map((d) => d.address).join(', ');
        DiagLog.instance.add(
          'scan',
          'scan done: ${done.devices.length} device(s)'
              '${found.isEmpty ? '' : ' ($found)'}; '
              'local addresses: ${done.localAddresses.join(', ')}',
        );
        final now = DateTime.now();
        for (final device in done.devices) {
          _rememberSeenDevice(device, now);
        }
      }
      return update;
    });
  }

  /// Feeds the remembered list of this scan's devices — offered when
  /// adding another device to the same equipment, so no rescan needed.
  void _rememberSeenDevice(ScanDevice device, DateTime now) {
    final best = device.recommended;
    unawaited(
      SeenDeviceStore.instance.note(
        SeenDevice(
          address: device.address,
          title: device.title,
          lastSeen: now,
          productName: device.productName,
          category: device.category,
          serial: device.serial,
          revision: device.revision,
          protocolId:
              best != null && best.supported && best.protocolId.isNotEmpty
              ? best.protocolId
              : null,
          port: best?.port ?? 0,
          driveMonitor: device.driveMonitor,
          deviceView: device.deviceView,
          memberKind: scanMemberKind(device),
        ),
      ),
    );
  }

  /// How a scanned device joins equipment: PLCs (CIP device type 0x0E,
  /// and everything speaking Modbus/S7) stay PLC connections; drives
  /// with a monitor profile become 'drive' members; anything else
  /// EtherNet/IP identified becomes a generic 'cip' device member.
  static String? scanMemberKind(ScanDevice device) {
    if (device.driveMonitor) return 'drive';
    if (device.deviceView &&
        device.deviceType != null &&
        device.deviceType != 0x0E) {
      return 'cip';
    }
    return null;
  }

  // ---- ids ----

  /// Test seam: the clock new ids are stamped from, so a test can put
  /// two calls into the same millisecond.
  @visibleForTesting
  DateTime Function() debugIdClock = DateTime.now;

  /// A clock-based id none of the siblings in [taken] has:
  /// `<prefix><milliseconds>`, the format saved profiles already use.
  /// The clock alone is not enough — two calls inside one millisecond
  /// get the same number, and a widget bound to the second PLC would
  /// then resolve (and write) to the first — so the number is bumped
  /// until it is free.
  String _freshId(String prefix, Iterable<String> taken) {
    final used = taken.toSet();
    var stamp = debugIdClock().millisecondsSinceEpoch;
    while (used.contains('$prefix$stamp')) {
      stamp++;
    }
    return '$prefix$stamp';
  }

  /// A fresh equipment id, unique among the saved profiles.
  String _freshProfileId() => _freshId('', profiles.map((p) => p.id));

  // ---- attached devices (drives / generic CIP devices) ----

  /// Creates equipment with no PLCs — a home for standalone devices
  /// (a lone drive on the network is still a machine worth a card).
  Future<EquipmentProfile> addEquipmentShell(String name) async {
    final profile = EquipmentProfile(
      id: _freshProfileId(),
      name: name,
      plcs: const [],
    );
    profiles.add(profile);
    await _save();
    notifyListeners();
    return profile;
  }

  /// Adds a non-PLC device to the equipment. [device].id may be empty —
  /// a fresh one is assigned here.
  Future<EquipmentDevice> addDeviceToEquipment(
    EquipmentProfile profile,
    EquipmentDevice device,
  ) async {
    final withId = device.id.isEmpty
        ? EquipmentDevice(
            id: _freshId('dev', profile.devices.map((d) => d.id)),
            name: device.name,
            host: device.host,
            kind: device.kind,
            driveFamily: device.driveFamily,
            productName: device.productName,
            category: device.category,
            serial: device.serial,
            revision: device.revision,
          )
        : device;
    profile.devices.add(withId);
    await _save();
    notifyListeners();
    return withId;
  }

  Future<void> removeDevice(
    EquipmentProfile profile,
    EquipmentDevice device,
  ) async {
    profile.devices.removeWhere((d) => d.id == device.id);
    await _save();
    notifyListeners();
  }

  /// Persists in-place edits of an attached device (name, card kind,
  /// forced drive family).
  Future<void> updateDevice(EquipmentProfile profile) async {
    await _save();
    notifyListeners();
  }

  // ---- profiles ----

  /// Journal of the previous run's uncaught error, shown once on the
  /// connect screen so field crashes can be reported with a stack.
  String? lastCrashReport;

  void dismissCrashReport() {
    lastCrashReport = null;
    notifyListeners();
  }

  Future<void> load() async {
    lastCrashReport = await CrashLog.take();
    unawaited(pro.init());
    _writeDisclaimerAccepted =
        await _preferences.getBool(_writeDisclaimerKey) ?? false;
    _remoteName = await _preferences.getString(_remoteNameKey);
    profiles.clear();

    var raw = await _preferences.getString(_profilesKey);
    raw ??= await _preferences.getString(_profilesKeyV1);
    if (raw != null) {
      try {
        // Profiles are taken as saved. One that carries the same id on
        // two PLCs is not repaired here: the first PLC owns the id (see
        // EquipmentProfile.plcFor) and the stored data stays untouched.
        for (final item in jsonDecode(raw) as List) {
          profiles.add(
            EquipmentProfile.fromJson((item as Map).cast<String, Object?>()),
          );
        }
      } catch (_) {
        // Corrupt store — start clean rather than crash on launch.
        profiles.clear();
      }
    }

    // The built-in demo: create it, and rebuild it when its structure
    // changes between app versions (it gained a second PLC and a panel).
    final demoRev = await _preferences.getInt(_demoRevKey) ?? 0;
    final demoIndex = profiles.indexWhere((p) => p.isDemo);
    if (demoIndex < 0) {
      profiles.insert(0, _defaultDemoProfile());
      await _seedDemoDeviceParams();
    } else if (demoRev < _demoRev) {
      profiles[demoIndex] = _defaultDemoProfile();
      await _seedDemoDeviceParams();
    }
    await _preferences.setInt(_demoRevKey, _demoRev);
    await _save();
    notifyListeners();
  }

  /// The demo scale opens with two mapped parameters, so the generic
  /// device card is not an empty list on first sight; the user can
  /// still add, edit and remove parameters on it.
  Future<void> _seedDemoDeviceParams() =>
      DeviceParamsStore().save('demo-scale', const [
        CipParamSpec(
          name: 'Net weight',
          classCode: 0x0F,
          instance: 1,
          attribute: 1,
          type: 'REAL',
        ),
        CipParamSpec(
          name: 'Filling valve',
          classCode: 0x0F,
          instance: 2,
          attribute: 1,
          type: 'INT',
        ),
      ]);

  EquipmentProfile _defaultDemoProfile() => EquipmentProfile(
    id: 'demo',
    name: 'Demo line',
    isDemo: true,
    plcs: [
      PlcConnection(id: 'line', name: 'Line PLC', host: 'sim:line'),
      PlcConnection(id: 'pack', name: 'Packaging PLC', host: 'sim:packager'),
    ],
    // Attached device cards: a healthy 753 (with a fault memory), a 525
    // tripped on OverVoltage so the decoded fault is always on display,
    // and a generic device card. All simulated ('sim:' hosts).
    devices: [
      EquipmentDevice(
        id: 'demo-drive-run',
        name: 'Conveyor drive',
        host: 'sim:pf753',
        kind: 'drive',
        productName: 'PowerFlex 753',
        category: 'AC drive',
        serial: 'demo-753',
        revision: '11.3',
      ),
      EquipmentDevice(
        id: 'demo-drive-fault',
        name: 'Palletizer drive',
        host: 'sim:pf525',
        kind: 'drive',
        productName: 'PowerFlex 525',
        category: 'AC drive',
        serial: 'demo-525',
        revision: '5.1',
      ),
      EquipmentDevice(
        id: 'demo-scale',
        name: 'Infeed scale',
        host: 'sim:scale',
        kind: 'cip',
        productName: 'Weigh scale module',
        category: 'Generic device',
        serial: 'demo-scale',
        revision: '2.1',
      ),
    ],
    widgets: [
      DashboardWidgetConfig(
        id: 'demo-speed',
        plcId: 'line',
        tag: 'Line_Speed',
        kind: WidgetKind.gauge,
        label: 'Line Speed',
        unit: 'm/min',
        max: 100,
      ),
      DashboardWidgetConfig(
        id: 'demo-state',
        plcId: 'line',
        tag: 'Machine_State',
        kind: WidgetKind.status,
        label: 'Line State',
        messages: {'0': 'STOPPED', '1': 'RUNNING', '2': 'JOG'},
      ),
      DashboardWidgetConfig(
        id: 'demo-alarms',
        plcId: 'pack',
        tag: 'Alarm_Words',
        kind: WidgetKind.alarms,
        label: 'Packager Alarms',
        // Bit 2 (sealer overtemp) is left unnamed on purpose: it fires
        // in waves and demonstrates naming an alarm when it happens.
        messages: {'0': 'Jam detected', '1': 'Packager stopped'},
      ),
      DashboardWidgetConfig(
        id: 'demo-count',
        plcId: 'line',
        tag: 'Part_Count',
        kind: WidgetKind.number,
        label: 'Part Count',
        unit: 'pcs',
      ),
      DashboardWidgetConfig(
        id: 'demo-current',
        plcId: 'line',
        tag: 'Motor_Current',
        kind: WidgetKind.trend,
        label: 'Motor Current',
        unit: 'A',
      ),
      DashboardWidgetConfig(
        id: 'demo-boxes',
        plcId: 'pack',
        tag: 'Boxes_Packed',
        kind: WidgetKind.number,
        label: 'Boxes Packed',
        unit: 'pcs',
      ),
      DashboardWidgetConfig(
        id: 'demo-jam',
        plcId: 'pack',
        tag: 'Jam_Detected',
        kind: WidgetKind.led,
        label: 'Packager Jam',
      ),
      DashboardWidgetConfig(
        id: 'demo-oil',
        plcId: 'line',
        tag: 'Oil_Temperature',
        kind: WidgetKind.trend,
        label: 'Oil Temperature',
        unit: '°C',
      ),
      DashboardWidgetConfig(
        id: 'demo-setpoint',
        plcId: 'line',
        tag: 'Line_Speed_Setpoint',
        kind: WidgetKind.input,
        label: 'Speed Setpoint',
        unit: 'm/min',
        min: 0,
        max: 100,
      ),
    ],
    // Two panel pages, the way a real line splits: line controls where
    // the operator stands, packaging controls by the packager.
    panelPages: ['Line', 'Packaging'],
    panel: [
      DashboardWidgetConfig(
        id: 'panel-start',
        plcId: 'line',
        tag: 'Start_Command',
        kind: WidgetKind.pulse,
        label: 'Start',
        accent: WidgetAccent.green,
      ),
      DashboardWidgetConfig(
        id: 'panel-stop',
        plcId: 'line',
        tag: 'Stop_Command',
        kind: WidgetKind.pulse,
        label: 'Stop',
        accent: WidgetAccent.red,
      ),
      DashboardWidgetConfig(
        id: 'panel-jog',
        plcId: 'line',
        tag: 'Jog_Forward',
        kind: WidgetKind.button,
        label: 'Jog forward',
      ),
      DashboardWidgetConfig(
        id: 'panel-setpoint',
        plcId: 'line',
        tag: 'Line_Speed_Setpoint',
        kind: WidgetKind.input,
        label: 'Speed Setpoint',
        unit: 'm/min',
        min: 0,
        max: 100,
      ),
      DashboardWidgetConfig(
        id: 'panel-running',
        plcId: 'line',
        tag: 'Running',
        kind: WidgetKind.led,
        label: 'Running',
      ),
      DashboardWidgetConfig(
        id: 'panel-jam',
        plcId: 'pack',
        tag: 'Jam_Detected',
        kind: WidgetKind.led,
        label: 'Packager Jam',
        page: 1,
      ),
      DashboardWidgetConfig(
        id: 'panel-reset-jam',
        plcId: 'pack',
        tag: 'Reset_Jam',
        kind: WidgetKind.pulse,
        label: 'Reset Jam',
        accent: WidgetAccent.blue,
        page: 1,
      ),
      DashboardWidgetConfig(
        id: 'panel-pack-running',
        plcId: 'pack',
        tag: 'Packager_Running',
        kind: WidgetKind.led,
        label: 'Packager Running',
        page: 1,
      ),
      DashboardWidgetConfig(
        id: 'panel-boxes',
        plcId: 'pack',
        tag: 'Boxes_Packed',
        kind: WidgetKind.number,
        label: 'Boxes Packed',
        unit: 'pcs',
        page: 1,
      ),
    ],
  );

  Future<EquipmentProfile> addEquipment(
    String name,
    String plcName,
    String host,
    int slot, {
    String protocol = 'eip',
    int port = 0,
    int unitId = 1,
    int rack = 0,
    String? gatewayKey,
  }) async {
    // One number names the equipment and its first PLC; new equipment
    // has no other PLC for that id to collide with.
    final stamp = _freshProfileId();
    final profile = EquipmentProfile(
      id: stamp,
      name: name,
      plcs: [
        PlcConnection(
          id: 'plc$stamp',
          name: plcName,
          host: host,
          slot: slot,
          protocol: protocol,
          port: port,
          unitId: unitId,
          rack: rack,
          gatewayKey: protocol == 'lkon' ? gatewayKey : null,
        ),
      ],
    );
    profiles.add(profile);
    await _save();
    notifyListeners();
    return profile;
  }

  Future<void> addPlc(
    EquipmentProfile profile,
    String name,
    String host,
    int slot, {
    String protocol = 'eip',
    int port = 0,
    int unitId = 1,
    int rack = 0,
    String? gatewayKey,
  }) async {
    profile.plcs.add(
      PlcConnection(
        id: _freshId('plc', profile.plcs.map((p) => p.id)),
        name: name,
        host: host,
        slot: slot,
        protocol: protocol,
        port: port,
        unitId: unitId,
        rack: rack,
        gatewayKey: protocol == 'lkon' ? gatewayKey : null,
      ),
    );
    await _save();
    notifyListeners();
  }

  /// Rewrites a PLC's connection settings in place. The [PlcConnection.id]
  /// never changes, so dashboard and panel widgets stay bound — this is
  /// how a machine reached over WiFi yesterday is reached over a patch
  /// cable (a different IP) today without rebuilding the layouts.
  Future<void> updatePlcConnection(
    EquipmentProfile profile,
    PlcConnection plc, {
    required String name,
    required String host,
    required int slot,
    required String protocol,
    required int port,
    required int unitId,
    String? gatewayKey,
  }) async {
    final newKey = protocol == 'lkon' ? gatewayKey : null;
    // A protocol change invalidates the cached tag list — EtherNet/IP
    // tag names mean nothing to Modbus or S7 addressing. History and
    // the parameter snapshot die with it for the same reason. Pointing
    // an LK On source at another device does the same. A PLC repeating
    // an earlier one's id owns neither — they stay with the first.
    if (profile.ownsId(plc) &&
        (protocol != plc.protocol || newKey != plc.gatewayKey)) {
      unawaited(_tagCache.delete(profile.id, plc.id));
      unawaited(historyStore.delete(profile.id, plc.id));
    }
    plc
      ..name = name
      ..host = host
      ..slot = slot
      ..protocol = protocol
      ..port = port
      ..unitId = unitId
      ..gatewayKey = newKey;
    await _save();
    notifyListeners();
  }

  /// Removes a PLC and every widget bound to it. The last PLC of a piece
  /// of equipment cannot be removed — delete the equipment instead.
  Future<void> removePlc(EquipmentProfile profile, PlcConnection plc) async {
    if (profile.plcs.length <= 1) return;
    // A PLC repeating an earlier one's id never owned the widgets, tag
    // cache or history under that id — they stay with the first.
    final owner = profile.ownsId(plc);
    profile.plcs.remove(plc);
    if (owner) {
      profile.widgets.removeWhere((w) => w.plcId == plc.id);
      profile.panel.removeWhere((w) => w.plcId == plc.id);
      unawaited(_tagCache.delete(profile.id, plc.id));
      unawaited(historyStore.delete(profile.id, plc.id));
    }
    await _save();
    notifyListeners();
  }

  Future<void> renameProfile(EquipmentProfile profile, String name) async {
    profile.name = name;
    await _save();
    notifyListeners();
  }

  Future<void> deleteProfile(EquipmentProfile profile) async {
    profiles.remove(profile);
    unawaited(_tagCache.deleteProfile(profile.id));
    unawaited(historyStore.deleteProfile(profile.id));
    await _save();
    notifyListeners();
  }

  // ---- register map (Modbus address book) ----

  /// The open equipment's PLC with this id — the first one, should a
  /// damaged profile carry the id twice (see EquipmentProfile.plcFor).
  PlcConnection? plcById(String plcId) {
    for (final plc in active?.plcs ?? const <PlcConnection>[]) {
      if (plc.id == plcId) return plc;
    }
    return null;
  }

  /// Adds or replaces a named address and starts polling it.
  Future<void> saveNamedAddress(String plcId, NamedAddress entry) async {
    final plc = plcById(plcId);
    if (plc == null) return;
    plc.addressBook.removeWhere((e) => e.address == entry.address);
    plc.addressBook.add(entry);
    _pollers[plcId]?.addTags([entry.address]);
    await _save();
    notifyListeners();
  }

  Future<void> removeNamedAddress(String plcId, NamedAddress entry) async {
    final plc = plcById(plcId);
    if (plc == null) return;
    plc.addressBook.remove(entry);
    await _save();
    notifyListeners();
  }

  /// Flips the 32-bit word order of a Modbus connection — applied to
  /// the live driver immediately so the address screen's preview
  /// reacts, and persisted with the profile.
  Future<void> setWordSwap(String plcId, bool swapWords) async {
    final plc = plcById(plcId);
    if (plc == null || plc.swapWords == swapWords) return;
    plc.swapWords = swapWords;
    final driver = _drivers[plcId];
    if (driver != null) applyWordSwap(driver, swapWords);
    await _save();
    notifyListeners();
  }

  // ---- diagnostics ----

  /// True when the platform can hand a diagnostics report to the share
  /// sheet (everything but the web demo).
  bool get canShareDiagnostics => supportsProfileFiles;

  /// Exports the session journal through the system share sheet
  /// (mail, messengers, Files). The app never uploads it by itself.
  /// [origin] is the tapped button's global rect — iOS requires a
  /// non-zero share anchor and iPad points its popover at it.
  Future<void> shareDiagnostics({Rect? origin}) {
    final profile = active;
    final header = StringBuffer()
      ..writeln('LineKeeper diagnostics report')
      ..writeln('exported: ${DateTime.now().toIso8601String()}');
    if (profile != null) {
      header.writeln('equipment: ${profile.name}');
      for (final plc in profile.plcs) {
        header.writeln(
          '  ${plc.name}: ${plc.host} (${plc.protocol}, slot ${plc.slot}) '
          '— link ${plcLink[plc.id] == true ? 'up' : 'down'}',
        );
      }
    }
    return shareDiagnosticsFile(
      'linekeeper-diagnostics.txt',
      DiagLog.instance.export(header: header.toString()),
      origin: origin,
    );
  }

  // ---- profile files ----

  bool get canUseProfileFiles => supportsProfileFiles;

  /// Opens the system share sheet with the profile as a JSON file.
  Future<void> exportProfile(EquipmentProfile profile) {
    final safeName = profile.name
        .replaceAll(RegExp(r'[^A-Za-z0-9 _-]'), '')
        .trim()
        .replaceAll(' ', '_');
    final fileName =
        '${safeName.isEmpty ? 'equipment' : safeName}.plcdash.json';
    return shareProfileFile(fileName, profileToShareJson(profile));
  }

  /// Lets the user pick a profile file; returns the imported profile,
  /// or null when the picker was cancelled.
  /// Throws [FormatException] for files that are not profiles.
  Future<EquipmentProfile?> importProfileFromFile() async {
    final text = await pickProfileFile();
    if (text == null) return null;
    return importProfileFromText(text);
  }

  /// Adds a profile parsed from a shared document — a picked file or an
  /// import link. Throws [FormatException] for text that is not a profile.
  Future<EquipmentProfile> importProfileFromText(String text) async {
    final parsed = profileFromShareJson(text);
    final imported = EquipmentProfile(
      // Fresh identity: ids must stay unique even when the same file is
      // imported twice or came from this very phone.
      id: _freshProfileId(),
      name: parsed.name,
      plcs: parsed.plcs,
      widgets: parsed.widgets,
      panel: parsed.panel,
      dashboardPages: parsed.dashboardPages,
      panelPages: parsed.panelPages,
    );
    profiles.add(imported);
    await _save();
    notifyListeners();
    return imported;
  }

  /// Adds a profile assembled in code (e.g. dashboards pulled from a
  /// LineKeeper gateway) under a fresh identity, same rules as an import.
  Future<EquipmentProfile> addAssembledProfile(EquipmentProfile parsed) async {
    final imported = EquipmentProfile(
      id: _freshProfileId(),
      name: parsed.name,
      plcs: parsed.plcs,
      widgets: parsed.widgets,
      panel: parsed.panel,
      dashboardPages: parsed.dashboardPages,
      panelPages: parsed.panelPages,
    );
    profiles.add(imported);
    await _save();
    notifyListeners();
    return imported;
  }

  Future<void> _save() async {
    await _preferences.setString(
      _profilesKey,
      jsonEncode([for (final p in profiles) p.toJson()]),
    );
  }

  // ---- connection ----

  /// Test seam: lets AppState tests hand a [SimulatorDriver] to a
  /// non-demo profile, exercising the real cache/connect paths without
  /// a controller on the network.
  @visibleForTesting
  PlcDriver Function(EquipmentProfile profile, PlcConnection plc)?
  debugDriverFactory;

  PlcDriver _createDriver(EquipmentProfile profile, PlcConnection plc) {
    final debugFactory = debugDriverFactory;
    if (debugFactory != null) return debugFactory(profile, plc);
    if (profile.isDemo) {
      return SimulatorDriver(
        variant: plc.host == 'sim:packager'
            ? SimulatorVariant.packager
            : SimulatorVariant.line,
      );
    }
    return createPlcDriver(plc);
  }

  /// Loads the cached tag list of one PLC into [tagsByPlc]; empty list
  /// when there is none.
  Future<void> _loadCachedTags(
    EquipmentProfile profile,
    PlcConnection plc,
  ) async {
    final cached = _cacheable(profile, plc)
        ? await _tagCache.read(profile.id, plc.id)
        : null;
    tagsByPlc[plc.id] = cached?.tags ?? [];
    if (cached != null) {
      _cachedTagPlcs.add(plc.id);
      tagCacheTimes[plc.id] = cached.savedAt;
    }
  }

  /// Connects every PLC of the equipment. Succeeds when at least one
  /// answers; the rest keep reconnecting in their poll loops and are
  /// reported through [plcLink]/[connectionError].
  Future<bool> connect(EquipmentProfile profile) async {
    await disconnect();
    DiagLog.instance.add(
      'conn',
      'connect "${profile.name}" (${profile.plcs.length} PLC(s))',
    );
    connecting = true;
    notifyListeners();
    try {
      var anyUp = false;
      // A PLC repeating an earlier one's id is left out: the first owns
      // the id, and a second driver under it would take over its widgets.
      final plcs = profile.plcs.where(profile.ownsId).toList();
      await Future.wait([
        for (final plc in plcs)
          () async {
            final driver = _createDriver(profile, plc);
            _drivers[plc.id] = driver;
            await _loadCachedTags(profile, plc);
            try {
              await driver.connect();
              // A cached list makes the connect instant — the fresh
              // browse runs in the background once polling is up.
              if (!tagsFromCache(plc.id)) {
                tagsByPlc[plc.id] = await driver.browse();
                if (_cacheable(profile, plc)) {
                  unawaited(
                    _tagCache.write(profile.id, plc.id, tagsByPlc[plc.id]!),
                  );
                }
              }
              plcLink[plc.id] = true;
              plcErrors[plc.id] = null;
              _signInNeeded.remove(plc.id);
              anyUp = true;
              DiagLog.instance.add(
                'conn',
                '${plc.host} (${plc.protocol}) connected, '
                    '${tagsByPlc[plc.id]?.length ?? 0} tags',
              );
            } catch (error) {
              plcLink[plc.id] = false;
              plcErrors[plc.id] = friendlyError(error);
              _noteLinkError(plc.id, error);
              DiagLog.instance.add(
                'conn',
                '${plc.host} (${plc.protocol}) FAILED — '
                    '${friendlyError(error)}',
              );
            }
          }(),
      ]);
      if (!anyUp) {
        final firstError = profile.plcs.isEmpty
            ? 'This equipment has no PLCs yet.'
            : plcErrors[profile.plcs.first.id];
        await _teardown();
        _lastConnectError = firstError;
        return false;
      }
      active = profile;
      dashboardPage = 0;
      panelPage = 0;
      _startRecorder(profile);
      for (final plc in plcs) {
        _startPolling(profile, plc);
        // Replace a cached list with a live browse (and refresh the
        // cache) as soon as the PLC answers.
        if (tagsFromCache(plc.id) && (plcLink[plc.id] ?? false)) {
          unawaited(_browseLater(plc.id));
        }
      }
      _startDeviceAlarms(profile);
      _startRemote(profile);
      return true;
    } finally {
      connecting = false;
      notifyListeners();
    }
  }

  /// Opens the equipment immediately, without waiting for any PLC — the
  /// user's choice: connection happens in the background. Cached tag
  /// lists fill the browser meanwhile; each poll cycle reconnects on
  /// its own, so a PLC coming online later brings its link dot up and
  /// triggers a live browse with no further action.
  Future<void> openEquipment(EquipmentProfile profile) async {
    await disconnect();
    DiagLog.instance.add(
      'conn',
      'open "${profile.name}" — connecting in background',
    );
    connecting = true;
    notifyListeners();
    try {
      // Same rule as in [connect]: the first PLC with an id owns it.
      final plcs = profile.plcs.where(profile.ownsId).toList();
      for (final plc in plcs) {
        _drivers[plc.id] = _createDriver(profile, plc);
        plcLink[plc.id] = false;
        plcErrors[plc.id] = null;
        await _loadCachedTags(profile, plc);
      }
      active = profile;
      dashboardPage = 0;
      panelPage = 0;
      _startRecorder(profile);
      for (final plc in plcs) {
        _startPolling(profile, plc);
      }
      _startDeviceAlarms(profile);
      _startRemote(profile);
    } finally {
      connecting = false;
      notifyListeners();
    }
  }

  /// Asks the pollers for an immediate reconnect attempt — the banner's
  /// "Reconnect now" button. The pollers already retry every cycle;
  /// this only cuts the current wait short.
  void retryConnections() {
    DiagLog.instance.add('conn', 'manual reconnect requested');
    for (final poller in _pollers.values) {
      poller.kick();
    }
  }

  /// Error of the last failed [connect] attempt (all PLCs down).
  String? get lastConnectError => _lastConnectError;
  String? _lastConnectError;

  Future<void> disconnect() async {
    if (active != null) {
      DiagLog.instance.add('conn', 'disconnect "${active!.name}"');
    }
    await setPanelMode(false);
    await releaseAllHolds();
    await _releaseRemoteControlOnClose();
    await _teardown();
    active = null;
    notifyListeners();
  }

  Future<void> _teardown() async {
    _deviceAlarms?.stop();
    _deviceAlarms = null;
    _remote?.stop();
    _remote = null;
    _remoteHolds.clear();
    _remoteBusy.clear();
    _pulses.clear();
    _syncWakelock();
    // Device pollers first: they feed the recorder disposed below.
    final deviceHistory = _deviceHistory;
    _deviceHistory = null;
    if (deviceHistory != null) await deviceHistory.dispose();
    _deviceHistoryKeys = {};
    final recorder = _recorder;
    _recorder = null;
    if (recorder != null) await recorder.dispose();
    for (final sub in _subscriptions.values) {
      await sub.cancel();
    }
    _subscriptions.clear();
    for (final poller in _pollers.values) {
      await poller.dispose();
    }
    _pollers.clear();
    for (final driver in _drivers.values) {
      try {
        await driver.disconnect();
      } catch (_) {}
    }
    _drivers.clear();
    _browsePending.clear();
    _snapshotChecked.clear();
    plcLink.clear();
    plcErrors.clear();
    _signInNeeded.clear();
    tagsByPlc.clear();
    _cachedTagPlcs.clear();
    tagCacheTimes.clear();
    latest.clear();
    history.clear();
    alarmJournal.clear();
    _alarmSince.clear();
    _lastAlarmBits.clear();
    _lastStatusValues.clear();
  }

  // ---- alarms of LK On sources ----

  DeviceAlarmMonitor? _deviceAlarms;

  /// The authorised door to the LK On device behind [plcId]; null when the
  /// PLC is not an LK On source or has no driver. It may be down — see
  /// [connectedLkOnSources] for the ones that answer.
  GatewayAccess? lkOnAccessFor(String plcId) {
    if (!(plcById(plcId)?.isLkOn ?? false)) return null;
    final driver = _drivers[plcId];
    return driver is GatewayAccess ? driver as GatewayAccess : null;
  }

  /// LK On sources of the open equipment whose link is up. Empty for
  /// equipment that uses only direct PLC connections.
  List<PlcConnection> get connectedLkOnSources => [
    for (final plc in active?.plcs ?? const <PlcConnection>[])
      if (plc.isLkOn &&
          plcLink[plc.id] == true &&
          (lkOnAccessFor(plc.id)?.isConnected ?? false))
        plc,
  ];

  /// Starts reading the device alarm summary when the equipment has an LK
  /// On source; direct-PLC equipment never starts anything.
  void _startDeviceAlarms(EquipmentProfile profile) {
    if (!profile.plcs.any((plc) => plc.isLkOn)) return;
    _deviceAlarms = DeviceAlarmMonitor(
      interval: deviceAlarmInterval,
      sources: () => {
        for (final plc in connectedLkOnSources) plc.id: lkOnAccessFor(plc.id)!,
      },
      onChanged: notifyListeners,
    )..start();
  }

  /// The app went to the background: the device alarm poll waits.
  void pauseDeviceAlarms() => _deviceAlarms?.pause();

  /// The app is back in front: the device alarm poll continues.
  void resumeDeviceAlarms() => _deviceAlarms?.resume();

  /// The app went to the background: the remote control state is not read
  /// until it is back. Holds are released by [releaseAllHolds]; control
  /// itself is kept on the device.
  void pauseRemoteControl() => _remote?.pause();

  /// The app is back in front: the remote control state is read at once.
  void resumeRemoteControl() => _remote?.resume();

  /// True while the device alarm summary is being polled.
  @visibleForTesting
  bool get deviceAlarmsPolling => _deviceAlarms?.isPolling ?? false;

  /// The running device alarm monitor, for tests that must know when its
  /// last request is over (it is gone after a disconnect).
  @visibleForTesting
  DeviceAlarmMonitor? get debugDeviceAlarms => _deviceAlarms;

  /// Alarms that are on at the connected LK On devices (their own rules,
  /// not the app's alarm words).
  int get deviceAlarmCount => _deviceAlarms?.activeCount ?? 0;

  /// The newest alarm that is on at a device, for the banner text.
  DeviceAlarm? get deviceAlarmHeadline => _deviceAlarms?.headline;

  /// Every alarm that is on: the app's own and the devices'. Drives the
  /// banner and the Alarms badge.
  int get alarmCount => activeAlarms.length + deviceAlarmCount;

  // ---- remote control through LK On sources (contract §14) ----

  RemoteMonitor? _remote;

  /// Holds of this phone by `plcId/tag`: the one pressed now, or the last
  /// one with how it ended.
  final Map<String, RemoteHold> _remoteHolds = {};

  /// LK On sources with a command of this phone still running.
  final Set<String> _remoteBusy = {};

  /// Pulses on their way, by PLC id: what the countdown shows while the
  /// device warns the people at the machine.
  final Map<String, RemotePulseProgress> _pulses = {};

  String? _remoteName;
  bool _wakelockOn = false;

  /// The name shown on the machine's screen when this phone takes
  /// control; asked once, kept on the phone.
  String? get remoteControlName => _remoteName;

  Future<void> setRemoteControlName(String name) async {
    _remoteName = name.trim().isEmpty ? null : name.trim();
    if (_remoteName == null) {
      await _preferences.remove(_remoteNameKey);
    } else {
      await _preferences.setString(_remoteNameKey, _remoteName!);
    }
    notifyListeners();
  }

  /// What the device behind [plcId] lets this phone do remotely; null for
  /// a PLC that is not an LK On source or has no driver yet.
  RemoteAccess? remoteAccessFor(String plcId) {
    if (!(plcById(plcId)?.isLkOn ?? false)) return null;
    final driver = _drivers[plcId];
    return driver is RemoteAccess ? driver as RemoteAccess : null;
  }

  /// The last answer of the device behind [plcId] about remote control:
  /// null before the first (and while the link is down).
  RemoteSnapshot? remoteSnapshot(String plcId) => _remote?.snapshotOf(plcId);

  /// True while the remote state of the sources is being polled.
  @visibleForTesting
  bool get remotePolling => _remote?.isPolling ?? false;

  /// The running monitor, for tests that must know when its last request
  /// is over (it is gone after a disconnect).
  @visibleForTesting
  RemoteMonitor? get debugRemote => _remote;

  /// True while a screen should stay awake for this phone's sake: panel
  /// mode, or it holds remote control of a machine.
  bool get holdsRemoteControl => _remote?.holdsControl ?? false;

  void _startRemote(EquipmentProfile profile) {
    if (!profile.plcs.any((plc) => plc.isLkOn)) return;
    _remote = RemoteMonitor(
      interval: remoteInterval,
      sources: () => {
        for (final plc in connectedLkOnSources)
          if (remoteAccessFor(plc.id) != null) plc.id: remoteAccessFor(plc.id)!,
      },
      onChanged: _remoteChanged,
    )..start();
  }

  void _remoteChanged() {
    // Not the holder any more (the window ended, the key went to LOCAL,
    // somebody else holds control, the link dropped): nothing of this
    // phone may stay held, and the socket goes.
    for (final plc in active?.plcs ?? const <PlcConnection>[]) {
      if (plc.isLkOn && !(remoteSnapshot(plc.id)?.state?.isHolder ?? false)) {
        unawaited(remoteAccessFor(plc.id)?.releaseHolds());
      }
    }
    _syncWakelock();
    notifyListeners();
  }

  /// The screen stays awake while panel mode is on or this phone holds
  /// remote control.
  void _syncWakelock() {
    final want = _panelMode || holdsRemoteControl;
    if (want == _wakelockOn) return;
    _wakelockOn = want;
    // Best effort: a platform without the plugin must not break logic.
    unawaited(_setWakelock(want).catchError((Object _) {}));
  }

  /// Ends control on every LK On source this phone holds when the
  /// equipment is closed, so nobody else is locked out until the window
  /// ends. Best effort: the device ends it with the window anyway.
  Future<void> _releaseRemoteControlOnClose() async {
    for (final plc in active?.plcs ?? const <PlcConnection>[]) {
      if (!(remoteSnapshot(plc.id)?.state?.isHolder ?? false)) continue;
      try {
        await remoteAccessFor(
          plc.id,
        )?.release().timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
  }

  /// The enabling rules of §14 for [config] (a control of an LK On
  /// source). For any other source, or a widget that does not write, it is
  /// enabled with no caption.
  RemoteControlCheck remoteControlFor(DashboardWidgetConfig config) {
    final plcId = _resolvePlcId(config);
    if (!(plcById(plcId)?.isLkOn ?? false) || !config.kind.writes) {
      return const RemoteControlCheck.enabled(null);
    }
    return _remoteCheck(plcId, config.kind, config.tag);
  }

  RemoteControlCheck _remoteCheck(String plcId, WidgetKind kind, String tag) {
    final snapshot = remoteSnapshot(plcId);
    // The pressed control itself is not "busy"; any other is, while a
    // command of this phone runs.
    final pressed = _remoteHolds[valueKey(plcId, tag)]?.isPressed ?? false;
    final other = _remoteHolds.entries.any(
      (e) => e.key.startsWith('$plcId/') && e.value.isPressed,
    );
    return checkRemoteControl(
      supported: snapshot?.supported,
      state: snapshot?.state,
      kind: kind,
      tag: tag,
      busy: _remoteBusy.contains(plcId) || (other && !pressed),
    );
  }

  /// The caption under a control that cannot send now; null when it can,
  /// and for sources that are not LK On.
  String? remoteCaptionFor(DashboardWidgetConfig config) {
    final check = remoteControlFor(config);
    return check.enabled ? null : check.caption;
  }

  /// What the pressed (or just released) hold-to-run control says next to
  /// itself: the motion warning, "Link lost — released", …
  String? remoteHoldNote(DashboardWidgetConfig config) =>
      _remoteHolds[valueKey(_resolvePlcId(config), config.tag)]?.note;

  /// The motion warning a pulse is waiting out, for the countdown line.
  RemotePulseProgress? remotePulseFor(String plcId) => _pulses[plcId];

  /// The function [plcId]'s device lists for [tag], if any.
  RemoteFunction? remoteFunctionFor(String plcId, String tag) =>
      remoteSnapshot(plcId)?.state?.functionFor(tag);

  /// Whether the tag browser may offer a widget of [kind] for [tag] on
  /// [plcId]: for an LK On source only a kind that fits what the device
  /// made of the tag; for every other source, always.
  bool remoteKindAllowed(String? plcId, String tag, WidgetKind kind) {
    if (plcId == null || !(plcById(plcId)?.isLkOn ?? false)) return true;
    final function = remoteFunctionFor(plcId, tag);
    return function != null && remoteKindFits(kind, function);
  }

  /// Why the tag browser offers no switch, button or input for [tag] on an
  /// LK On source; null for other sources or when something is offered.
  String? remoteWriteHint(String plcId, String tag) {
    if (!(plcById(plcId)?.isLkOn ?? false)) return null;
    final snapshot = remoteSnapshot(plcId);
    if (snapshot == null) return RemoteCaptions.checking;
    if (!snapshot.supported) return RemoteCaptions.updateDevice;
    final state = snapshot.state!;
    if (!state.configured) return RemoteCaptions.notConfigured;
    return state.functionFor(tag) == null ? RemoteCaptions.notListed : null;
  }

  /// Takes remote control of the machine behind [plcId] with the stored
  /// name. Needs Pro; the device decides the rest. Throws with the
  /// caption a refusal comes with.
  Future<void> takeRemoteControl(String plcId) async {
    _requireProForRemote();
    final access = remoteAccessFor(plcId);
    final name = _remoteName;
    if (access == null) throw Exception(RemoteCaptions.checking);
    if (name == null || name.isEmpty) {
      throw Exception('Enter your name first.');
    }
    await _remoteCommand(plcId, 'take control', () => access.take(name));
  }

  /// Ends this phone's control: every hold first, then the device.
  Future<void> releaseRemoteControl(String plcId) async {
    final access = remoteAccessFor(plcId);
    if (access == null) return;
    await _remoteCommand(plcId, 'release control', access.release);
  }

  void _requireProForRemote() {
    if (writesRequirePro) {
      throw Exception('Controlling a machine needs LineKeeper Pro.');
    }
  }

  /// Runs one command through the device: its refusals come back as
  /// [Exception]s with the caption (§11.2, I5), the monitor reads the
  /// state again afterwards, and the screens redraw around it.
  Future<T> _remoteCommand<T>(
    String plcId,
    String what,
    Future<T> Function() run, {
    bool busy = false,
  }) async {
    if (busy) _remoteBusy.add(plcId);
    if (busy) notifyListeners();
    final clock = Stopwatch()..start();
    try {
      final result = await run();
      DiagLog.instance.add(
        'remote',
        'OK ${_plcLabel(plcId)}: $what in ${clock.elapsedMilliseconds} ms',
      );
      return result;
    } on RemoteRefusal catch (e) {
      DiagLog.instance.add(
        'remote',
        'REFUSED ${_plcLabel(plcId)}: $what — ${e.code}',
      );
      throw Exception(e.caption);
    } on UnsupportedError catch (e) {
      DiagLog.instance.add(
        'remote',
        'REFUSED ${_plcLabel(plcId)}: $what — ${e.message}',
      );
      throw Exception(e.message);
    } catch (error) {
      DiagLog.instance.add(
        'remote',
        'FAIL ${_plcLabel(plcId)}: $what after '
            '${clock.elapsedMilliseconds} ms — ${friendlyError(error)}',
      );
      throw Exception(friendlyError(error));
    } finally {
      if (busy) _remoteBusy.remove(plcId);
      notifyListeners();
      unawaited(_remote?.refresh());
    }
  }

  /// A setpoint through the device; see [writeTag].
  Future<void> _remoteSet(String plcId, String tag, Object value) async {
    final check = _remoteCheck(
      plcId,
      value is bool ? WidgetKind.toggle : WidgetKind.input,
      tag,
    );
    if (!check.enabled) {
      DiagLog.instance.add(
        'write',
        'REFUSED ${_plcLabel(plcId)}: $tag <= $value — ${check.caption}',
      );
      throw Exception(check.caption);
    }
    _requireProForRemote();
    final access = remoteAccessFor(plcId);
    if (access == null) throw Exception(RemoteCaptions.checking);
    await _remoteCommand(
      plcId,
      'set $tag <= $value',
      () => access.setValue(tag, value),
      busy: true,
    );
  }

  /// One pulse through the device: exactly one request, which returns when
  /// the device is done (it waits out the motion warning first).
  Future<void> _remotePulse(
    DashboardWidgetConfig config,
    RemoteFunction function,
  ) async {
    final plcId = _resolvePlcId(config);
    _requireProForRemote();
    final access = remoteAccessFor(plcId);
    if (access == null) throw Exception(RemoteCaptions.checking);
    final state = remoteSnapshot(plcId)?.state;
    _pulses[plcId] = RemotePulseProgress(
      label: function.label,
      warnSeconds: state != null && state.warningDue ? state.warningSeconds : 0,
    );
    try {
      final result = await _remoteCommand(
        plcId,
        'pulse ${config.tag}',
        () => access.pulse(config.tag),
        busy: true,
      );
      // The key, the window or the holder cut it short: the device says so
      // with a 200 and `ended_early`. That is not a completed pulse; the
      // control is idle again and the user is told why.
      final early = result.endedEarly;
      if (early != null) {
        DiagLog.instance.add(
          'remote',
          'pulse ${_plcLabel(plcId)}: ${config.tag} ended early — $early',
        );
        throw Exception(remoteEndedEarlyCaption(early));
      }
    } finally {
      _pulses.remove(plcId);
      notifyListeners();
    }
  }

  /// Finger down on a hold-to-run control of an LK On source: a hold over
  /// the command socket, or one pulse for a pulse function.
  Future<void> _remoteStartHold(DashboardWidgetConfig config) async {
    final plcId = _resolvePlcId(config);
    final check = remoteControlFor(config);
    if (!check.enabled) throw Exception(check.caption);
    final function = check.function!;
    if (function.isPulse) return _remotePulse(config, function);
    _requireProForRemote();
    final access = remoteAccessFor(plcId);
    if (access == null) throw Exception(RemoteCaptions.checking);
    final key = valueKey(plcId, config.tag);
    final RemoteHold hold;
    try {
      hold = access.holdStart(config.tag, label: function.label);
    } on UnsupportedError catch (e) {
      throw Exception(e.message);
    }
    _remoteHolds.remove(key)?.removeListener(notifyListeners);
    _remoteHolds[key] = hold;
    hold.addListener(notifyListeners);
    DiagLog.instance.add(
      'remote',
      'hold ${_plcLabel(plcId)}: ${config.tag} pressed',
    );
    notifyListeners();
  }

  /// Finger up on an LK On hold-to-run control.
  void _remoteEndHold(DashboardWidgetConfig config) {
    final key = valueKey(_resolvePlcId(config), config.tag);
    final hold = _remoteHolds[key];
    if (hold == null || !hold.isPressed) {
      DiagLog.instance.add(
        'hold',
        'release on ${config.tag} ignored — no press was registered',
      );
      return;
    }
    hold.end();
    notifyListeners();
  }

  /// Releases the holds of every LK On source (and closes its socket).
  Future<void> _releaseRemoteHolds() async {
    for (final plc in active?.plcs ?? const <PlcConnection>[]) {
      if (!plc.isLkOn) continue;
      try {
        await remoteAccessFor(plc.id)?.releaseHolds();
      } catch (error) {
        DiagLog.instance.add(
          'hold',
          'release of the holds on ${plc.host} failed and was swallowed — '
              'the device releases when the link closes: $error',
        );
      }
    }
  }

  void _startPolling(EquipmentProfile profile, PlcConnection plc) {
    final driver = _drivers[plc.id];
    if (driver == null) return;
    final poller = TagPoller(
      driver,
      interval: const Duration(milliseconds: 500),
    );
    poller.addTags(_tagsToPoll(profile, plc));
    _subscriptions[plc.id] = poller.stream.listen(
      (sample) => _onSample(plc.id, sample),
    );
    poller.start();
    _pollers[plc.id] = poller;
  }

  /// All widget tags of this PLC always; browsed tags too while small.
  /// Register-addressed PLCs have no browse — their named address book
  /// polls instead, so the address screen shows live values.
  List<String> _tagsToPoll(EquipmentProfile profile, PlcConnection plc) {
    final wanted = <String>{
      for (final w in profile.widgets)
        if (profile.plcFor(w)?.id == plc.id)
          ...(w.kind.usesBitElements ? bitSourceAddresses(plc.id, w) : [w.tag]),
      for (final w in profile.panel)
        if (profile.plcFor(w)?.id == plc.id)
          ...(w.kind.usesBitElements ? bitSourceAddresses(plc.id, w) : [w.tag]),
      for (final entry in plc.addressBook) entry.address,
    };
    final browsed = tagsByPlc[plc.id] ?? const [];
    if (browsed.length <= 30) {
      wanted.addAll(browsed.where((t) => !t.isStructure).map((t) => t.name));
    }
    return wanted.toList();
  }

  /// Starts polling extra addresses on a connected PLC — used when a
  /// structure tag is expanded so its members show live values.
  void watchTags(String plcId, Iterable<String> addresses) {
    _pollers[plcId]?.addTags(addresses.toList());
  }

  // ---- machine history ----

  /// History keys of the open machine's devices, discovered as their
  /// pollers produce readings; merged into the recorder's tracked set.
  Map<String, double?> _deviceHistoryKeys = {};

  void _startRecorder(EquipmentProfile profile) {
    _deviceHistoryKeys = {};
    final recorder = HistoryRecorder(historyStore, profile.id)
      ..setTracked(_historyDeadbands(profile));
    _recorder = recorder;
    _deviceHistory = DeviceHistoryService(
      recorder: recorder,
      onKeysChanged: (keys) {
        _deviceHistoryKeys = keys;
        _refreshRecorderTracked();
      },
    )..start(profile);
  }

  /// Re-derives the tracked set after widgets or the browse change —
  /// bit-array widgets expand to element addresses only once the tag
  /// list is known.
  void _refreshRecorderTracked() {
    final profile = active;
    if (profile == null) return;
    _recorder?.setTracked(_historyDeadbands(profile));
  }

  /// History keys of every dashboard and panel widget, with the deadband
  /// for analog values: 0.5 % of the widget's display range, converted
  /// to raw units (the smallest wins when several widgets share a tag);
  /// null lets the recorder fall back to an adaptive deadband.
  Map<String, double?> _historyDeadbands(EquipmentProfile profile) {
    final out = <String, double?>{..._deviceHistoryKeys};
    for (final config in [...profile.widgets, ...profile.panel]) {
      final plcId = profile.plcFor(config)?.id ?? config.plcId;
      final addresses = config.kind.usesBitElements
          ? bitSourceAddresses(plcId, config)
          : [config.tag];
      double? deadband;
      if (config.min < config.max && config.scale > 0) {
        deadband = (config.max - config.min) / config.scale / 200;
      }
      for (final address in addresses) {
        final key = valueKey(plcId, address);
        final existing = out[key];
        out[key] = deadband == null || (existing != null && existing < deadband)
            ? existing
            : deadband;
      }
    }
    return out;
  }

  /// Pushes buffered history records to disk — called when the app goes
  /// to background so a swipe-away cannot lose the last half minute.
  Future<void> flushHistory() => _recorder?.flush() ?? Future.value();

  // ---- parameter snapshot ----

  /// PLCs already checked for an automatic snapshot this session — a
  /// cheap re-entry guard, since [_onSample] fires every 500 ms.
  final Set<String> _snapshotChecked = {};

  static const int _snapshotChunk = 20;
  static const Duration _snapshotChunkGap = Duration(milliseconds: 50);
  static const Duration _snapshotBudget = Duration(seconds: 90);

  /// Takes the one-time parameter snapshot when a real PLC first comes
  /// up: all readable tag values, saved as the machine's baseline. The
  /// snapshot file itself is the "already done" marker — it survives
  /// sessions and is only ever replaced by a manual re-take.
  Future<void> _maybeSnapshot(String plcId) async {
    if (!_snapshotChecked.add(plcId)) return;
    final profile = active;
    final plc = plcById(plcId);
    if (profile == null || plc == null || profile.isDemo) return;
    if (!plc.isAddressBased && tagsFromCache(plcId)) {
      // A stale cache could snapshot tags that no longer exist; the
      // live browse is already in flight — retry on a later sample.
      _snapshotChecked.remove(plcId);
      return;
    }
    if (await historyStore.snapshotExists(profile.id, plcId)) return;
    final targets = _snapshotTargets(plc);
    if (targets == null) {
      // Nothing to read yet (no browse, empty address book) — retry.
      _snapshotChecked.remove(plcId);
      return;
    }
    final doc = await _sweepSnapshot(plc, targets);
    if (doc == null) {
      _snapshotChecked.remove(plcId);
      return;
    }
    await historyStore.writeSnapshot(profile.id, plcId, doc);
    notifyListeners();
  }

  /// Manual re-take from the snapshot screen; needs the PLC link up.
  /// Unlike the automatic pass this also works on the demo line — how
  /// users (and App Review) see the feature without hardware.
  Future<bool> retakeSnapshot(String plcId) async {
    final profile = active;
    final plc = plcById(plcId);
    if (profile == null || plc == null) return false;
    if (plcLink[plcId] != true) return false;
    final targets = _snapshotTargets(plc);
    if (targets == null) return false;
    final doc = await _sweepSnapshot(plc, targets);
    if (doc == null) return false;
    await historyStore.writeSnapshot(profile.id, plcId, doc);
    _snapshotChecked.add(plcId);
    notifyListeners();
    return true;
  }

  ({List<String> addresses, bool truncated})? _snapshotTargets(
    PlcConnection plc,
  ) {
    if (plc.isAddressBased) {
      final addresses = [for (final e in plc.addressBook) e.address];
      return addresses.isEmpty
          ? null
          : (addresses: addresses, truncated: false);
    }
    final tags = tagsByPlc[plc.id] ?? const [];
    if (tags.isEmpty) return null;
    final result = snapshotAddresses(tags);
    return result.addresses.isEmpty ? null : result;
  }

  /// Reads the target addresses in small chunks with breathing gaps so
  /// the 500 ms poller keeps the dashboard live on the same serialized
  /// channel. Returns null (nothing written) when the link drops, the
  /// driver fails twice in a row, or the time budget runs out — the
  /// next link-up retries. Per-address failures are simply omitted.
  Future<SnapshotDoc?> _sweepSnapshot(
    PlcConnection plc,
    ({List<String> addresses, bool truncated}) targets,
  ) async {
    final driver = _drivers[plc.id];
    if (driver == null) return null;
    final entries = <SnapshotEntry>[];
    final deadline = DateTime.now().add(_snapshotBudget);
    var consecutiveErrors = 0;
    final addresses = targets.addresses;
    for (var i = 0; i < addresses.length; i += _snapshotChunk) {
      // Abort when the world changed under us: link down, session torn
      // down (driver replaced), or the budget spent.
      if (plcLink[plc.id] != true) return null;
      if (_drivers[plc.id] != driver) return null;
      if (DateTime.now().isAfter(deadline)) return null;
      final end = i + _snapshotChunk;
      final chunk = addresses.sublist(
        i,
        end > addresses.length ? addresses.length : end,
      );
      try {
        final batch = await driver.readMany(chunk);
        consecutiveErrors = 0;
        for (final entry in batch) {
          final value = entry.value;
          if (value == null) continue;
          final converted = _snapshotValue(value.value);
          if (converted == null) continue;
          entries.add(
            SnapshotEntry(
              tag: value.address,
              typeName: value.typeName,
              value: converted,
            ),
          );
        }
      } catch (_) {
        if (++consecutiveErrors >= 2) return null;
      }
      await Future<void>.delayed(_snapshotChunkGap);
    }
    if (entries.isEmpty) return null;
    return SnapshotDoc(
      savedAt: DateTime.now(),
      plcName: plc.name,
      protocol: plc.protocol,
      truncated: targets.truncated,
      entries: entries,
    );
  }

  /// bool/num pass, strings are clipped, structures are not snapshot
  /// material.
  Object? _snapshotValue(Object value) => switch (value) {
    bool v => v,
    num v => v,
    String v =>
      v.length > HistoryRecorder.maxStringLength
          ? v.substring(0, HistoryRecorder.maxStringLength)
          : v,
    _ => null,
  };

  /// Direct driver access (tests and tools).
  PlcDriver? driverFor(String plcId) => _drivers[plcId];

  /// Pauses the regular pollers so a caller can have the PLC's
  /// serialized channel to itself. [resumePolling] brings them back.
  void suspendPolling() {
    for (final poller in _pollers.values) {
      poller.stop();
    }
  }

  void resumePolling() {
    for (final poller in _pollers.values) {
      poller.start();
    }
  }

  /// Bit widths of the integer types a bit-array tile can display.
  static const Map<String, int> _integerBits = {
    'SINT': 8,
    'USINT': 8,
    'INT': 16,
    'UINT': 16,
    'DINT': 32,
    'UDINT': 32,
    'DWORD': 32,
    'LINT': 64,
    'ULINT': 64,
  };

  TagInfo? _tagInfo(String plcId, String tag) {
    for (final info in tagsByPlc[plcId] ?? const <TagInfo>[]) {
      if (info.name == tag) return info;
    }
    return null;
  }

  /// Hard ceilings so a mistyped bit count can never snowball into
  /// thousands of polled addresses or rendered cells.
  static const int maxBitCells = 512;
  static const int _maxBitElements = 16;

  /// Alarms cover whole arrays: a large machine easily carries many
  /// hundreds of alarms, so the ceiling is higher — up to 32 words
  /// (the tag browser's array cap) and 1024 bits per widget.
  static const int _maxAlarmElements = 32;
  static const int maxAlarmBits = 1024;

  /// Addresses a bit-array widget needs polled: the tag itself, or the
  /// array elements that hold the first [config.bits] bits. (Reading a
  /// bare array tag returns only element 0, so elements are explicit.)
  /// Bits tiles default to two words; alarms default to the whole array.
  List<String> bitSourceAddresses(String plcId, DashboardWidgetConfig config) {
    final info = _tagInfo(plcId, config.tag);
    if (info == null || info.dimensions == 0) return [config.tag];
    final alarms = config.kind == WidgetKind.alarms;
    final width = _integerBits[info.typeName] ?? 32;
    final available = info.members.length; // element rows, capped upstream
    var elements = config.bits > 0
        ? (config.bits + width - 1) ~/ width
        : (alarms && available > 0 ? available : 2);
    if (available > 0 && elements > available) elements = available;
    final cap = alarms ? _maxAlarmElements : _maxBitElements;
    if (elements > cap) elements = cap;
    return [for (var i = 0; i < elements; i++) '${config.tag}[$i]'];
  }

  /// The bit strip a bit-array tile renders; null cells are unknown.
  List<bool?> bitsFor(DashboardWidgetConfig config) {
    final plcId = _resolvePlcId(config);
    final info = _tagInfo(plcId, config.tag);
    final width = _integerBits[info?.typeName ?? ''] ?? 32;
    final addresses = bitSourceAddresses(plcId, config);
    final limit = config.kind == WidgetKind.alarms ? maxAlarmBits : maxBitCells;
    var total = config.bits > 0 ? config.bits : addresses.length * width;
    if (total > limit) total = limit;
    final out = <bool?>[];
    for (final address in addresses) {
      final value = latest[valueKey(plcId, address)]?.value;
      for (var bit = 0; bit < width; bit++) {
        out.add(value is int ? (value >> bit) & 1 == 1 : null);
      }
    }
    return out.length > total ? out.sublist(0, total) : out;
  }

  void _onSample(String plcId, PollSample sample) {
    final wasUp = plcLink[plcId];
    plcLink[plcId] = sample.connected;
    if (wasUp != sample.connected) {
      DiagLog.instance.add(
        'link',
        sample.connected
            ? '${_plcLabel(plcId)} up'
            : '${_plcLabel(plcId)} DOWN — '
                  '${friendlyError(sample.connectionError)}',
      );
      // An LK On source coming up or going down changes what the alarm
      // banner may count: look now, not at the next tick.
      if (plcById(plcId)?.isLkOn ?? false) {
        unawaited(_deviceAlarms?.refresh());
        unawaited(_remote?.refresh());
      }
    }
    if (sample.connected) {
      plcErrors[plcId] = null;
      _signInNeeded.remove(plcId);
      _recorder?.onLinkUp(plcId);
      // The PLC came up after a failed initial connect — fetch its tag
      // list now so the browser is not empty (or serving a stale cache)
      // forever.
      if ((tagsByPlc[plcId] ?? const []).isEmpty ||
          _cachedTagPlcs.contains(plcId)) {
        _browseLater(plcId);
      }
      unawaited(_maybeSnapshot(plcId));
      for (final entry in sample.entries) {
        final value = entry.value;
        if (value == null) continue;
        final key = valueKey(plcId, value.address);
        latest[key] = value;
        _recorder?.onValue(plcId, value.address, value.value, sample.timestamp);
        final numeric = _asDouble(value.value);
        if (numeric != null) {
          final points = history.putIfAbsent(key, () => []);
          points.add(TrendPoint(sample.timestamp, numeric));
          if (points.length > _historyLength) {
            points.removeRange(0, points.length - _historyLength);
          }
        }
      }
      _trackAlarmEvents(sample.timestamp);
    } else {
      plcErrors[plcId] = friendlyError(sample.connectionError);
      _noteLinkError(plcId, sample.connectionError);
      _recorder?.onLinkDown(plcId, sample.timestamp);
    }
    notifyListeners();
  }

  // ---- alarms & statuses ----

  /// Session journal of alarm and status transitions, oldest first.
  final List<AlarmEvent> alarmJournal = [];
  static const int _journalLength = 200;

  /// When each active alarm bit was first seen on ("widgetId/bit").
  final Map<String, DateTime> _alarmSince = {};
  final Map<String, List<bool?>> _lastAlarmBits = {};
  final Map<String, int> _lastStatusValues = {};

  Iterable<DashboardWidgetConfig> _widgetsOfKind(WidgetKind kind) {
    final profile = active;
    if (profile == null) return const [];
    return [
      ...profile.widgets.where((w) => w.kind == kind),
      ...profile.panel.where((w) => w.kind == kind),
    ];
  }

  /// Bit width of an alarms widget's word type (32 for DINT) — converts
  /// "word.bit" keys the operator types into flat bit numbers.
  int alarmWordWidth(DashboardWidgetConfig config) {
    final info = _tagInfo(_resolvePlcId(config), config.tag);
    return _integerBits[info?.typeName ?? ''] ?? 32;
  }

  /// Operator-style bit key: "[word].bit" for array tags, "bit N" for
  /// single words — matches how the PLC program spells Alarm_Words[2].5.
  String alarmBitLabel(DashboardWidgetConfig config, int bit) {
    final info = _tagInfo(_resolvePlcId(config), config.tag);
    final width = _integerBits[info?.typeName ?? ''] ?? 32;
    if (info != null && info.dimensions > 0) {
      return '[${bit ~/ width}].${bit % width}';
    }
    return 'bit $bit';
  }

  /// Active lines of one alarms widget, bit order.
  List<AlarmEntry> activeAlarmsFor(DashboardWidgetConfig config) {
    final strip = bitsFor(config);
    return [
      for (var bit = 0; bit < strip.length; bit++)
        if (strip[bit] == true)
          AlarmEntry(
            config: config,
            bit: bit,
            label: config.messages['$bit'],
            since: _alarmSince['${config.id}/$bit'],
          ),
    ];
  }

  /// Every active alarm of the active profile — drives the banner and
  /// the Alarms screen.
  List<AlarmEntry> get activeAlarms => [
    for (final config in _widgetsOfKind(WidgetKind.alarms))
      ...activeAlarmsFor(config),
  ];

  /// Display line of an alarm entry: dictionary text, or the bit key
  /// with an "unnamed" marker for teach-on-fire.
  String alarmEntryText(AlarmEntry entry) =>
      entry.label ?? '${alarmBitLabel(entry.config, entry.bit)} — unnamed';

  /// Status text for the tag's current value; null when the value has
  /// no message yet (the tile then shows the raw number + name hint).
  String? statusTextFor(DashboardWidgetConfig config) {
    final value = valueFor(config)?.value;
    return value is int ? config.messages['$value'] : null;
  }

  /// Teaches a message text ("name on fire"): empty text removes the
  /// entry. Persists the profile.
  Future<void> setMessage(
    DashboardWidgetConfig config,
    String key,
    String text,
  ) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      config.messages.remove(key);
    } else {
      config.messages[key] = trimmed;
    }
    await _save();
    notifyListeners();
  }

  /// Test hook: runs one edge-detection pass, the way a poll sample
  /// does. Tests suspend polling and drive [latest] directly.
  @visibleForTesting
  void trackAlarmEvents(DateTime timestamp) => _trackAlarmEvents(timestamp);

  /// Edge detection over alarm bits and status values — fills the
  /// journal and the "active since" table. Idempotent per sample.
  void _trackAlarmEvents(DateTime timestamp) {
    for (final config in _widgetsOfKind(WidgetKind.alarms)) {
      final strip = bitsFor(config);
      final previous = _lastAlarmBits[config.id] ?? const <bool?>[];
      for (var bit = 0; bit < strip.length; bit++) {
        final now = strip[bit];
        final was = bit < previous.length ? previous[bit] : null;
        if (now == null || now == was) continue;
        final sinceKey = '${config.id}/$bit';
        if (now) {
          _alarmSince[sinceKey] = timestamp;
          // was == null means "already on when we first looked" — track
          // the time but don't journal a fake "appeared".
          if (was == false) _logAlarm(config, bit, timestamp, on: true);
        } else {
          _alarmSince.remove(sinceKey);
          if (was == true) _logAlarm(config, bit, timestamp, on: false);
        }
      }
      _lastAlarmBits[config.id] = strip;
    }
    for (final config in _widgetsOfKind(WidgetKind.status)) {
      final value = valueFor(config)?.value;
      if (value is! int) continue;
      final was = _lastStatusValues[config.id];
      if (was != null && was != value) {
        _addAlarmEvent(
          AlarmEvent(
            time: timestamp,
            config: config,
            key: '$value',
            text:
                '${config.label}: '
                '${config.messages['$value'] ?? 'state $value'}',
            on: null,
          ),
        );
      }
      _lastStatusValues[config.id] = value;
    }
  }

  void _logAlarm(
    DashboardWidgetConfig config,
    int bit,
    DateTime time, {
    required bool on,
  }) {
    final label =
        config.messages['$bit'] ?? '${alarmBitLabel(config, bit)} (unnamed)';
    _addAlarmEvent(
      AlarmEvent(time: time, config: config, key: '$bit', text: label, on: on),
    );
  }

  void _addAlarmEvent(AlarmEvent event) {
    alarmJournal.add(event);
    if (alarmJournal.length > _journalLength) {
      alarmJournal.removeRange(0, alarmJournal.length - _journalLength);
    }
  }

  Future<void> _browseLater(String plcId) async {
    if (!_browsePending.add(plcId)) return;
    try {
      final driver = _drivers[plcId];
      if (driver == null) return;
      final browsed = await driver.browse();
      tagsByPlc[plcId] = browsed;
      _cachedTagPlcs.remove(plcId);
      tagCacheTimes.remove(plcId);
      final profile = active;
      if (profile != null) {
        for (final plc in profile.plcs) {
          if (plc.id == plcId) {
            if (_cacheable(profile, plc)) {
              unawaited(_tagCache.write(profile.id, plcId, browsed));
            }
            _pollers[plcId]?.addTags(_tagsToPoll(profile, plc));
            break;
          }
        }
        _refreshRecorderTracked();
      }
      notifyListeners();
    } catch (_) {
      // Still down — the next successful sample retries.
    } finally {
      _browsePending.remove(plcId);
    }
  }

  double? _asDouble(Object value) => switch (value) {
    double v => v,
    int v => v.toDouble(),
    bool v => v ? 1 : 0,
    _ => null,
  };

  // ---- pages ----

  /// Currently open page of each surface. Session state, not persisted:
  /// the operator's place in the app, not part of the profile.
  int dashboardPage = 0;
  int panelPage = 0;

  int currentPage({required bool panel}) => panel ? panelPage : dashboardPage;

  void setCurrentPage(int index, {required bool panel}) {
    final count = active?.pageCountOf(panel: panel) ?? 1;
    final clamped = index.clamp(0, count - 1);
    if (currentPage(panel: panel) == clamped) return;
    if (panel) {
      panelPage = clamped;
    } else {
      dashboardPage = clamped;
    }
    notifyListeners();
  }

  /// Adds a page and switches to it. The first added page also names
  /// the until-now implicit page 0 so the chips have two labels.
  Future<void> addPage(String name, {required bool panel}) async {
    final profile = active;
    if (profile == null) return;
    final names = profile.pageNamesOf(panel: panel);
    if (names.isEmpty) names.add(panel ? 'Panel' : 'Main');
    names.add(name.trim().isEmpty ? 'Page ${names.length + 1}' : name.trim());
    await _save();
    setCurrentPage(names.length - 1, panel: panel);
    notifyListeners();
  }

  Future<void> renamePage(int index, String name, {required bool panel}) async {
    final names = active?.pageNamesOf(panel: panel);
    if (names == null || index < 0 || index >= names.length) return;
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    names[index] = trimmed;
    await _save();
    notifyListeners();
  }

  /// Swaps a page with its neighbor ([direction] -1 left / +1 right),
  /// carrying the widgets and the open-page selection along.
  Future<void> movePage(int index, int direction, {required bool panel}) async {
    final profile = active;
    if (profile == null) return;
    final names = profile.pageNamesOf(panel: panel);
    final other = index + direction;
    if (index < 0 || index >= names.length) return;
    if (other < 0 || other >= names.length) return;
    final swap = names[index];
    names[index] = names[other];
    names[other] = swap;
    for (final config in profile.layoutOf(panel: panel)) {
      if (config.page == index) {
        config.page = other;
      } else if (config.page == other) {
        config.page = index;
      }
    }
    final current = currentPage(panel: panel);
    if (current == index) {
      setCurrentPage(other, panel: panel);
    } else if (current == other) {
      setCurrentPage(index, panel: panel);
    }
    await _save();
    notifyListeners();
  }

  /// Deletes a page AND its widgets (the UI confirms non-empty pages
  /// first). Two pages collapsing back to one drops the names entirely
  /// — the profile reads exactly like one from before pages existed.
  Future<void> deletePage(int index, {required bool panel}) async {
    final profile = active;
    if (profile == null) return;
    final names = profile.pageNamesOf(panel: panel);
    if (names.length <= 1 || index < 0 || index >= names.length) return;
    names.removeAt(index);
    final layout = profile.layoutOf(panel: panel);
    for (final config
        in layout.where((w) => w.page == index).toList(growable: false)) {
      await removeWidget(config.id);
    }
    for (final config in layout) {
      if (config.page > index) config.page--;
    }
    if (names.length == 1) names.clear();
    // Keep the operator on the page they were looking at.
    final current = currentPage(panel: panel);
    setCurrentPage(current > index ? current - 1 : current, panel: panel);
    await _save();
    notifyListeners();
  }

  Future<void> moveWidgetToPage(
    DashboardWidgetConfig config,
    int page, {
    required bool panel,
  }) async {
    final count = active?.pageCountOf(panel: panel) ?? 1;
    config.page = page.clamp(0, count - 1);
    await _save();
    notifyListeners();
  }

  // ---- dashboard & panel ----

  Future<void> addWidget(
    DashboardWidgetConfig config, {
    bool toPanel = false,
  }) async {
    final profile = active;
    if (profile == null) return;
    (toPanel ? profile.panel : profile.widgets).add(config);
    final plcId = _resolvePlcId(config);
    _pollers[plcId]?.addTags(
      config.kind.usesBitElements
          ? bitSourceAddresses(plcId, config)
          : [config.tag],
    );
    _refreshRecorderTracked();
    await _save();
    notifyListeners();
  }

  Future<void> removeWidget(String id) async {
    final profile = active;
    if (profile == null) return;
    profile.widgets.removeWhere((w) => w.id == id);
    profile.panel.removeWhere((w) => w.id == id);
    _refreshRecorderTracked();
    await _save();
    notifyListeners();
  }

  // ---- writes ----

  bool _writeDisclaimerAccepted = false;

  /// One-time "you are writing into a live controller" acknowledgement.
  bool get writeDisclaimerAccepted => _writeDisclaimerAccepted;

  Future<void> acceptWriteDisclaimer() async {
    _writeDisclaimerAccepted = true;
    await _preferences.setBool(_writeDisclaimerKey, true);
  }

  /// True when a write on the active equipment needs the Pro purchase
  /// first. The demo line's writes are free — it is how users (and App
  /// Review) try the feature before paying. Where real PLCs are
  /// unreachable (web) every connection is the simulator, so writes
  /// stay free there too.
  bool get writesRequirePro =>
      supportsRealPlc && !(active?.isDemo ?? false) && !pro.unlocked;

  /// True when viewing saved history and snapshots needs Pro. Mirrors
  /// [writesRequirePro]: the demo line is free — it is how users (and
  /// App Review) try the feature — and web has no store (and no files
  /// to show). Recording itself is never gated, so unlocking later
  /// reveals history that was already being kept.
  bool get historyRequiresPro =>
      supportsRealPlc && !(active?.isDemo ?? false) && !pro.unlocked;

  /// In demo mode only a few tags accept writes; hide write widgets for
  /// the rest so the picker never offers a dead-end control. On
  /// register/address PLCs the address itself says what is writable:
  /// Modbus coils/holding registers and S7 M/Q/DB areas write; input
  /// areas are read-only by the protocol.
  bool canWriteTag(String tag, {String? plcId}) {
    if (active?.isDemo ?? false) {
      return SimulatorDriver.writableTags.contains(tag);
    }
    final plc = plcId == null ? null : plcById(plcId);
    // An LK On source writes only what its device lists as a remote
    // function (and so never, until the device has said it is set up).
    if (plc?.isLkOn ?? false) return remoteFunctionFor(plcId!, tag) != null;
    if (plc?.isModbus ?? false) {
      return ModbusAddress.tryParse(tag)?.writable ?? false;
    }
    if (plc?.isS7 ?? false) {
      return S7Address.tryParse(tag)?.writable ?? false;
    }
    if (plc?.isAbLegacy ?? false) {
      return SlcAddress.tryParse(tag)?.writable ?? false;
    }
    // A read-only driver (drive monitors, generic CIP devices) never
    // writes, whatever the address says.
    if (plcId != null && (_drivers[plcId]?.isReadOnly ?? false)) return false;
    return true;
  }

  /// True when the PLC [plcId] is an LK On source whose device has not
  /// said remote control is set up: view only, every write control bound
  /// to it is switched off (the caption of the control says why).
  bool isViewOnlyPlc(String? plcId) =>
      plcId != null &&
      (plcById(plcId)?.isLkOn ?? false) &&
      !(remoteSnapshot(plcId)?.state?.configured ?? false);

  /// True when a write control cannot send now because of the device it
  /// reads through ([remoteCaptionFor] says why): an LK On source that is
  /// view only, or whose key, holder or function list do not allow it.
  bool isViewOnly(DashboardWidgetConfig config) =>
      config.kind.writes && !remoteControlFor(config).enabled;

  /// Writes [value] and refreshes [latest] optimistically so the tile
  /// reacts immediately instead of after the next poll cycle.
  /// Throws with a user-presentable message on failure.
  ///
  /// A tag of an LK On source is written only through its device, as a
  /// setpoint ([_remoteSet]); never straight to a PLC.
  Future<void> writeTag(String plcId, String tag, Object value) async {
    if (plcById(plcId)?.isLkOn ?? false) {
      await _remoteSet(plcId, tag, value);
    } else {
      await _writeDirect(plcId, tag, value);
    }
    final key = valueKey(plcId, tag);
    final previous = latest[key];
    if (previous != null) {
      latest[key] = PlcValue(
        address: previous.address,
        typeName: previous.typeName,
        value: value,
        raw: previous.raw,
      );
      // Capture the write even if the link drops before the next poll
      // echoes it; change detection dedupes that echo.
      _recorder?.onValue(plcId, tag, value, DateTime.now());
      notifyListeners();
    }
  }

  /// The write of every non-LK-On source, exactly as before: the driver's
  /// own `write`.
  Future<void> _writeDirect(String plcId, String tag, Object value) async {
    final driver = _drivers[plcId];
    if (driver == null) {
      DiagLog.instance.add(
        'write',
        'FAIL ${_plcLabel(plcId)}: $tag <= $value — no driver (not connected)',
      );
      throw Exception('Not connected');
    }
    if (driver.isReadOnly) {
      DiagLog.instance.add(
        'write',
        'REFUSED ${_plcLabel(plcId)}: $tag <= $value — read-only device',
      );
      throw Exception('This device is monitored read-only.');
    }
    final clock = Stopwatch()..start();
    try {
      await driver.write(tag, value);
    } catch (error) {
      DiagLog.instance.add(
        'write',
        'FAIL ${_plcLabel(plcId)}: $tag <= $value after '
            '${clock.elapsedMilliseconds} ms — ${friendlyError(error)}',
      );
      throw Exception(friendlyError(error));
    }
    DiagLog.instance.add(
      'write',
      'OK ${_plcLabel(plcId)}: $tag <= $value in '
          '${clock.elapsedMilliseconds} ms',
    );
  }

  Future<void> writeWidget(DashboardWidgetConfig config, Object value) =>
      writeTag(_resolvePlcId(config), config.tag, value);

  /// One-shot read straight from the driver, bypassing the poll cache.
  Future<Object?> readTag(String plcId, String tag) async {
    final driver = _drivers[plcId];
    if (driver == null) throw Exception('Not connected');
    return (await driver.read(tag)).value;
  }

  // -- momentary (hold-to-run) buttons --

  final Set<String> _held = {};

  /// True while the given momentary widget is pressed.
  bool isHeld(DashboardWidgetConfig config) {
    final key = valueKey(_resolvePlcId(config), config.tag);
    return _held.contains(key) || (_remoteHolds[key]?.isPressed ?? false);
  }

  Future<void> startHold(DashboardWidgetConfig config) async {
    // An LK On source holds over the device's command socket, or pulses.
    if (plcById(_resolvePlcId(config))?.isLkOn ?? false) {
      return _remoteStartHold(config);
    }
    final key = valueKey(_resolvePlcId(config), config.tag);
    if (!_held.add(key)) {
      DiagLog.instance.add(
        'hold',
        'press on ${config.tag} ignored — still marked held '
            '(a previous release never ran)',
      );
      return;
    }
    notifyListeners();
    await writeWidget(config, true);
  }

  Future<void> endHold(DashboardWidgetConfig config) async {
    if (plcById(_resolvePlcId(config))?.isLkOn ?? false) {
      _remoteEndHold(config);
      return;
    }
    final key = valueKey(_resolvePlcId(config), config.tag);
    if (!_held.remove(key)) {
      DiagLog.instance.add(
        'hold',
        'release on ${config.tag} ignored — no press was registered',
      );
      return;
    }
    notifyListeners();
    // Best effort: if the link just dropped the PLC never saw our 1 held
    // anyway; real machine safety must not depend on a phone app.
    try {
      await writeWidget(config, false);
    } catch (error) {
      DiagLog.instance.add(
        'hold',
        'release write on ${config.tag} failed and was swallowed — '
            'the bit may still be 1 in the PLC: $error',
      );
    }
  }

  /// Releases every held momentary button — called when the app goes to
  /// background, the panel closes, or we disconnect.
  Future<void> releaseAllHolds() async {
    // Holds over an LK On device: release frames, then the socket closes.
    await _releaseRemoteHolds();
    if (_held.isEmpty) return;
    final keys = _held.toList();
    _held.clear();
    notifyListeners();
    for (final key in keys) {
      final slash = key.indexOf('/');
      try {
        await writeTag(
          key.substring(0, slash),
          key.substring(slash + 1),
          false,
        );
      } catch (error) {
        DiagLog.instance.add(
          'hold',
          'background release of $key failed and was swallowed — '
              'the bit may still be 1 in the PLC: $error',
        );
      }
    }
  }

  /// Command pulse: writes 1, then 0 shortly after — the way an HMI
  /// button drives a command bit the PLC program consumes.
  /// The release write is retried and its failure surfaces: swallowing
  /// it would leave the bit latched at 1 inside the controller, which
  /// reads as "the button toggled" on the machine.
  Future<void> pulseWidget(DashboardWidgetConfig config) async {
    // An LK On source pulses on the device: one request, never two writes
    // from the phone.
    if (plcById(_resolvePlcId(config))?.isLkOn ?? false) {
      final check = remoteControlFor(config);
      if (!check.enabled) throw Exception(check.caption);
      return _remotePulse(config, check.function!);
    }
    await writeWidget(config, true);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    for (var attempt = 0; ; attempt++) {
      try {
        await writeWidget(config, false);
        return;
      } catch (_) {
        if (attempt >= 2) {
          throw Exception(
            'Could not write 0 back to ${config.tag} — the bit may still '
            'be 1 in the PLC. Check the connection and the tag.',
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
  }

  /// Converts dialog text into the tag's native type.
  /// The text, [min] and [max] are in on-screen units; [scale] converts
  /// to the raw register value (raw = typed ÷ scale) for scaled widgets.
  /// Throws [FormatException] when the text does not parse or the value
  /// falls outside the widget's min/max range.
  Object parseWriteValue(
    String text,
    String typeName, {
    double? min,
    double? max,
    double scale = 1,
  }) {
    final trimmed = text.trim().replaceAll(',', '.');
    final number = double.tryParse(trimmed);
    if (number == null) {
      throw const FormatException('Enter a number.');
    }
    if (min != null &&
        max != null &&
        min < max &&
        (number < min || number > max)) {
      throw FormatException('Value must be between $min and $max.');
    }
    final raw = number / scale;
    switch (typeName) {
      case 'REAL':
        return raw;
      case 'SINT':
      case 'INT':
      case 'DINT':
      case 'LINT':
      case 'USINT':
      case 'UINT':
      case 'UDINT':
      case 'ULINT':
        // A ÷10 register takes 62.5 (writes 625); reject entries finer
        // than the register can hold, allowing float division fuzz.
        if ((raw - raw.roundToDouble()).abs() > 1e-6) {
          throw FormatException(
            scale == 1
                ? '$typeName takes whole numbers only.'
                : 'This value has more decimals than the register holds.',
          );
        }
        return raw.round();
      default:
        throw FormatException('Writing $typeName is not supported.');
    }
  }

  // ---- panel mode ----

  bool _panelMode = false;

  /// Full-screen kiosk: no bars, screen never sleeps.
  bool get panelMode => _panelMode;

  Future<void> setPanelMode(bool enabled) async {
    if (_panelMode == enabled) return;
    _panelMode = enabled;
    if (!enabled) await releaseAllHolds();
    notifyListeners();
    // Side effects are best-effort: platforms without the plugin (tests)
    // must not break dashboard logic.
    _syncWakelock();
    try {
      await SystemChrome.setEnabledSystemUIMode(
        enabled ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );
    } catch (_) {}
  }

  static String friendlyError(Object? error) {
    if (error == null) return 'Connection lost';
    final text = error.toString();
    if (text.contains('SocketException') ||
        text.contains('no route') ||
        text.contains('no reply from')) {
      const base =
          'PLC not reachable — check that the phone is on the '
          'same network as the controller.';
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        // iOS gives no API to query this permission; a silent timeout is
        // exactly what a denied prompt looks like.
        return '$base If this is the first connection, also make sure '
            'Local Network access is allowed: Settings → Privacy & '
            'Security → Local Network → LineKeeper.';
      }
      return base;
    }
    // A Modbus exception code carries a catalogued cause worth showing
    // ("Illegal Data Address — off-by-one is common"), not just a number.
    if (error is ModbusError && error.exceptionCode != null) {
      final info = faultLookup('modbus_exception', error.exceptionCode!);
      if (info != null) {
        return '${info.text} — ${info.action}';
      }
    }
    return text
        .replaceFirst('EipError: ', '')
        .replaceFirst('CipError: ', '')
        .replaceFirst('ModbusError: ', '')
        .replaceFirst('S7Error: ', '')
        .replaceFirst('PcccError: ', '');
  }
}

/// Inherited access to the single [AppState].
class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child})
    : super(notifier: state);

  static AppState of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
}
