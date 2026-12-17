/// PLC-5 PCCC word-range read/write encoding.
///
/// PLC-5E firmwares do not reliably serve the SLC protected typed read,
/// so this path uses word-range read (CMD 0x0F FNC 0x01) and word-range
/// write (FNC 0x00) with logical ASCII addressing — a byte-for-byte port
/// of the LineKeeper gateway's plc5_pccc.py, sharing its golden frames.
///
///     fnc_data (read)  = packet_offset(2 LE) + total_trans(2 LE)
///                        + logical_ascii_addr + size(1)
///     fnc_data (write) = packet_offset(2 LE) + total_trans(2 LE)
///                        + logical_ascii_addr + words...
///     logical_ascii_addr = 0x00 '$' address 0x00
///
/// F/L element words go low word first; that byte order is isolated to
/// [plc5WordsToValue] / [plc5ValueToWords] — the single place to flip if
/// hardware testing disagrees (the gateway carries the same caveat).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'pccc_frames.dart';

const int plc5FncWordRangeWrite = 0x00;
const int plc5FncWordRangeRead = 0x01;

/// Words per element by file letter.
const Map<String, int> plc5WordsPerElement = {
  'N': 1, 'B': 1, 'S': 1, 'A': 1, 'I': 1, 'O': 1, 'D': 1, //
  'F': 2, 'L': 2,
};

/// Packet data ceiling ~244 bytes -> keep ranges at or below 100 words.
const int plc5MaxWordsPerRead = 100;

/// `N7:0` -> `00 24 4E 37 3A 30 00`.
Uint8List plc5LogicalAscii(String address) {
  final out = BytesBuilder();
  out.addByte(0x00);
  out.addByte(0x24); // '$'
  out.add(ascii.encode(address));
  out.addByte(0x00);
  return out.toBytes();
}

Uint8List buildPlc5WordRangeRead(int tns, String address, int words) {
  if (words < 1 || words > 255) {
    throw PcccError('word count $words out of range');
  }
  final out = BytesBuilder();
  out.addByte(0x00); // packet offset
  out.addByte(0x00);
  out.addByte(words & 0xFF); // total transaction
  out.addByte((words >> 8) & 0xFF);
  out.add(plc5LogicalAscii(address));
  out.addByte(words);
  return buildPcccRequest(
      cmd: pcccCmdReadWrite,
      tns: tns,
      fnc: plc5FncWordRangeRead,
      data: out.toBytes());
}

Uint8List buildPlc5WordRangeWrite(int tns, String address, List<int> words) {
  if (words.isEmpty) {
    throw PcccError('nothing to write');
  }
  final out = BytesBuilder();
  out.addByte(0x00); // packet offset
  out.addByte(0x00);
  out.addByte(words.length & 0xFF); // total transaction
  out.addByte((words.length >> 8) & 0xFF);
  out.add(plc5LogicalAscii(address));
  for (final word in words) {
    out.addByte(word & 0xFF);
    out.addByte((word >> 8) & 0xFF);
  }
  return buildPcccRequest(
      cmd: pcccCmdReadWrite,
      tns: tns,
      fnc: plc5FncWordRangeWrite,
      data: out.toBytes());
}

/// Reply payload -> 16-bit words (a trailing odd byte is dropped).
List<int> plc5WordsFromBytes(Uint8List payload) {
  final even = payload.length & ~1;
  final bd = ByteData.sublistView(payload);
  return [
    for (var i = 0; i < even; i += 2) bd.getUint16(i, Endian.little),
  ];
}

/// Raw element words -> typed value, by file letter.
Object plc5WordsToValue(List<int> words, String letter) {
  if (letter == 'F') {
    final bd = ByteData(4)
      ..setUint16(0, words[0], Endian.little)
      ..setUint16(2, words.length > 1 ? words[1] : 0, Endian.little);
    final value = bd.getFloat32(0, Endian.little);
    return double.parse(value.toStringAsFixed(6));
  }
  if (letter == 'L') {
    final bd = ByteData(4)
      ..setUint16(0, words[0], Endian.little)
      ..setUint16(2, words.length > 1 ? words[1] : 0, Endian.little);
    return bd.getInt32(0, Endian.little);
  }
  // 16-bit signed for the word files.
  final bd = ByteData(2)..setUint16(0, words[0] & 0xFFFF, Endian.little);
  return bd.getInt16(0, Endian.little);
}

List<int> plc5ValueToWords(Object value, String letter) {
  if (letter == 'F') {
    final bd = ByteData(4)
      ..setFloat32(0, (value as num).toDouble(), Endian.little);
    return [bd.getUint16(0, Endian.little), bd.getUint16(2, Endian.little)];
  }
  if (letter == 'L') {
    final bd = ByteData(4)..setInt32(0, (value as num).toInt(), Endian.little);
    return [bd.getUint16(0, Endian.little), bd.getUint16(2, Endian.little)];
  }
  final bd = ByteData(2)..setInt16(0, (value as num).toInt(), Endian.little);
  return [bd.getUint16(0, Endian.little)];
}
