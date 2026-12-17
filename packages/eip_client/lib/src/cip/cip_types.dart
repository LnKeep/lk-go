import 'dart:typed_data';

import 'cip_status.dart';

/// CIP elementary data types (type codes as they appear on the wire)
/// and their decoding/encoding for Logix controllers.
class CipType {
  static const int boolType = 0x00C1;
  static const int sint = 0x00C2;
  static const int intType = 0x00C3;
  static const int dint = 0x00C4;
  static const int lint = 0x00C5;
  static const int usint = 0x00C6;
  static const int uint = 0x00C7;
  static const int udint = 0x00C8;
  static const int ulint = 0x00C9;
  static const int real = 0x00CA;
  static const int lreal = 0x00CB;
  static const int dword = 0x00D3;

  /// Marker for structured data in Read Tag replies: the type field is
  /// 0x02A0 followed by a 16-bit structure handle (the UDT CRC).
  static const int structMarker = 0x02A0;

  static const Map<int, String> names = {
    boolType: 'BOOL',
    sint: 'SINT',
    intType: 'INT',
    dint: 'DINT',
    lint: 'LINT',
    usint: 'USINT',
    uint: 'UINT',
    udint: 'UDINT',
    ulint: 'ULINT',
    real: 'REAL',
    lreal: 'LREAL',
    dword: 'DWORD',
  };

  static const Map<int, int> sizes = {
    boolType: 1,
    sint: 1,
    intType: 2,
    dint: 4,
    lint: 8,
    usint: 1,
    uint: 2,
    udint: 4,
    ulint: 8,
    real: 4,
    lreal: 8,
    dword: 4,
  };

  static String name(int typeCode) =>
      names[typeCode] ?? 'TYPE:0x${typeCode.toRadixString(16).padLeft(4, '0')}';

  /// Decodes [count] elements of an elementary type. Returns a scalar for
  /// count == 1, a List otherwise.
  static Object decode(int typeCode, Uint8List bytes) {
    final size = sizes[typeCode];
    if (size == null) {
      throw CipError.client('cannot decode ${name(typeCode)}');
    }
    if (bytes.length < size || bytes.length % size != 0) {
      throw CipError.client(
          '${name(typeCode)} payload of ${bytes.length} bytes is not a '
          'multiple of $size');
    }
    final count = bytes.length ~/ size;
    final bd = ByteData.sublistView(bytes);
    Object one(int i) {
      final o = i * size;
      switch (typeCode) {
        case boolType:
          return bd.getUint8(o) != 0;
        case sint:
          return bd.getInt8(o);
        case intType:
          return bd.getInt16(o, Endian.little);
        case dint:
          return bd.getInt32(o, Endian.little);
        case lint:
          return bd.getInt64(o, Endian.little);
        case usint:
          return bd.getUint8(o);
        case uint:
          return bd.getUint16(o, Endian.little);
        case udint:
        case dword:
          return bd.getUint32(o, Endian.little);
        case ulint:
          return bd.getUint64(o, Endian.little);
        case real:
          return bd.getFloat32(o, Endian.little);
        case lreal:
          return bd.getFloat64(o, Endian.little);
        default:
          throw CipError.client('cannot decode ${name(typeCode)}');
      }
    }

    if (count == 1) return one(0);
    return List<Object>.generate(count, one);
  }

  /// Decodes the well-known Logix STRING structure: DINT length + SINT data.
  /// Returns null when [bytes] does not look like one.
  static String? decodeLogixString(Uint8List bytes) {
    if (bytes.length < 4) return null;
    final len = ByteData.sublistView(bytes).getUint32(0, Endian.little);
    if (len > bytes.length - 4) return null;
    return String.fromCharCodes(bytes.sublist(4, 4 + len));
  }

  /// Encodes one elementary value for Write Tag.
  static Uint8List encode(int typeCode, Object value) {
    final size = sizes[typeCode];
    if (size == null) {
      throw CipError.client('cannot encode ${name(typeCode)}');
    }
    final bytes = Uint8List(size);
    final bd = ByteData.sublistView(bytes);
    switch (typeCode) {
      case boolType:
        bd.setUint8(0, (value as bool) ? 0xFF : 0x00);
      case sint:
        bd.setInt8(0, value as int);
      case intType:
        bd.setInt16(0, value as int, Endian.little);
      case dint:
        bd.setInt32(0, value as int, Endian.little);
      case lint:
        bd.setInt64(0, value as int, Endian.little);
      case usint:
        bd.setUint8(0, value as int);
      case uint:
        bd.setUint16(0, value as int, Endian.little);
      case udint:
      case dword:
        bd.setUint32(0, value as int, Endian.little);
      case ulint:
        bd.setUint64(0, value as int, Endian.little);
      case real:
        bd.setFloat32(0, (value as num).toDouble(), Endian.little);
      case lreal:
        bd.setFloat64(0, (value as num).toDouble(), Endian.little);
      default:
        throw CipError.client('cannot encode ${name(typeCode)}');
    }
    return bytes;
  }
}
