/// The S7 absolute-address grammar — the spelling every Siemens
/// programmer already knows, parsed here in the driver package so UI
/// code never touches it:
///
///   DB1.DBX0.3    bit 3 of byte 0 in data block 1 (BOOL)
///   DB1.DBB4      byte (USINT)
///   DB1.DBW2      word (INT, S7 words are signed big-endian)
///   DB1.DBW2:u16  unsigned word
///   DB1.DBD4      double word (DINT)
///   DB1.DBD4:f32  REAL
///   DB1.DBD4:u32  unsigned double word
///   M0.0  MB2  MW4  MD8      flag (Merker) area, same width rules
///   I0.0  IB1  IW2  ID4      inputs (read-only; E accepted as alias)
///   Q0.0  QB1  QW2  QD4      outputs (A accepted as alias)
///
/// Case-insensitive; canonical form is uppercase. Discovery's XOR bit
/// expansion appends ".bit" to swept bytes ("MB4.3") — that spelling is
/// accepted and canonicalized to the proper "M4.3" (and "DB1.DBB4.3"
/// to "DB1.DBX4.3").
library;

import 'package:eip_client/core.dart' show TagInfo;

/// The S7 memory areas the driver reads and writes.
enum S7Area {
  dataBlock(0x84, 'DB'),
  flags(0x83, 'M'),
  inputs(0x81, 'I'),
  outputs(0x82, 'Q');

  const S7Area(this.code, this.prefix);

  /// Area code in the Read/Write Var item spec.
  final int code;
  final String prefix;

  /// The input process image is read-only from outside.
  bool get writable => this != S7Area.inputs;
}

/// Element width.
enum S7Width {
  bit(1, 'X'),
  byte(1, 'B'),
  word(2, 'W'),
  dword(4, 'D');

  const S7Width(this.byteLength, this.letter);
  final int byteLength;
  final String letter;
}

const Map<String, String> _typeBySuffix = {
  'u16': 'UINT',
  'i16': 'INT',
  'u32': 'UDINT',
  'i32': 'DINT',
  'f32': 'REAL',
};

final RegExp _dbPattern = RegExp(
  r'^db(\d{1,5})\.db([xbwd])(\d{1,5})(?:\.(\d))?(?::([a-z0-9]{3}))?$',
);
final RegExp _areaPattern = RegExp(
  r'^([miqea])([bwd])?(\d{1,5})(?:\.(\d))?(?::([a-z0-9]{3}))?$',
);

/// One parsed S7 point.
class S7Address {
  const S7Address({
    required this.area,
    required this.byteOffset,
    required this.width,
    this.dbNumber = 0,
    this.bit,
    String? typeName,
  }) : _typeName = typeName;

  final S7Area area;

  /// DB number; 0 for M/I/Q.
  final int dbNumber;

  final int byteOffset;
  final S7Width width;

  /// Bit number 0..7 for BOOL points.
  final int? bit;

  final String? _typeName;

  bool get isBit => width == S7Width.bit;
  int get byteLength => width.byteLength;
  bool get writable => area.writable;

  /// CIP-style type name the app already understands. S7 convention:
  /// words are signed, bytes unsigned.
  String get typeName {
    if (_typeName != null) return _typeName;
    return switch (width) {
      S7Width.bit => 'BOOL',
      S7Width.byte => 'USINT',
      S7Width.word => 'INT',
      S7Width.dword => 'DINT',
    };
  }

  String get canonical {
    final suffix = switch (typeName) {
      'UINT' when width == S7Width.word => ':u16',
      'UDINT' when width == S7Width.dword => ':u32',
      'REAL' => ':f32',
      _ => '',
    };
    if (area == S7Area.dataBlock) {
      final spec =
          isBit ? 'DBX$byteOffset.$bit' : 'DB${width.letter}$byteOffset';
      return 'DB$dbNumber.$spec$suffix';
    }
    final prefix = area.prefix;
    if (isBit) return '$prefix$byteOffset.$bit';
    return '$prefix${width.letter}$byteOffset$suffix';
  }

  /// [TagInfo] for the add-widget flow.
  TagInfo get tagInfo => TagInfo(name: canonical, typeName: typeName);

  /// Parses the grammar above; null when [text] is not an S7 address.
  static S7Address? tryParse(String text) {
    final lower = text.trim().toLowerCase();
    final db = _dbPattern.firstMatch(lower);
    if (db != null) {
      return _build(
        area: S7Area.dataBlock,
        dbNumber: int.parse(db.group(1)!),
        widthLetter: db.group(2)!,
        byteOffset: int.parse(db.group(3)!),
        bitText: db.group(4),
        suffix: db.group(5),
      );
    }
    final other = _areaPattern.firstMatch(lower);
    if (other != null) {
      final area = switch (other.group(1)!) {
        'm' => S7Area.flags,
        'i' || 'e' => S7Area.inputs,
        _ => S7Area.outputs, // q and the German a
      };
      return _build(
        area: area,
        dbNumber: 0,
        widthLetter: other.group(2) ?? 'x',
        byteOffset: int.parse(other.group(3)!),
        bitText: other.group(4),
        suffix: other.group(5),
      );
    }
    return null;
  }

  static S7Address? _build({
    required S7Area area,
    required int dbNumber,
    required String widthLetter,
    required int byteOffset,
    required String? bitText,
    required String? suffix,
  }) {
    if (dbNumber > 0xFFFF || byteOffset > 0xFFFF) return null;
    var width = switch (widthLetter) {
      'x' => S7Width.bit,
      'b' => S7Width.byte,
      'w' => S7Width.word,
      'd' => S7Width.dword,
      _ => null,
    };
    if (width == null) return null;

    int? bit;
    if (bitText != null) {
      // "M4.3" and the discovery spelling "MB4.3" are both bits;
      // a bit on a word/dword width is not a thing.
      if (width == S7Width.word || width == S7Width.dword) return null;
      bit = int.parse(bitText);
      if (bit > 7) return null;
      width = S7Width.bit;
    }
    if (width == S7Width.bit && bit == null) {
      // "M4" without a bit is not addressable; "DBX4" neither.
      return null;
    }

    String? typeName;
    if (suffix != null) {
      typeName = _typeBySuffix[suffix];
      if (typeName == null) return null;
      final wide =
          typeName == 'UDINT' || typeName == 'DINT' || typeName == 'REAL';
      if (width == S7Width.bit || width == S7Width.byte) return null;
      if (wide != (width == S7Width.dword)) return null;
    }

    return S7Address(
      area: area,
      dbNumber: dbNumber,
      byteOffset: byteOffset,
      width: width,
      bit: bit,
      typeName: typeName,
    );
  }

  static S7Address parse(String text) {
    final parsed = tryParse(text);
    if (parsed == null) throw FormatException('Not an S7 address: "$text"');
    return parsed;
  }

  @override
  String toString() => canonical;
}
