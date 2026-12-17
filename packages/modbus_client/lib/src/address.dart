/// The Modbus address grammar shared by every app surface (and, later,
/// the Pi gateway): parsing lives here in the driver package, never in
/// UI code.
///
/// Modbus has no tag names — a point is an area + a number, plus how to
/// read it:
///
///   co34        coil 34 (read/write bit)
///   di12        discrete input 12 (read-only bit)
///   hr100       holding register 100 (read/write word, unsigned)
///   ir5         input register 5 (read-only word, unsigned)
///   %MW100      Schneider notation, alias for hr100
///   hr100:i16   signed 16-bit
///   hr100:u16   unsigned 16-bit (the default, canonical form omits it)
///   hr100:i32   signed 32-bit — two registers, see word order
///   hr100:u32   unsigned 32-bit
///   hr100:f32   IEEE-754 float — two registers
///   hr100.3     bit 3 of holding register 100 (read; write = RMW)
///
/// Case-insensitive; [ModbusAddress.canonical] is the lowercase form
/// with the default type omitted.
library;

import 'package:eip_client/core.dart' show TagInfo;

/// The four Modbus data areas.
enum ModbusArea {
  coil('co'),
  discreteInput('di'),
  holdingRegister('hr'),
  inputRegister('ir');

  const ModbusArea(this.prefix);
  final String prefix;

  bool get isRegister =>
      this == ModbusArea.holdingRegister || this == ModbusArea.inputRegister;

  /// Coils and holding registers accept writes; inputs never do.
  bool get writable =>
      this == ModbusArea.coil || this == ModbusArea.holdingRegister;
}

/// How a register (pair) is interpreted.
enum ModbusType {
  bit('BOOL', 1),
  int16('INT', 1),
  uint16('UINT', 1),
  int32('DINT', 2),
  uint32('UDINT', 2),
  float32('REAL', 2);

  const ModbusType(this.typeName, this.registerCount);

  /// The CIP-style type name the rest of the app already understands.
  final String typeName;
  final int registerCount;
}

const Map<String, ModbusType> _typeSuffixes = {
  'i16': ModbusType.int16,
  'u16': ModbusType.uint16,
  'i32': ModbusType.int32,
  'u32': ModbusType.uint32,
  'f32': ModbusType.float32,
};

final RegExp _pattern = RegExp(
  r'^(co|di|hr|ir|%mw)\s*(\d{1,5})(?::([a-z0-9]{3})|\.(\d{1,2}))?$',
);

/// One parsed Modbus point.
class ModbusAddress {
  const ModbusAddress({
    required this.area,
    required this.offset,
    this.type = ModbusType.uint16,
    this.bit,
  });

  final ModbusArea area;

  /// Zero-based offset inside the area (the protocol-level address).
  final int offset;

  final ModbusType type;

  /// Bit number inside a register (0..15); null for whole values.
  final int? bit;

  bool get isBit => bit != null || !area.isRegister;

  /// Registers (or bits) this point occupies on the wire.
  int get count => area.isRegister ? type.registerCount : 1;

  /// Whether the device would accept a write here. Input areas are
  /// read-only by the protocol itself.
  bool get writable => area.writable;

  /// Type name shown in the UI ("BOOL", "UINT", "REAL", ...).
  String get typeName => isBit ? ModbusType.bit.typeName : type.typeName;

  /// Lowercase canonical spelling; the default u16 type is omitted.
  String get canonical {
    final base = '${area.prefix}$offset';
    if (bit != null) return '$base.$bit';
    if (!area.isRegister || type == ModbusType.uint16) return base;
    final suffix =
        _typeSuffixes.entries.firstWhere((entry) => entry.value == type).key;
    return '$base:$suffix';
  }

  /// [TagInfo] for the add-widget flow.
  TagInfo get tagInfo => TagInfo(name: canonical, typeName: typeName);

  /// Parses the grammar above; null when [text] is not a Modbus address.
  static ModbusAddress? tryParse(String text) {
    final match = _pattern.firstMatch(text.trim().toLowerCase());
    if (match == null) return null;
    final area = switch (match.group(1)!) {
      'co' => ModbusArea.coil,
      'di' => ModbusArea.discreteInput,
      'ir' => ModbusArea.inputRegister,
      // 'hr' and the Schneider '%MW' alias.
      _ => ModbusArea.holdingRegister,
    };
    final offset = int.parse(match.group(2)!);
    if (offset > 0xFFFF) return null;

    final suffix = match.group(3);
    final bitText = match.group(4);
    if ((suffix != null || bitText != null) && !area.isRegister) return null;

    var type = ModbusType.uint16;
    if (suffix != null) {
      final parsed = _typeSuffixes[suffix];
      if (parsed == null) return null;
      type = parsed;
    }

    int? bit;
    if (bitText != null) {
      bit = int.parse(bitText);
      if (bit > 15) return null;
    }

    if (offset + (area.isRegister ? type.registerCount : 1) - 1 > 0xFFFF) {
      return null;
    }
    return ModbusAddress(area: area, offset: offset, type: type, bit: bit);
  }

  static ModbusAddress parse(String text) {
    final parsed = tryParse(text);
    if (parsed == null) {
      throw FormatException('Not a Modbus address: "$text"');
    }
    return parsed;
  }

  @override
  String toString() => canonical;
}
