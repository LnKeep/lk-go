import 'dart:async';

import 'package:eip_client/core.dart';

import '../driver/driver_factory_stub.dart'
    if (dart.library.io) '../driver/driver_factory_io.dart';
import '../driver/sim_devices.dart';
import '../model/models.dart';
import 'device_params_store.dart';
import 'history_recorder.dart';

/// Background history for the open machine's attached devices: while
/// the machine is open in the app, every drive is polled for its fault
/// state and display values, and every generic device card for its
/// mapped parameters — all fed into the same [HistoryRecorder] the PLC
/// tags use, so deadbands, throttling and gap markers apply unchanged.
/// Log files are namespaced per device (`device-<id>` in the PLC slot).
class DeviceHistoryService {
  DeviceHistoryService({required this.recorder, required this.onKeysChanged});

  final HistoryRecorder recorder;

  /// Called when a new history key appears (device tags are only known
  /// after the first reading) — the owner merges them into the
  /// recorder's tracked set.
  final void Function(Map<String, double?> deviceKeys) onKeysChanged;

  static const Duration driveInterval = Duration(seconds: 5);
  static const Duration deviceInterval = Duration(seconds: 10);

  static String logId(EquipmentDevice device) => 'device-${device.id}';

  final List<_DevicePoll> _polls = [];
  final Map<String, double?> _keys = {};

  void start(EquipmentProfile profile) {
    for (final device in profile.devices) {
      if (device.kind == 'drive') {
        if (supportsDriveMonitor || isSimDeviceHost(device.host)) {
          _polls.add(_DrivePoll(device, this));
        }
      } else if (supportsDeviceView || isSimDeviceHost(device.host)) {
        _polls.add(_CipPoll(device, this));
      }
    }
    for (final poll in _polls) {
      poll.start();
    }
  }

  Future<void> dispose() async {
    for (final poll in _polls) {
      await poll.dispose();
    }
    _polls.clear();
    _keys.clear();
  }

  void _value(String logId, String tag, Object? value, DateTime time) {
    final key = '$logId/$tag';
    if (!_keys.containsKey(key)) {
      _keys[key] = null;
      onKeysChanged(Map.of(_keys));
    }
    recorder.onValue(logId, tag, value, time);
  }
}

abstract class _DevicePoll {
  _DevicePoll(this.device, this.service);

  final EquipmentDevice device;
  final DeviceHistoryService service;

  Timer? _timer;
  bool _busy = false;
  bool _disposed = false;

  String get logId => DeviceHistoryService.logId(device);
  Duration get interval;

  void start() {
    _timer = Timer.periodic(interval, (_) => _tick());
    _tick();
  }

  Future<void> _tick() async {
    if (_busy || _disposed) return;
    _busy = true;
    try {
      await poll();
      service.recorder.onLinkUp(logId);
    } catch (_) {
      // Edge-triggered inside the recorder: one gap marker per outage.
      service.recorder.onLinkDown(logId, DateTime.now());
    } finally {
      _busy = false;
    }
  }

  Future<void> poll();

  Future<void> dispose() async {
    _disposed = true;
    _timer?.cancel();
    await close();
  }

  Future<void> close();
}

class _DrivePoll extends _DevicePoll {
  _DrivePoll(super.device, super.service)
    : _monitor = createDriveMonitor(
        device.host,
        device.productName ?? device.name,
        profileKey: device.driveFamily,
      );

  final DriveMonitor _monitor;

  @override
  Duration get interval => DeviceHistoryService.driveInterval;

  @override
  Future<void> poll() async {
    if (!_monitor.isConnected) await _monitor.connect();
    final reading = await _monitor.read();
    final now = DateTime.now();
    service._value(
      logId,
      'Fault',
      reading.faulted
          ? (reading.faultText ?? 'Fault ${reading.faultCode}')
          : 'OK',
      now,
    );
    final hero = double.tryParse(reading.heroValue);
    if (hero != null) service._value(logId, reading.heroCaption, hero, now);
    for (final row in reading.rows) {
      final value = double.tryParse(row.value);
      if (value == null) continue;
      final unit = row.unit;
      final tag = unit == null ? row.label : '${row.label} ($unit)';
      service._value(logId, tag, value, now);
    }
  }

  @override
  Future<void> close() => _monitor.close();
}

class _CipPoll extends _DevicePoll {
  _CipPoll(super.device, super.service)
    : _monitor = createCipDevice(device.host);

  final CipDeviceMonitor _monitor;
  List<CipParamSpec>? _params;

  @override
  Duration get interval => DeviceHistoryService.deviceInterval;

  @override
  Future<void> poll() async {
    // The mapped-parameter list is keyed the way the device card keys
    // it: by serial when known, address otherwise.
    _params ??= await DeviceParamsStore().load(device.serial ?? device.host);
    final params = _params!;
    if (params.isEmpty) return;
    if (!_monitor.isConnected) await _monitor.connect();
    for (final spec in params) {
      final value = await _monitor.readParam(spec);
      service._value(logId, spec.name, value, DateTime.now());
    }
  }

  @override
  Future<void> close() => _monitor.close();
}
