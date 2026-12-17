/// Modbus TCP framing: the MBAP header plus the function PDUs the
/// driver speaks (FC 1/2/3/4/5/6/15/16). Everything is big-endian per
/// the spec. Pure functions over bytes — golden-byte testable without
/// a socket.
library;

import 'dart:typed_data';

/// Function codes.
class ModbusFunction {
  static const int readCoils = 0x01;
  static const int readDiscreteInputs = 0x02;
  static const int readHoldingRegisters = 0x03;
  static const int readInputRegisters = 0x04;
  static const int writeSingleCoil = 0x05;
  static const int writeSingleRegister = 0x06;
  static const int writeMultipleCoils = 0x0F;
  static const int writeMultipleRegisters = 0x10;
  static const int encapsulated = 0x2B;
}

/// Protocol limits per request.
class ModbusLimits {
  /// FC3/FC4 read at most 125 registers in one request.
  static const int registersPerRead = 125;

  /// FC1/FC2 read at most 2000 bits in one request.
  static const int bitsPerRead = 2000;

  /// FC16 writes at most 123 registers in one request.
  static const int registersPerWrite = 123;

  /// FC15 writes at most 1968 coils in one request.
  static const int coilsPerWrite = 1968;
}

/// A device-reported failure (exception response or transport trouble).
class ModbusError implements Exception {
  ModbusError(this.message, {this.exceptionCode});

  final String message;

  /// The Modbus exception code when the device itself refused.
  final int? exceptionCode;

  bool get isIllegalDataAddress => exceptionCode == 0x02;
  bool get isIllegalFunction => exceptionCode == 0x01;

  static String describe(int code) => switch (code) {
        0x01 => 'the device does not support this function',
        0x02 => 'no such register or coil in the device',
        0x03 => 'the device rejected the value',
        0x04 => 'device failure',
        0x06 => 'the device is busy',
        0x0A || 0x0B => 'gateway found no device at this unit ID',
        _ => 'device error $code',
      };

  @override
  String toString() => 'ModbusError: $message';
}

/// Builds one Modbus TCP frame: MBAP header + PDU.
Uint8List _frame(int transactionId, int unitId, Uint8List pdu) {
  final bytes = Uint8List(7 + pdu.length);
  final view = ByteData.sublistView(bytes);
  view.setUint16(0, transactionId);
  view.setUint16(2, 0); // protocol id
  view.setUint16(4, pdu.length + 1); // unit id + PDU
  bytes[6] = unitId;
  bytes.setAll(7, pdu);
  return bytes;
}

/// Request encoders.
class ModbusRequest {
  /// FC1 (coils) / FC2 (discrete inputs).
  static Uint8List readBits(
    int transactionId,
    int unitId, {
    required bool discreteInputs,
    required int start,
    required int count,
  }) {
    final pdu = Uint8List(5);
    pdu[0] = discreteInputs
        ? ModbusFunction.readDiscreteInputs
        : ModbusFunction.readCoils;
    ByteData.sublistView(pdu)
      ..setUint16(1, start)
      ..setUint16(3, count);
    return _frame(transactionId, unitId, pdu);
  }

  /// FC3 (holding) / FC4 (input registers).
  static Uint8List readRegisters(
    int transactionId,
    int unitId, {
    required bool inputRegisters,
    required int start,
    required int count,
  }) {
    final pdu = Uint8List(5);
    pdu[0] = inputRegisters
        ? ModbusFunction.readInputRegisters
        : ModbusFunction.readHoldingRegisters;
    ByteData.sublistView(pdu)
      ..setUint16(1, start)
      ..setUint16(3, count);
    return _frame(transactionId, unitId, pdu);
  }

  /// FC5 — coil on/off (0xFF00 / 0x0000).
  static Uint8List writeCoil(
    int transactionId,
    int unitId, {
    required int address,
    required bool on,
  }) {
    final pdu = Uint8List(5);
    pdu[0] = ModbusFunction.writeSingleCoil;
    ByteData.sublistView(pdu)
      ..setUint16(1, address)
      ..setUint16(3, on ? 0xFF00 : 0x0000);
    return _frame(transactionId, unitId, pdu);
  }

  /// FC6 — one 16-bit register.
  static Uint8List writeRegister(
    int transactionId,
    int unitId, {
    required int address,
    required int value,
  }) {
    final pdu = Uint8List(5);
    pdu[0] = ModbusFunction.writeSingleRegister;
    ByteData.sublistView(pdu)
      ..setUint16(1, address)
      ..setUint16(3, value & 0xFFFF);
    return _frame(transactionId, unitId, pdu);
  }

  /// FC15 — a run of coils.
  static Uint8List writeCoils(
    int transactionId,
    int unitId, {
    required int start,
    required List<bool> values,
  }) {
    final byteCount = (values.length + 7) ~/ 8;
    final pdu = Uint8List(6 + byteCount);
    pdu[0] = ModbusFunction.writeMultipleCoils;
    ByteData.sublistView(pdu)
      ..setUint16(1, start)
      ..setUint16(3, values.length);
    pdu[5] = byteCount;
    for (var i = 0; i < values.length; i++) {
      if (values[i]) pdu[6 + (i >> 3)] |= 1 << (i & 7);
    }
    return _frame(transactionId, unitId, pdu);
  }

  /// FC43/14 — Read Device Identification, basic objects (vendor,
  /// product, revision). Many devices don't implement it; an ILLEGAL
  /// FUNCTION exception still proves the device speaks Modbus.
  static Uint8List deviceIdentification(int transactionId, int unitId) {
    final pdu = Uint8List.fromList([
      ModbusFunction.encapsulated,
      0x0E, // MEI type: device identification
      0x01, // basic stream
      0x00, // start at object 0
    ]);
    return _frame(transactionId, unitId, pdu);
  }

  /// FC16 — a run of registers (32-bit values span two).
  static Uint8List writeRegisters(
    int transactionId,
    int unitId, {
    required int start,
    required List<int> values,
  }) {
    final pdu = Uint8List(6 + values.length * 2);
    pdu[0] = ModbusFunction.writeMultipleRegisters;
    final view = ByteData.sublistView(pdu);
    view.setUint16(1, start);
    view.setUint16(3, values.length);
    pdu[5] = values.length * 2;
    for (var i = 0; i < values.length; i++) {
      view.setUint16(6 + i * 2, values[i] & 0xFFFF);
    }
    return _frame(transactionId, unitId, pdu);
  }
}

/// One decoded response frame.
class ModbusResponse {
  const ModbusResponse({
    required this.transactionId,
    required this.unitId,
    required this.function,
    required this.data,
  });

  final int transactionId;
  final int unitId;

  /// The function code with the exception bit stripped.
  final int function;

  /// PDU payload after the function code.
  final Uint8List data;

  /// Total frame length once the MBAP header is complete; null while
  /// more bytes are needed. Used to split a TCP stream into frames.
  static int? frameLength(Uint8List bytes) {
    if (bytes.length < 6) return null;
    final length = ByteData.sublistView(bytes).getUint16(4);
    final total = 6 + length;
    return bytes.length >= total ? total : null;
  }

  /// Decodes one complete frame. Throws [ModbusError] on device
  /// exceptions and malformed frames.
  static ModbusResponse decode(Uint8List frame) {
    if (frame.length < 8) {
      throw ModbusError('response too short (${frame.length} bytes)');
    }
    final view = ByteData.sublistView(frame);
    if (view.getUint16(2) != 0) {
      throw ModbusError('not a Modbus TCP frame (bad protocol id)');
    }
    final function = frame[7];
    final data = Uint8List.sublistView(frame, 8);
    if (function & 0x80 != 0) {
      final code = data.isEmpty ? 0 : data[0];
      throw ModbusError(ModbusError.describe(code), exceptionCode: code);
    }
    return ModbusResponse(
      transactionId: view.getUint16(0),
      unitId: frame[6],
      function: function,
      data: data,
    );
  }

  /// FC1/FC2 payload as [count] bits.
  List<bool> bits(int count) {
    if (data.isEmpty || data.length < 1 + data[0]) {
      throw ModbusError('bit response truncated');
    }
    if (data[0] * 8 < count) {
      throw ModbusError('bit response too short for $count bits');
    }
    return [
      for (var i = 0; i < count; i++) data[1 + (i >> 3)] >> (i & 7) & 1 == 1,
    ];
  }

  /// FC43/14 payload: object id → text, for ids 0 (vendor), 1 (product
  /// code) and 2 (revision).
  Map<int, String> deviceIdentification() {
    // Payload: MEI type, id code, conformity, more-follows, next object,
    // object count, then (id, length, bytes) per object.
    if (data.length < 6 || data[0] != 0x0E) {
      throw ModbusError('unexpected device-identification reply');
    }
    final objects = <int, String>{};
    final count = data[5];
    var offset = 6;
    for (var i = 0; i < count; i++) {
      if (offset + 2 > data.length) break;
      final id = data[offset];
      final length = data[offset + 1];
      offset += 2;
      if (offset + length > data.length) break;
      objects[id] = String.fromCharCodes(
        data.sublist(offset, offset + length),
      );
      offset += length;
    }
    return objects;
  }

  /// FC3/FC4 payload as unsigned 16-bit words.
  List<int> registers() {
    if (data.isEmpty || data.length < 1 + data[0] || data[0].isOdd) {
      throw ModbusError('register response truncated');
    }
    final view = ByteData.sublistView(data, 1);
    return [for (var i = 0; i < data[0] ~/ 2; i++) view.getUint16(i * 2)];
  }
}
