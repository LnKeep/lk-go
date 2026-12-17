import 'dart:convert';
import 'dart:typed_data';

import 'cip_status.dart';
import 'epath.dart';
import 'message_router.dart';

/// Tag list browsing: Get Instance Attribute List (0x55) on the
/// Symbol Object (class 0x6B), attributes 1 (name), 2 (symbol type)
/// and 8 (array dimensions).
class TagListRequest {
  /// [startInstance] is where to resume after a partial reply.
  /// [program] scopes the request to one program ("Program:Main").
  static Uint8List build(int startInstance, {String? program}) {
    final path = BytesBuilder();
    if (program != null) {
      path.add(encodeSymbolicPath(program));
    }
    path.add(encodeLogicalPath(0x6B, startInstance));
    final data = ByteData(8)
      ..setUint16(0, 3, Endian.little) // attribute count
      ..setUint16(2, 1, Endian.little) // attribute 1: symbol name
      ..setUint16(4, 2, Endian.little) // attribute 2: symbol type
      ..setUint16(6, 8, Endian.little); // attribute 8: array dimensions
    return CipRequest.build(CipService.getInstanceAttributeList, path.toBytes(),
        data.buffer.asUint8List());
  }
}

/// One raw entry of a tag list reply.
class SymbolEntry {
  SymbolEntry(this.instanceId, this.name, this.symbolType);

  final int instanceId;
  final String name;
  final int symbolType;

  /// Element counts per dimension (attribute 8); zeros for scalars.
  List<int> arrayDimensions = const [0, 0, 0];

  /// The template instance for structures (bits 0..11), or the
  /// elementary type code for atomic tags. Atomic BOOLs carry their bit
  /// position in bits 8..10, so only the low byte names the type.
  int get typeCode => isStructure ? symbolType & 0x0FFF : symbolType & 0x00FF;

  bool get isStructure => symbolType & 0x8000 != 0;

  /// 0 for scalars, 1..3 for arrays.
  int get dimensions => (symbolType >> 13) & 0x03;

  /// Element count of a 1-D array (0 when unknown or not 1-D).
  int get elementCount => dimensions == 1 ? arrayDimensions[0] : 0;

  /// Program entries in the controller-scope list; browse each one
  /// separately to get its program-scoped tags.
  bool get isProgram => name.startsWith('Program:');

  /// Reserved/internal symbols the UI should hide. Names with colons
  /// stay visible: that is where the I/O tags live (Local:1:I, ...).
  bool get isSystem =>
      !isProgram && (symbolType & 0x1000 != 0 || name.startsWith('__'));
}

/// Parses the data of one (possibly partial) tag list reply.
List<SymbolEntry> parseTagListData(Uint8List data) {
  final entries = <SymbolEntry>[];
  final bd = ByteData.sublistView(data);
  var offset = 0;
  while (offset < data.length) {
    if (offset + 6 > data.length) {
      throw CipError.client('tag list reply truncated at entry header');
    }
    final instanceId = bd.getUint32(offset, Endian.little);
    final nameLength = bd.getUint16(offset + 4, Endian.little);
    offset += 6;
    if (offset + nameLength + 2 + 12 > data.length) {
      throw CipError.client('tag list reply truncated inside an entry');
    }
    final name = ascii.decode(data.sublist(offset, offset + nameLength),
        allowInvalid: true);
    offset += nameLength;
    final symbolType = bd.getUint16(offset, Endian.little);
    offset += 2;
    final dimensions = [
      for (var d = 0; d < 3; d++) bd.getUint32(offset + d * 4, Endian.little),
    ];
    offset += 12;
    entries.add(SymbolEntry(instanceId, name, symbolType)
      ..arrayDimensions = dimensions);
  }
  return entries;
}
