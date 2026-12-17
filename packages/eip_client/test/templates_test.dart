import 'dart:typed_data';

import 'package:eip_client/src/cip/templates.dart';
import 'package:test/test.dart';

/// Builds a Get Attribute List reply for the four template attributes.
Uint8List attributeReply({
  required int handle,
  required int memberCount,
  required int definitionWords,
  required int structureSize,
}) {
  final data = ByteData(2 + (4 + 2) * 2 + (4 + 4) * 2)
    ..setUint16(0, 4, Endian.little)
    // attribute 1: structure handle
    ..setUint16(2, 1, Endian.little)
    ..setUint16(4, 0, Endian.little)
    ..setUint16(6, handle, Endian.little)
    // attribute 2: member count
    ..setUint16(8, 2, Endian.little)
    ..setUint16(10, 0, Endian.little)
    ..setUint16(12, memberCount, Endian.little)
    // attribute 4: definition size in 32-bit words
    ..setUint16(14, 4, Endian.little)
    ..setUint16(16, 0, Endian.little)
    ..setUint32(18, definitionWords, Endian.little)
    // attribute 5: structure size in bytes
    ..setUint16(22, 5, Endian.little)
    ..setUint16(24, 0, Endian.little)
    ..setUint32(26, structureSize, Endian.little);
  return data.buffer.asUint8List();
}

/// One 8-byte member entry of a template definition.
List<int> memberEntry(int info, int type, int offset) {
  final bytes = ByteData(8)
    ..setUint16(0, info, Endian.little)
    ..setUint16(2, type, Endian.little)
    ..setUint32(4, offset, Endian.little);
  return bytes.buffer.asUint8List();
}

/// A TIMER as a real controller serves it: a hidden host DINT holding the
/// EN/TT/DN bits, PRE and ACC, then the bit members.
Uint8List timerDefinition() {
  final out = BytesBuilder();
  out.add(memberEntry(0, 0x00C4, 0)); // ZZZZZZZZZZTIMER (host word)
  out.add(memberEntry(0, 0x00C4, 4)); // PRE
  out.add(memberEntry(0, 0x00C4, 8)); // ACC
  out.add(memberEntry(31, 0x00C1, 0)); // EN, bit 31 of the host word
  out.add(memberEntry(30, 0x00C1, 0)); // TT
  out.add(memberEntry(29, 0x00C1, 0)); // DN
  for (final name in [
    'TIMER;n',
    'ZZZZZZZZZZTIMER0',
    'PRE',
    'ACC',
    'EN',
    'TT',
    'DN',
  ]) {
    out.add(name.codeUnits);
    out.addByte(0);
  }
  return out.toBytes();
}

TemplateAttributes timerAttributes(Uint8List definition) =>
    TemplateAttributes.parse(attributeReply(
      handle: 0x0F82,
      memberCount: 6,
      definitionWords: (definition.length + 23 + 3) ~/ 4,
      structureSize: 12,
    ));

void main() {
  test('template attributes parse', () {
    final attributes = TemplateAttributes.parse(attributeReply(
      handle: 0x0F82,
      memberCount: 6,
      definitionWords: 30,
      structureSize: 12,
    ));
    expect(attributes.handle, 0x0F82);
    expect(attributes.memberCount, 6);
    expect(attributes.definitionBytes, 30 * 4 - 23);
    expect(attributes.structureSize, 12);
  });

  test('TIMER template parses: name, visible members, hidden host', () {
    final definition = timerDefinition();
    final template =
        CipTemplate.parse(0x123, timerAttributes(definition), definition);
    expect(template.name, 'TIMER');
    expect(template.members, hasLength(6));
    expect(template.visibleMembers.map((m) => m.name),
        ['PRE', 'ACC', 'EN', 'TT', 'DN']);
    expect(template.visibleMembers[0].typeName, 'DINT');
    expect(template.visibleMembers[2].isBitBool, isTrue);
    expect(template.isStringLike, isFalse);
  });

  test('TIMER instance decodes: PRE/ACC values and status bits', () {
    final definition = timerDefinition();
    final template =
        CipTemplate.parse(0x123, timerAttributes(definition), definition);
    // EN (bit 31) and TT (bit 30) set, DN clear; PRE 30000, ACC 12345.
    final raw = ByteData(12)
      ..setUint32(0, 0xC0000000, Endian.little)
      ..setInt32(4, 30000, Endian.little)
      ..setInt32(8, 12345, Endian.little);
    final value = template.decode(raw.buffer.asUint8List());
    expect(value, {
      'PRE': 30000,
      'ACC': 12345,
      'EN': true,
      'TT': true,
      'DN': false,
    });
  });

  test('STRING-shaped template decodes to text', () {
    final out = BytesBuilder();
    out.add(memberEntry(0, 0x00C4, 0)); // LEN
    out.add(memberEntry(82, 0x20C2, 4)); // DATA: SINT[82]
    for (final name in ['STRING;n', 'LEN', 'DATA']) {
      out.add(name.codeUnits);
      out.addByte(0);
    }
    final definition = out.toBytes();
    final template = CipTemplate.parse(
        0x0FCE,
        TemplateAttributes.parse(attributeReply(
          handle: 0x0FCE,
          memberCount: 2,
          definitionWords: (definition.length + 23 + 3) ~/ 4,
          structureSize: 88,
        )),
        definition);
    expect(template.isStringLike, isTrue);
    final raw = Uint8List(88);
    ByteData.sublistView(raw).setUint32(0, 5, Endian.little);
    raw.setRange(4, 9, 'MIX-1'.codeUnits);
    expect(template.decode(raw), {'LEN': 5, 'DATA': 'MIX-1'});
  });

  test('array member decodes as a list', () {
    final out = BytesBuilder();
    out.add(memberEntry(4, 0x20CA, 0)); // REAL[4]
    for (final name in ['QUAD;n', 'TEMPS']) {
      out.add(name.codeUnits);
      out.addByte(0);
    }
    final definition = out.toBytes();
    final template = CipTemplate.parse(
        0x200,
        TemplateAttributes.parse(attributeReply(
          handle: 0x0200,
          memberCount: 1,
          definitionWords: (definition.length + 23 + 3) ~/ 4,
          structureSize: 16,
        )),
        definition);
    final raw = ByteData(16)
      ..setFloat32(0, 1.5, Endian.little)
      ..setFloat32(4, 2.5, Endian.little)
      ..setFloat32(8, 3.5, Endian.little)
      ..setFloat32(12, 4.5, Endian.little);
    expect(template.decode(raw.buffer.asUint8List()), {
      'TEMPS': [1.5, 2.5, 3.5, 4.5]
    });
  });

  test('truncated payload skips the members it cannot decode', () {
    final definition = timerDefinition();
    final template =
        CipTemplate.parse(0x123, timerAttributes(definition), definition);
    final raw = ByteData(8)
      ..setUint32(0, 0, Endian.little)
      ..setInt32(4, 500, Endian.little);
    expect(template.decode(raw.buffer.asUint8List()),
        {'PRE': 500, 'EN': false, 'TT': false, 'DN': false});
  });
}
