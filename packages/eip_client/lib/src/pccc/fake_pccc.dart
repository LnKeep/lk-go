import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../eip/encapsulation.dart';
import 'file_directory.dart';
import 'slc_codec.dart';

class _Sts implements Exception {
  _Sts(this.code);
  final int code;
}

/// A fake legacy Allen-Bradley processor: real TCP 44818 framing,
/// behavioral PCCC. It re-parses every request the way a PLC would, so
/// driver and app tests exercise the real encoding end to end (the
/// FakeLogix pattern, without the Unconnected Send unwrap — PCCC goes
/// straight to the message router).
class FakePcccServer {
  /// SLC data files by name ('N7', 'S', 'ST9'), raw element bytes.
  final Map<String, Uint8List> slcFiles = {};

  /// PLC-5 data files by prefix, flat 16-bit words (elements * wpe).
  final Map<String, List<int>> plc5Files = {};

  String? processorType;
  Uint8List? directoryData;
  Sys0Layout? directoryLayout;

  /// When set, multi-element typed reads answer STS 0x10 (old firmware).
  bool rejectRanges = false;

  /// Every PCCC FNC seen, in order (CMD 0x06 recorded as -1).
  final List<int> fncs = [];

  late final ServerSocket _server;
  int get port => _server.port;

  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((socket) {
      final buffer = BytesBuilder();
      socket.listen((chunk) {
        buffer.add(chunk);
        var bytes = buffer.toBytes();
        while (true) {
          final length = EncapPacket.packetLength(bytes);
          if (length == null) break;
          final packet = EncapPacket.decode(bytes);
          bytes = Uint8List.sublistView(bytes, length);
          _handle(socket, packet);
        }
        buffer.clear();
        buffer.add(bytes);
      });
    });
  }

  Future<void> stop() => _server.close();

  void _handle(Socket socket, EncapPacket packet) {
    if (packet.command == EncapCommand.registerSession) {
      socket.add(EncapPacket(
        command: EncapCommand.registerSession,
        sessionHandle: 0x11223344,
        data: packet.data,
      ).encode());
      return;
    }
    if (packet.command != EncapCommand.sendRRData) return;
    final cip = packet.unpackSendRRData();
    if (cip.isEmpty || cip[0] != 0x4B) {
      // Not Execute PCCC — answer "service not supported".
      final service = cip.isEmpty ? 0 : cip[0];
      socket.add(EncapPacket.sendRRData(
              0x11223344, Uint8List.fromList([service | 0x80, 0, 0x08, 0]))
          .encode());
      return;
    }
    final pathWords = cip[1];
    final frame = Uint8List.sublistView(cip, 2 + pathWords * 2);
    final reply = _pcccReply(frame);
    final cipReply = Uint8List.fromList([0xCB, 0, 0, 0, ...reply]);
    socket.add(EncapPacket.sendRRData(0x11223344, cipReply).encode());
  }

  Uint8List _pcccReply(Uint8List frame) {
    final ridLength = frame[0];
    final body = Uint8List.sublistView(frame, ridLength);
    final cmd = body[0];
    final tns = body[2] | (body[3] << 8);
    final fnc = body.length > 4 ? body[4] : -1;
    fncs.add(cmd == 0x06 ? -1 : fnc);
    final data = Uint8List.sublistView(body, 5);
    var sts = 0;
    List<int> payload = const [];
    try {
      payload = _dispatch(cmd, fnc, data);
    } on _Sts catch (error) {
      sts = error.code;
    }
    return Uint8List.fromList([
      ...frame.sublist(0, ridLength),
      cmd | 0x40,
      sts,
      tns & 0xFF,
      (tns >> 8) & 0xFF,
      ...payload,
    ]);
  }

  List<int> _dispatch(int cmd, int fnc, Uint8List data) {
    if (cmd == 0x06 && fnc == 0x03) {
      final type = processorType;
      if (type == null) throw _Sts(0x60);
      return [0, 0, 0, 0, 0, ...type.padRight(11).codeUnits.take(11)];
    }
    if (cmd != 0x0F) throw _Sts(0x10);
    switch (fnc) {
      case 0xA2:
        return _typedRead(data);
      case 0xAA:
        return _typedWrite(data);
      case 0xAB:
        return _maskedWrite(data);
      case 0xA1:
        return _directoryRead(data);
      case 0x01:
        return _plc5Read(data);
      case 0x00:
        return _plc5Write(data);
    }
    throw _Sts(0x10);
  }

  // [byteSize, fileNum, typeCode, element(esc), sub(esc)] -> slice info.
  (Uint8List file, int offset, int byteSize) _slcTarget(Uint8List data,
      {bool read = false}) {
    var i = 0;
    int field() {
      final b = data[i++];
      if (b != 0xFF) return b;
      final value = data[i] | (data[i + 1] << 8);
      i += 2;
      return value;
    }

    final byteSize = data[i++];
    final fileNumber = data[i++];
    final typeCode = data[i++];
    final element = field();
    final sub = field();
    final letter = slcFileTypeCodes.entries
        .firstWhere((e) => e.value == typeCode, orElse: () => throw _Sts(0x10))
        .key;
    final name = letter == 'S' ? 'S' : '$letter$fileNumber';
    final file = slcFiles[name];
    if (file == null) throw _Sts(0x10);
    final size = slcElementSizes[letter] ?? 2;
    final offset = element * size + sub * 2;
    if (read && rejectRanges && byteSize > size) throw _Sts(0x10);
    return (file, offset, byteSize);
  }

  List<int> _typedRead(Uint8List data) {
    final (file, offset, byteSize) = _slcTarget(data, read: true);
    if (offset + byteSize > file.length) throw _Sts(0x10);
    return file.sublist(offset, offset + byteSize);
  }

  List<int> _typedWrite(Uint8List data) {
    final (file, offset, byteSize) = _slcTarget(data);
    // Value bytes follow the five address fields.
    final valueBytes = data.sublist(data.length - byteSize);
    if (offset + byteSize > file.length) throw _Sts(0x10);
    file.setRange(offset, offset + byteSize, valueBytes);
    return const [];
  }

  List<int> _maskedWrite(Uint8List data) {
    final (file, offset, _) = _slcTarget(data);
    final mask = data[data.length - 4] | (data[data.length - 3] << 8);
    final word = data[data.length - 2] | (data[data.length - 1] << 8);
    if (offset + 2 > file.length) throw _Sts(0x10);
    final old = file[offset] | (file[offset + 1] << 8);
    final updated = (old & ~mask) | (word & mask);
    file[offset] = updated & 0xFF;
    file[offset + 1] = (updated >> 8) & 0xFF;
    return const [];
  }

  List<int> _directoryRead(Uint8List data) {
    final layout = directoryLayout;
    final file0 = directoryData;
    if (layout == null || file0 == null) throw _Sts(0x60);
    final size = data[0];
    final typeCode = data[2];
    if (typeCode != layout.fileTypeCode) throw _Sts(0x50);
    var offset = data[3];
    if (offset == 0xFF) offset = data[4] | (data[5] << 8);
    if (size == layout.sizeLength && offset == layout.sizeElement) {
      final total = file0.length + layout.sizeConst;
      return [total & 0xFF, (total >> 8) & 0xFF];
    }
    final byteOffset = offset * 2;
    if (byteOffset >= file0.length) throw _Sts(0x10);
    final end =
        byteOffset + size > file0.length ? file0.length : byteOffset + size;
    return file0.sublist(byteOffset, end);
  }

  (String, int) _plc5Address(Uint8List data) {
    if (data.length < 8 || data[4] != 0x00 || data[5] != 0x24) {
      throw _Sts(0x10);
    }
    final terminator = data.indexOf(0x00, 6);
    if (terminator < 0) throw _Sts(0x10);
    final address = String.fromCharCodes(data.sublist(6, terminator));
    final parts = address.split(':');
    if (parts.length != 2) throw _Sts(0x50);
    final elementText = parts[1].split('.').first;
    final element = int.tryParse(elementText);
    if (element == null) throw _Sts(0x50);
    return (parts[0], element);
  }

  int _wordsPerElement(String prefix) =>
      const {'F': 2, 'L': 2}[prefix.substring(0, 1)] ?? 1;

  List<int> _plc5Read(Uint8List data) {
    final words = data[2] | (data[3] << 8);
    final (prefix, element) = _plc5Address(data);
    final file = plc5Files[prefix];
    if (file == null) throw _Sts(0x10);
    final start = element * _wordsPerElement(prefix);
    if (start + words > file.length) throw _Sts(0x10);
    return [
      for (final w in file.sublist(start, start + words)) ...[
        w & 0xFF,
        (w >> 8) & 0xFF
      ]
    ];
  }

  List<int> _plc5Write(Uint8List data) {
    final count = data[2] | (data[3] << 8);
    final (prefix, element) = _plc5Address(data);
    final file = plc5Files[prefix];
    if (file == null) throw _Sts(0x10);
    final start = element * _wordsPerElement(prefix);
    final terminator = data.indexOf(0x00, 6);
    final wordBytes = data.sublist(terminator + 1);
    if (start + count > file.length || wordBytes.length < count * 2) {
      throw _Sts(0x10);
    }
    for (var i = 0; i < count; i++) {
      file[start + i] = wordBytes[i * 2] | (wordBytes[i * 2 + 1] << 8);
    }
    return const [];
  }
}
