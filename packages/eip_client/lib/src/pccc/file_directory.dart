/// SLC / MicroLogix data-file directory discovery.
///
/// The processor's file table lives in system file 0; its layout varies by
/// catalog family. Both the layouts and the parse walk are ported from
/// pycomm3 1.2.16 (slc_driver.py), the only field-proven reference:
/// processor type via CMD 0x06 FNC 0x03, directory size and contents via
/// FNC 0xA1 protected typed logical read with 2 address fields.
library;

import 'dart:typed_data';

import 'pccc_frames.dart';
import 'slc_codec.dart';

/// System-file-0 layout constants for one catalog family.
class Sys0Layout {
  const Sys0Layout({
    required this.filePosition,
    required this.rowSize,
    required this.fileTypeCode,
    required this.sizeElement,
    required this.sizeLength,
    this.sizeConst = 0,
  });

  /// Byte offset of the first file row within file 0.
  final int filePosition;

  /// Bytes per file row.
  final int rowSize;

  /// The wire file-type code file 0 answers to on this family.
  final int fileTypeCode;

  /// Element number holding the directory size.
  final int sizeElement;

  /// Byte size of the size read.
  final int sizeLength;

  /// Constant the reported size overshoots by (MicroLogix 1100-1400).
  final int sizeConst;
}

/// Catalog prefix (first 4 chars of the processor type) -> layout.
/// The SLC 5/05 layout is the default for unknown prefixes.
Sys0Layout sys0LayoutFor(String processorType) {
  final prefix =
      processorType.length >= 4 ? processorType.substring(0, 4) : processorType;
  switch (prefix) {
    case '1761': // MicroLogix 1000 (untested in pycomm3 as well)
      return const Sys0Layout(
          filePosition: 93,
          rowSize: 8,
          fileTypeCode: 0x00,
          sizeElement: 0x23,
          sizeLength: 0x04);
    case '1762': // MicroLogix 1200
    case '1763': // MicroLogix 1100
    case '1764': // MicroLogix 1500
      return const Sys0Layout(
          filePosition: 233,
          rowSize: 10,
          fileTypeCode: 0x02,
          sizeElement: 0x28,
          sizeLength: 0x08,
          sizeConst: 19968);
    case '1766': // MicroLogix 1400
      return const Sys0Layout(
          filePosition: 233,
          rowSize: 10,
          fileTypeCode: 0x03,
          sizeElement: 0x2B,
          sizeLength: 0x08,
          sizeConst: 19968);
    default: // SLC 5/05 and friends
      return const Sys0Layout(
          filePosition: 79,
          rowSize: 10,
          fileTypeCode: 0x01,
          sizeElement: 0x23,
          sizeLength: 0x04);
  }
}

/// CMD 0x06 FNC 0x03 diagnostic status — the reply carries the catalog
/// string ("1766-L32BXB ...") at bytes 5..16 of the payload.
Uint8List buildProcessorTypeRequest(int tns) =>
    buildPcccRequest(cmd: pcccCmdDiagnostic, tns: tns, fnc: 0x03);

String parseProcessorType(Uint8List payload) {
  if (payload.length < 16) {
    throw PcccError('diagnostic status reply too short');
  }
  final chars = <int>[
    for (var i = 5; i < 16; i++)
      if (payload[i] >= 0x20 && payload[i] < 0x7F) payload[i]
  ];
  final type = String.fromCharCodes(chars).trim();
  if (type.isEmpty) {
    throw PcccError('diagnostic status reply had no processor type');
  }
  return type;
}

/// FNC 0xA1 read of the directory-size element of file 0.
Uint8List buildDirectorySizeRequest(int tns, Sys0Layout layout) =>
    buildPcccRequest(
        cmd: pcccCmdReadWrite,
        tns: tns,
        fnc: slcFncDirectoryRead,
        data: [
          layout.sizeLength,
          0x00, // file number
          layout.fileTypeCode,
          layout.sizeElement,
        ]);

int parseDirectorySize(Uint8List payload, Sys0Layout layout) {
  if (payload.length < 2) {
    throw PcccError('directory size reply too short');
  }
  return (payload[0] | (payload[1] << 8)) - layout.sizeConst;
}

/// FNC 0xA1 read of one chunk of file 0. [offsetWords] is in 16-bit words;
/// offsets past 255 use the DF1 0xFF + 16-bit escape (pycomm3-proven).
Uint8List buildDirectoryChunkRequest(
    int tns, Sys0Layout layout, int offsetWords, int sizeBytes) {
  final data = <int>[
    sizeBytes,
    0x00, // file number
    layout.fileTypeCode,
  ];
  if (offsetWords < 256) {
    data.add(offsetWords);
  } else {
    data
      ..add(0xFF)
      ..add(offsetWords & 0xFF)
      ..add((offsetWords >> 8) & 0xFF);
  }
  return buildPcccRequest(
      cmd: pcccCmdReadWrite, tns: tns, fnc: slcFncDirectoryRead, data: data);
}

const Map<int, String> _typeCodeLetters = {
  0x89: 'N',
  0x85: 'B',
  0x86: 'T',
  0x87: 'C',
  0x84: 'S',
  0x8A: 'F',
  0x8D: 'ST',
  0x8E: 'A',
  0x88: 'R',
  0x82: 'O',
  0x83: 'I',
  0x91: 'L',
};

/// Walks the accumulated file 0 bytes and returns file name -> element
/// count ("N7" -> 50). File numbers advance on known types and on the
/// reserved 0x81 rows that stand in for skipped numbers.
Map<String, int> parseFile0(Sys0Layout layout, Uint8List data) {
  final files = <String, int>{};
  var position = layout.filePosition;
  var fileNumber = 0;
  while (position < data.length) {
    final code = data[position];
    final letter = _typeCodeLetters[code];
    if (letter != null && position + 2 < data.length) {
      final elementSize = slcElementSizes[letter] ?? 2;
      final fileSize = data[position + 1] | (data[position + 2] << 8);
      // The status file is addressed bare (S:n) regardless of file number.
      final name = letter == 'S' ? 'S' : '$letter$fileNumber';
      files[name] = fileSize ~/ elementSize;
    }
    if (letter != null || code == 0x81) {
      fileNumber += 1;
    }
    position += layout.rowSize;
  }
  return files;
}
