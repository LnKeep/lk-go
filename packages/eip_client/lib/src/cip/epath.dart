import 'dart:convert';
import 'dart:typed_data';

import 'cip_status.dart';

/// Encodes a Logix tag path ("Program:Main.Counter[3].Preset") into a
/// padded CIP EPATH: ANSI extended symbol segments (0x91) for names,
/// element segments (0x28/0x29/0x2A) for array indices.
Uint8List encodeSymbolicPath(String tagPath) {
  if (tagPath.isEmpty) throw CipError.client('empty tag path');
  final out = BytesBuilder();
  for (final part in tagPath.split('.')) {
    final match = RegExp(r'^([^\[\]]+)(\[(\d+(,\d+)*)\])?$').firstMatch(part);
    if (match == null) throw CipError.client('bad tag path segment "$part"');
    final name = match.group(1)!;
    final nameBytes = ascii.encode(name);
    if (nameBytes.isEmpty || nameBytes.length > 255) {
      throw CipError.client('bad tag name length in "$part"');
    }
    out.addByte(0x91);
    out.addByte(nameBytes.length);
    out.add(nameBytes);
    if (nameBytes.length.isOdd) out.addByte(0x00);

    final indices = match.group(3);
    if (indices != null) {
      for (final raw in indices.split(',')) {
        final index = int.parse(raw);
        if (index <= 0xFF) {
          out.addByte(0x28);
          out.addByte(index);
        } else if (index <= 0xFFFF) {
          out.addByte(0x29);
          out.addByte(0x00);
          final b = ByteData(2)..setUint16(0, index, Endian.little);
          out.add(b.buffer.asUint8List());
        } else {
          out.addByte(0x2A);
          out.addByte(0x00);
          final b = ByteData(4)..setUint32(0, index, Endian.little);
          out.add(b.buffer.asUint8List());
        }
      }
    }
  }
  return out.toBytes();
}

/// Logical path to a class/instance, e.g. the Symbol Object (0x6B).
Uint8List encodeLogicalPath(int classId, int instanceId) {
  final out = BytesBuilder();
  if (classId <= 0xFF) {
    out.addByte(0x20);
    out.addByte(classId);
  } else {
    out.addByte(0x21);
    out.addByte(0x00);
    final b = ByteData(2)..setUint16(0, classId, Endian.little);
    out.add(b.buffer.asUint8List());
  }
  if (instanceId <= 0xFF) {
    out.addByte(0x24);
    out.addByte(instanceId);
  } else if (instanceId <= 0xFFFF) {
    out.addByte(0x25);
    out.addByte(0x00);
    final b = ByteData(2)..setUint16(0, instanceId, Endian.little);
    out.add(b.buffer.asUint8List());
  } else {
    out.addByte(0x26);
    out.addByte(0x00);
    final b = ByteData(4)..setUint32(0, instanceId, Endian.little);
    out.add(b.buffer.asUint8List());
  }
  return out.toBytes();
}

/// Logical path to one attribute of a class instance — Get Attribute
/// Single targets (drive parameters, identity fields).
Uint8List encodeLogicalAttributePath(
    int classId, int instanceId, int attributeId) {
  final out = BytesBuilder();
  out.add(encodeLogicalPath(classId, instanceId));
  if (attributeId <= 0xFF) {
    out.addByte(0x30);
    out.addByte(attributeId);
  } else {
    out.addByte(0x31);
    out.addByte(0x00);
    final b = ByteData(2)..setUint16(0, attributeId, Endian.little);
    out.add(b.buffer.asUint8List());
  }
  return out.toBytes();
}
