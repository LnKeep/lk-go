import 'dart:math' as math;
import 'dart:typed_data';

import 'package:eip_client/core.dart';

/// Demo devices use the same 'sim:' host scheme as the demo PLCs, so
/// they work in every build — including the web demo, which has no
/// sockets for the real monitors.
bool isSimDeviceHost(String host) => host.startsWith('sim:');

/// The demo drive that sits faulted so the fault decode is always on
/// display; every other sim drive runs healthy.
const String simFaultedDriveHost = 'sim:pf525';

Uint8List _u16(int value) {
  final bytes = ByteData(2)..setUint16(0, value, Endian.little);
  return bytes.buffer.asUint8List();
}

Uint8List _i16(int value) {
  final bytes = ByteData(2)..setInt16(0, value, Endian.little);
  return bytes.buffer.asUint8List();
}

Uint8List _f32(double value) {
  final bytes = ByteData(4)..setFloat32(0, value, Endian.little);
  return bytes.buffer.asUint8List();
}

/// Virtual VFD behind the demo equipment's drive cards. It synthesizes
/// the raw Get-Attribute-Single reply bytes and hands them to the REAL
/// family profile to decode — chips, rows and the fault-catalog text on
/// the card are produced by exactly the code path hardware exercises.
class SimDriveMonitor implements DriveMonitor {
  SimDriveMonitor(this.host, {required this.profile});

  final String host;

  @override
  final DriveProfile profile;

  bool _connected = false;
  int _tick = 0;

  @override
  bool get isConnected => _connected;

  @override
  Future<void> connect() async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    _connected = true;
  }

  @override
  Future<void> close() async {
    _connected = false;
  }

  bool get _faulted => host == simFaultedDriveHost;

  @override
  Future<DriveReading> read() async {
    _tick++;
    return profile.decode(_raw());
  }

  Map<int, Uint8List> _raw() {
    final wobble = math.sin(_tick / 3);
    switch (profile.key) {
      case 'pf52x':
        if (_faulted) {
          // Tripped on OverVoltage (F005): output dead, commanded 45 Hz,
          // DC bus still sitting high — the story the catalog entry tells.
          return {
            1: _u16(0),
            2: _u16(4500),
            3: _u16(0),
            4: _u16(0),
            5: _u16(405),
            6: _u16(0),
            7: _u16(5),
          };
        }
        return {
          1: _u16(4500 + (wobble * 40).round()),
          2: _u16(4500),
          3: _u16(230 + (wobble * 15).round()),
          4: _u16(462),
          5: _u16(648),
          6: _u16(0x0B), // Ready + Running + Forward
          7: _u16(0),
        };
      case 'pf75x':
        // Healthy and running; P951 remembers a Drive OverLoad (64) —
        // the card shows it as information, not an alarm.
        return {
          1: _f32(45.02 + wobble * 0.4),
          7: _f32(12.35 + wobble * 0.25),
          8: _f32(459.8),
          11: _f32(648.5 + wobble * 1.5),
          951: _i16(64),
        };
      default:
        // A re-carded family we do not model: flat zeros render honestly.
        return {for (final number in profile.parameters) number: _u16(0)};
    }
  }
}

/// Virtual generic EtherNet/IP device behind the demo's device card:
/// answers any mapped parameter with a plausible, gently moving value.
class SimCipDeviceMonitor implements CipDeviceMonitor {
  SimCipDeviceMonitor(this.host);

  final String host;

  bool _connected = false;
  int _tick = 0;

  @override
  bool get isConnected => _connected;

  @override
  Future<void> connect() async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    _connected = true;
  }

  @override
  Future<void> close() async {
    _connected = false;
  }

  @override
  Future<Object> readParam(CipParamSpec spec) async {
    _tick++;
    final type = spec.type.toUpperCase();
    if (type.startsWith('STRING')) return 'demo';
    if (type.startsWith('RAW')) return '2A 00';
    // Instance 1 reads as a live analog (the demo scale's net weight);
    // instance 2 as a slow 0/1 (its filling valve). Anything the user
    // maps by hand gets a stable value derived from the address.
    if (spec.instance == 1) {
      final value = 12.4 + math.sin(_tick / 3) * 0.3;
      if (type == 'REAL') return double.parse(value.toStringAsFixed(2));
      return (value * (spec.scale ?? 1)).round();
    }
    if (spec.instance == 2) return (_tick ~/ 8) % 2;
    final base = (spec.classCode + spec.instance * 7 + spec.attribute) % 200;
    if (type == 'REAL') return base.toDouble();
    return base;
  }
}
