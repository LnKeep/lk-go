import 'dart:io';
import 'dart:typed_data';

import 'frame.dart';

/// An in-process Modbus TCP device: real MBAP framing over a real
/// socket, sparse data banks. Any access to an address missing from
/// its bank answers ILLEGAL DATA ADDRESS — exactly how field devices
/// reject out-of-range block reads.
class FakeModbusServer {
  FakeModbusServer({
    Map<int, int>? holding,
    Map<int, int>? input,
    Map<int, bool>? coils,
    Map<int, bool>? discrete,
    this.deviceId,
  })  : holding = holding ?? {},
        input = input ?? {},
        coils = coils ?? {},
        discrete = discrete ?? {};

  /// FC43/14 basic objects (vendor, product, revision); null answers
  /// ILLEGAL FUNCTION — like most field devices.
  final List<String>? deviceId;

  final Map<int, int> holding;
  final Map<int, int> input;
  final Map<int, bool> coils;
  final Map<int, bool> discrete;

  /// Every request seen, in order — lets tests assert coalescing.
  final List<({int unit, int function, int start, int count})> requests = [];

  late ServerSocket _server;
  int get port => _server.port;

  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((socket) {
      final buffer = BytesBuilder();
      socket.listen((chunk) {
        buffer.add(chunk);
        var bytes = buffer.toBytes();
        while (true) {
          final length = ModbusResponse.frameLength(bytes);
          if (length == null) break;
          _handle(socket, Uint8List.sublistView(bytes, 0, length));
          bytes = Uint8List.sublistView(bytes, length);
        }
        buffer.clear();
        buffer.add(bytes);
      });
    });
  }

  Future<void> stop() => _server.close();

  void _handle(Socket socket, Uint8List frame) {
    final view = ByteData.sublistView(frame);
    final transactionId = view.getUint16(0);
    final unit = frame[6];
    final function = frame[7];
    final start = view.getUint16(8);

    Uint8List? pdu;
    switch (function) {
      case ModbusFunction.readCoils:
      case ModbusFunction.readDiscreteInputs:
        final count = view.getUint16(10);
        requests.add(
          (unit: unit, function: function, start: start, count: count),
        );
        final bank = function == ModbusFunction.readCoils ? coils : discrete;
        final values = <bool>[];
        for (var i = 0; i < count; i++) {
          final bit = bank[start + i];
          if (bit == null) {
            pdu = _exception(function, 0x02);
            break;
          }
          values.add(bit);
        }
        pdu ??= _bitPayload(function, values);
      case ModbusFunction.readHoldingRegisters:
      case ModbusFunction.readInputRegisters:
        final count = view.getUint16(10);
        requests.add(
          (unit: unit, function: function, start: start, count: count),
        );
        final bank =
            function == ModbusFunction.readHoldingRegisters ? holding : input;
        final values = <int>[];
        for (var i = 0; i < count; i++) {
          final word = bank[start + i];
          if (word == null) {
            pdu = _exception(function, 0x02);
            break;
          }
          values.add(word);
        }
        pdu ??= _registerPayload(function, values);
      case ModbusFunction.writeSingleCoil:
        final value = view.getUint16(10);
        requests.add((unit: unit, function: function, start: start, count: 1));
        if (!coils.containsKey(start)) {
          pdu = _exception(function, 0x02);
        } else {
          coils[start] = value == 0xFF00;
          pdu = Uint8List.sublistView(frame, 7); // echo
        }
      case ModbusFunction.writeSingleRegister:
        final value = view.getUint16(10);
        requests.add((unit: unit, function: function, start: start, count: 1));
        if (!holding.containsKey(start)) {
          pdu = _exception(function, 0x02);
        } else {
          holding[start] = value;
          pdu = Uint8List.sublistView(frame, 7); // echo
        }
      case ModbusFunction.writeMultipleCoils:
        final count = view.getUint16(10);
        requests.add(
          (unit: unit, function: function, start: start, count: count),
        );
        for (var i = 0; i < count; i++) {
          coils[start + i] = frame[13 + (i >> 3)] >> (i & 7) & 1 == 1;
        }
        pdu = _writeAck(function, start, count);
      case ModbusFunction.encapsulated:
        requests.add((unit: unit, function: function, start: 0, count: 0));
        final objects = deviceId;
        if (frame[8] != 0x0E || objects == null) {
          pdu = _exception(function, 0x01);
        } else {
          final body = BytesBuilder()
            ..add([0x2B, 0x0E, 0x01, 0x81, 0x00, 0x00, objects.length]);
          for (final (i, text) in objects.indexed) {
            body.add([i, text.length]);
            body.add(text.codeUnits);
          }
          pdu = body.toBytes();
        }
      case ModbusFunction.writeMultipleRegisters:
        final count = view.getUint16(10);
        requests.add(
          (unit: unit, function: function, start: start, count: count),
        );
        for (var i = 0; i < count; i++) {
          holding[start + i] = ByteData.sublistView(
            frame,
          ).getUint16(13 + i * 2);
        }
        pdu = _writeAck(function, start, count);
      default:
        pdu = _exception(function, 0x01);
    }

    final reply = Uint8List(7 + pdu.length);
    final replyView = ByteData.sublistView(reply);
    replyView.setUint16(0, transactionId);
    replyView.setUint16(2, 0);
    replyView.setUint16(4, pdu.length + 1);
    reply[6] = unit;
    reply.setAll(7, pdu);
    socket.add(reply);
  }

  Uint8List _exception(int function, int code) =>
      Uint8List.fromList([function | 0x80, code]);

  Uint8List _bitPayload(int function, List<bool> values) {
    final byteCount = (values.length + 7) ~/ 8;
    final pdu = Uint8List(2 + byteCount);
    pdu[0] = function;
    pdu[1] = byteCount;
    for (var i = 0; i < values.length; i++) {
      if (values[i]) pdu[2 + (i >> 3)] |= 1 << (i & 7);
    }
    return pdu;
  }

  Uint8List _registerPayload(int function, List<int> values) {
    final pdu = Uint8List(2 + values.length * 2);
    pdu[0] = function;
    pdu[1] = values.length * 2;
    for (var i = 0; i < values.length; i++) {
      ByteData.sublistView(pdu).setUint16(2 + i * 2, values[i] & 0xFFFF);
    }
    return pdu;
  }

  Uint8List _writeAck(int function, int start, int count) {
    final pdu = Uint8List(5);
    pdu[0] = function;
    ByteData.sublistView(pdu)
      ..setUint16(1, start)
      ..setUint16(3, count);
    return pdu;
  }
}
