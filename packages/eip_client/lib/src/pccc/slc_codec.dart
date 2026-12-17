/// SLC-500 / MicroLogix protected typed logical read/write encoding.
///
/// Requests ride the shared Execute PCCC skeleton (pccc_frames.dart):
/// FNC 0xA2 protected typed logical read with 3 address fields, FNC 0xAA
/// plain typed write, FNC 0xAB masked write for atomic single-bit writes.
///
/// Reads always start at the element: member and bit values are extracted
/// client-side from the returned words (the pycomm3-proven pattern).
/// Writes address the member via the sub-element field per the DF1 manual
/// (1770-6.5.16) — flagged for hardware verification in the release notes.
library;

import 'dart:typed_data';

import 'pccc_frames.dart';
import 'slc_address.dart';

/// FNC codes.
const int slcFncTypedRead = 0xA2;
const int slcFncTypedWrite = 0xAA;
const int slcFncMaskedWrite = 0xAB;
const int slcFncDirectoryRead = 0xA1;

/// File letter -> PCCC file type code on the wire.
const Map<String, int> slcFileTypeCodes = {
  'N': 0x89,
  'B': 0x85,
  'T': 0x86,
  'C': 0x87,
  'S': 0x84,
  'F': 0x8A,
  'ST': 0x8D,
  'A': 0x8E,
  'R': 0x88,
  'O': 0x82,
  'I': 0x83,
  'L': 0x91,
};

/// File letter -> element size in bytes.
const Map<String, int> slcElementSizes = {
  'N': 2,
  'B': 2,
  'S': 2,
  'A': 2,
  'O': 2,
  'I': 2,
  'F': 4,
  'L': 4,
  'T': 6,
  'C': 6,
  'R': 6,
  'ST': 84,
};

/// Word members (T/C/R) -> sub-element number used in write addressing.
const Map<String, int> slcWordMemberCodes = {
  'PRE': 1,
  'ACC': 2,
  'LEN': 1,
  'POS': 2,
};

/// Word members -> byte offset of their word within the 6-byte element.
const Map<String, int> slcWordMemberOffsets = {
  'PRE': 2,
  'ACC': 4,
  'LEN': 2,
  'POS': 4,
};

/// Boolean members -> bit position within the element's control word.
const Map<String, int> slcBoolMemberBits = {
  'EN': 15,
  'TT': 14,
  'DN': 13,
  'CU': 15,
  'CD': 14,
  'OV': 12,
  'UN': 11,
  'UA': 10,
  'EU': 14,
  'EM': 12,
  'ER': 11,
  'UL': 10,
  'IN': 9,
  'FD': 8,
};

void _addField(BytesBuilder out, int value, String what) {
  if (value < 0 || value > 0xFFFF) {
    throw PcccError('$what $value out of range');
  }
  if (value < 0xFF) {
    out.addByte(value);
  } else {
    // DF1 escape: 0xFF marks a 16-bit little-endian field.
    out.addByte(0xFF);
    out.addByte(value & 0xFF);
    out.addByte((value >> 8) & 0xFF);
  }
}

Uint8List _addressFields(SlcAddress address,
    {required int byteSize, required int subElement}) {
  final typeCode = slcFileTypeCodes[address.letter];
  if (typeCode == null) {
    throw PcccError('file type ${address.letter} has no PCCC type code');
  }
  if (byteSize < 1 || byteSize > 0xF4) {
    throw PcccError('byte size $byteSize out of range');
  }
  final fileNumber = address.wireFileNumber;
  if (fileNumber > 0xFE) {
    throw PcccError('file number $fileNumber out of range');
  }
  final out = BytesBuilder();
  out.addByte(byteSize);
  out.addByte(fileNumber);
  out.addByte(typeCode);
  _addField(out, address.element, 'element');
  _addField(out, subElement, 'sub-element');
  return out.toBytes();
}

/// The sub-element the read frame carries: the I/O image word when
/// present, otherwise 0 — members and bits are extracted client-side.
int slcReadSubElement(SlcAddress address) => address.word ?? 0;

/// Bytes one read of this address must fetch, starting at the element.
int slcReadByteSize(SlcAddress address, {int elementCount = 1}) {
  final size = slcElementSizes[address.letter] ?? 2;
  return size * elementCount;
}

/// FNC 0xA2 protected typed logical read of [elementCount] elements
/// starting at [address]'s element.
Uint8List buildSlcTypedRead(int tns, SlcAddress address,
    {int elementCount = 1}) {
  return buildPcccRequest(
    cmd: pcccCmdReadWrite,
    tns: tns,
    fnc: slcFncTypedRead,
    data: _addressFields(address,
        byteSize: slcReadByteSize(address, elementCount: elementCount),
        subElement: slcReadSubElement(address)),
  );
}

/// FNC 0xAA plain typed write of [valueBytes] to [address].
/// Word members (PRE/ACC/LEN/POS) are addressed via the sub-element field.
Uint8List buildSlcTypedWrite(
    int tns, SlcAddress address, List<int> valueBytes) {
  final member = address.member;
  final sub = member != null
      ? (slcWordMemberCodes[member] ??
          (throw PcccError('member .$member is not writable')))
      : (address.word ?? 0);
  final out = BytesBuilder();
  out.add(
      _addressFields(address, byteSize: valueBytes.length, subElement: sub));
  out.add(valueBytes);
  return buildPcccRequest(
    cmd: pcccCmdReadWrite,
    tns: tns,
    fnc: slcFncTypedWrite,
    data: out.toBytes(),
  );
}

/// FNC 0xAB masked write setting or clearing one bit of a word — atomic,
/// so a forced bit never races the processor's own word writes.
Uint8List buildSlcMaskedBitWrite(
    int tns, SlcAddress address, int bit, bool on) {
  if (bit < 0 || bit > 15) {
    throw PcccError('bit $bit out of range 0-15');
  }
  final mask = 1 << bit;
  final word = on ? mask : 0;
  final out = BytesBuilder();
  out.add(_addressFields(address, byteSize: 2, subElement: address.word ?? 0));
  out.addByte(mask & 0xFF);
  out.addByte((mask >> 8) & 0xFF);
  out.addByte(word & 0xFF);
  out.addByte((word >> 8) & 0xFF);
  return buildPcccRequest(
    cmd: pcccCmdReadWrite,
    tns: tns,
    fnc: slcFncMaskedWrite,
    data: out.toBytes(),
  );
}

/// Decodes one plain element's bytes by file letter.
Object decodeSlcElement(String letter, Uint8List bytes) {
  final bd = ByteData.sublistView(bytes);
  switch (letter) {
    case 'F':
      if (bytes.length < 4) throw PcccError('short REAL element');
      return bd.getFloat32(0, Endian.little);
    case 'L':
      if (bytes.length < 4) throw PcccError('short DINT element');
      return bd.getInt32(0, Endian.little);
    case 'ST':
      return decodeSlcString(bytes);
    default:
      if (bytes.length < 2) throw PcccError('short element');
      return bd.getInt16(0, Endian.little);
  }
}

/// Encodes a typed value into element bytes by file letter.
Uint8List encodeSlcValue(String letter, Object value) {
  switch (letter) {
    case 'F':
      final bd = ByteData(4)
        ..setFloat32(0, (value as num).toDouble(), Endian.little);
      return bd.buffer.asUint8List();
    case 'L':
      final bd = ByteData(4)
        ..setInt32(0, (value as num).toInt(), Endian.little);
      return bd.buffer.asUint8List();
    default:
      final bd = ByteData(2)
        ..setInt16(0, (value as num).toInt(), Endian.little);
      return bd.buffer.asUint8List();
  }
}

/// SLC string files store ASCII as arrays of 16-bit words with the bytes
/// of each word swapped ('AB' -> 0x4241). Layout: UINT length + 82 bytes.
String decodeSlcString(Uint8List bytes) {
  if (bytes.length < 2) throw PcccError('short ST element');
  final length = bytes[0] | (bytes[1] << 8);
  final raw = Uint8List.fromList(bytes.sublist(2));
  if (raw.length.isOdd) {
    // Defensive: align to whole words before swapping.
    final padded = Uint8List(raw.length + 1)..setAll(0, raw);
    return _swappedAscii(padded, length);
  }
  return _swappedAscii(raw, length);
}

String _swappedAscii(Uint8List raw, int length) {
  final swapped = Uint8List(raw.length);
  for (var i = 0; i + 1 < raw.length; i += 2) {
    swapped[i] = raw[i + 1];
    swapped[i + 1] = raw[i];
  }
  final n = length < swapped.length ? length : swapped.length;
  final chars = <int>[
    for (var i = 0; i < n; i++)
      if (swapped[i] >= 0x20 && swapped[i] < 0x7F) swapped[i]
  ];
  return String.fromCharCodes(chars);
}

/// Extracts the value of [address] from its element's bytes: plain
/// elements decode by type, members and bits come out of the words.
Object extractSlcValue(SlcAddress address, Uint8List elementBytes) {
  final bd = ByteData.sublistView(elementBytes);
  final member = address.member;
  if (member != null) {
    final wordOffset = slcWordMemberOffsets[member];
    if (wordOffset != null) {
      if (elementBytes.length < wordOffset + 2) {
        throw PcccError('short ${address.letter} element');
      }
      return bd.getInt16(wordOffset, Endian.little);
    }
    final bit = slcBoolMemberBits[member];
    if (bit == null) throw PcccError('unknown member .$member');
    if (elementBytes.length < 2) throw PcccError('short element');
    final control = bd.getUint16(0, Endian.little);
    return (control >> bit) & 1 == 1;
  }
  final bit = address.bit;
  if (bit != null) {
    if (elementBytes.length < 2) throw PcccError('short element');
    final word = bd.getUint16(0, Endian.little);
    return (word >> bit) & 1 == 1;
  }
  return decodeSlcElement(address.letter, elementBytes);
}
