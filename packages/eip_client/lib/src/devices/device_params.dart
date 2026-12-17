/// Manual parameter addressing for the generic EtherNet/IP device card —
/// pure data layer, mirrors the LineKeeper gateway's cip_device.py.
///
/// Two address forms:
///
///     param:3        -> Parameter Object (class 0x0F, instance 3, attr 1)
///     4/101/3        -> class/instance/attribute, decimal or 0x-hex
///
/// Types: INT, UINT, DINT, REAL, BOOL, RAW (hex dump for probing unknown
/// attributes). An optional scale multiplies the decoded integer.
library;

import 'dart:typed_data';

final RegExp _paramRe = RegExp(r'^param:(\d+)$', caseSensitive: false);
final RegExp _pathRe = RegExp(
    r'^(0x[0-9a-f]+|\d+)/(0x[0-9a-f]+|\d+)/(0x[0-9a-f]+|\d+)$',
    caseSensitive: false);

const List<String> cipParamTypes = [
  'INT',
  'UINT',
  'DINT',
  'REAL',
  'BOOL',
  'RAW'
];

int _number(String text) => text.toLowerCase().startsWith('0x')
    ? int.parse(text.substring(2), radix: 16)
    : int.parse(text);

/// Transport contract for the generic device card; CipDeviceClient is
/// the EtherNet/IP implementation (io only).
abstract class CipDeviceMonitor {
  bool get isConnected;
  Future<void> connect();
  Future<void> close();
  Future<Object> readParam(CipParamSpec spec);
}

/// One manually mapped point on a CIP device.
class CipParamSpec {
  const CipParamSpec({
    required this.name,
    required this.classCode,
    required this.instance,
    required this.attribute,
    this.type = 'INT',
    this.scale,
  });

  final String name;
  final int classCode;
  final int instance;
  final int attribute;
  final String type;
  final double? scale;

  /// 'param:3' or 'class/instance/attr' -> spec.
  /// Throws [FormatException] with a human-readable reason.
  static CipParamSpec parse(
      {required String name,
      required String address,
      String? type,
      double? scale}) {
    final t = (type ?? 'INT').trim().toUpperCase();
    if (!cipParamTypes.contains(t)) {
      throw FormatException(
          'Unknown type "$type" (use ${cipParamTypes.join('/')})');
    }
    final a = address.trim();
    final param = _paramRe.firstMatch(a);
    if (param != null) {
      return CipParamSpec(
        name: name,
        classCode: 0x0F,
        instance: int.parse(param.group(1)!),
        attribute: 1,
        type: t,
        scale: scale,
      );
    }
    final path = _pathRe.firstMatch(a);
    if (path != null) {
      return CipParamSpec(
        name: name,
        classCode: _number(path.group(1)!),
        instance: _number(path.group(2)!),
        attribute: _number(path.group(3)!),
        type: t,
        scale: scale,
      );
    }
    throw FormatException('Invalid parameter address "$address" '
        '(use "param:3" or "class/instance/attr" like "4/101/3")');
  }

  /// The canonical address text this spec round-trips to.
  String get address => classCode == 0x0F && attribute == 1
      ? 'param:$instance'
      : '$classCode/$instance/$attribute';

  Map<String, Object?> toJson() => {
        'n': name,
        'a': address,
        if (type != 'INT') 't': type,
        if (scale != null) 's': scale,
      };

  static CipParamSpec? fromJson(Map<String, Object?> json) {
    final name = json['n'] as String?;
    final address = json['a'] as String?;
    if (name == null || address == null) return null;
    try {
      return parse(
        name: name,
        address: address,
        type: json['t'] as String?,
        scale: (json['s'] as num?)?.toDouble(),
      );
    } on FormatException {
      return null;
    }
  }
}

/// Raw Get-Attribute-Single bytes -> typed value. Reply length drives
/// the width (4 -> 2 -> 1 bytes); INT/DINT are signed; scaled values
/// round to 6 decimals; RAW renders as spaced hex for probing.
Object decodeCipParam(Uint8List data, String type, double? scale) {
  if (type == 'RAW') {
    return data.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
  }
  if (data.isEmpty) {
    throw const FormatException('empty parameter reply');
  }
  final bd = ByteData.sublistView(data);
  num value;
  if (data.length >= 4) {
    if (type == 'REAL' && scale == null) {
      final real = bd.getFloat32(0, Endian.little);
      return double.parse(real.toStringAsFixed(6));
    }
    value = type == 'INT' || type == 'DINT'
        ? bd.getInt32(0, Endian.little)
        : bd.getUint32(0, Endian.little);
  } else if (data.length >= 2) {
    value = type == 'INT'
        ? bd.getInt16(0, Endian.little)
        : bd.getUint16(0, Endian.little);
  } else {
    value = data[0];
  }
  if (scale != null) {
    return double.parse((value * scale).toStringAsFixed(6));
  }
  if (type == 'BOOL') return value != 0;
  return value;
}
