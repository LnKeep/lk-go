import 'dart:typed_data';

import 'package:eip_client/src/cip/tag_list.dart';
import 'package:test/test.dart';

Uint8List entryBytes(int instance, String name, int symbolType,
    {List<int> dims = const [0, 0, 0]}) {
  final nameBytes = name.codeUnits;
  final bytes = Uint8List(6 + nameBytes.length + 2 + 12);
  final bd = ByteData.sublistView(bytes);
  bd.setUint32(0, instance, Endian.little);
  bd.setUint16(4, nameBytes.length, Endian.little);
  bytes.setRange(6, 6 + nameBytes.length, nameBytes);
  bd.setUint16(6 + nameBytes.length, symbolType, Endian.little);
  for (var d = 0; d < 3; d++) {
    bd.setUint32(6 + nameBytes.length + 2 + d * 4, dims[d], Endian.little);
  }
  return bytes;
}

void main() {
  test('request bytes for controller scope from instance 0', () {
    expect(TagListRequest.build(0), [
      0x55, 0x02, // service, path words
      0x20, 0x6B, 0x24, 0x00, // Symbol Object, instance 0
      0x03, 0x00, 0x01, 0x00, 0x02, 0x00, 0x08, 0x00, // attrs 1, 2, 8
    ]);
  });

  test('request scoped to a program prefixes the symbolic segment', () {
    final bytes = TagListRequest.build(5, program: 'Program:Main');
    expect(bytes.sublist(0, 2), [0x55, 0x09]); // 7 + 2 words
    expect(bytes.sublist(2, 4), [0x91, 0x0C]);
  });

  test('parses entries and classifies them', () {
    final data = Uint8List.fromList([
      ...entryBytes(1, 'Speed', 0x00C4), // DINT scalar
      ...entryBytes(7, 'Temps', 0x20CA, dims: [8, 0, 0]), // REAL[8]
      ...entryBytes(9, 'Recipe', 0x8FAB), // structure
      ...entryBytes(12, 'Program:Main', 0x1068),
      ...entryBytes(15, '__RESERVED', 0x00C1),
    ]);
    final entries = parseTagListData(data);
    expect(entries.length, 5);

    expect(entries[0].name, 'Speed');
    expect(entries[0].typeCode, 0x00C4);
    expect(entries[0].dimensions, 0);
    expect(entries[0].isStructure, false);
    expect(entries[0].isSystem, false);

    expect(entries[1].dimensions, 1);
    expect(entries[1].elementCount, 8);

    expect(entries[2].isStructure, true);
    expect(entries[2].typeCode, 0x0FAB);

    expect(entries[3].isProgram, true);
    expect(entries[3].isSystem, false);

    expect(entries[4].isSystem, true);
  });

  test('alias BOOL carries its bit position in bits 8..10', () {
    // 0x02C1: atomic BOOL, bit 2 of the backing word — the low byte
    // alone names the type.
    final entries = parseTagListData(entryBytes(3, 'Motor_Run_PB', 0x02C1));
    expect(entries.single.isStructure, false);
    expect(entries.single.typeCode, 0x00C1);
  });

  test('I/O tags with colons stay visible', () {
    final entries = parseTagListData(Uint8List.fromList([
      ...entryBytes(20, 'Local:1:I', 0x8F01),
      ...entryBytes(21, 'Local:1:O', 0x8F02),
    ]));
    expect(entries[0].isSystem, false);
    expect(entries[0].isProgram, false);
    expect(entries[1].isSystem, false);
  });
}
