import 'dart:typed_data';

import 'package:modbus_client/core.dart';
import 'package:test/test.dart';

/// Golden-byte tests: every function code the driver speaks, encode and
/// parse, against hand-assembled frames (repo rule: protocol code never
/// merges on "works against my device" alone).
void main() {
  group('request encoding', () {
    test('FC3 read holding registers', () {
      expect(
        ModbusRequest.readRegisters(
          0x0001,
          0x11,
          inputRegisters: false,
          start: 0x006B,
          count: 3,
        ),
        [0x00, 0x01, 0x00, 0x00, 0x00, 0x06, 0x11, 0x03, 0x00, 0x6B, 0x00, 3],
      );
    });

    test('FC4 read input registers', () {
      expect(
        ModbusRequest.readRegisters(
          0x0002,
          1,
          inputRegisters: true,
          start: 8,
          count: 1,
        ),
        [0x00, 0x02, 0x00, 0x00, 0x00, 0x06, 0x01, 0x04, 0x00, 0x08, 0x00, 1],
      );
    });

    test('FC1 read coils / FC2 read discrete inputs', () {
      expect(
        ModbusRequest.readBits(
          0x000A,
          1,
          discreteInputs: false,
          start: 0x0013,
          count: 0x0025,
        ),
        [
          0x00,
          0x0A,
          0x00,
          0x00,
          0x00,
          0x06,
          0x01,
          0x01,
          0x00,
          0x13,
          0x00,
          0x25
        ],
      );
      expect(
        ModbusRequest.readBits(
          0x000B,
          1,
          discreteInputs: true,
          start: 0x00C4,
          count: 0x0016,
        ),
        [
          0x00,
          0x0B,
          0x00,
          0x00,
          0x00,
          0x06,
          0x01,
          0x02,
          0x00,
          0xC4,
          0x00,
          0x16
        ],
      );
    });

    test('FC5 write single coil', () {
      expect(
        ModbusRequest.writeCoil(0x0003, 1, address: 34, on: true),
        [0x00, 0x03, 0x00, 0x00, 0x00, 0x06, 0x01, 0x05, 0x00, 0x22, 0xFF, 0],
      );
      expect(
        ModbusRequest.writeCoil(0x0004, 1, address: 34, on: false),
        [0x00, 0x04, 0x00, 0x00, 0x00, 0x06, 0x01, 0x05, 0x00, 0x22, 0x00, 0],
      );
    });

    test('FC6 write single register', () {
      expect(
        ModbusRequest.writeRegister(0x0005, 1, address: 100, value: 0x1234),
        [
          0x00,
          0x05,
          0x00,
          0x00,
          0x00,
          0x06,
          0x01,
          0x06,
          0x00,
          0x64,
          0x12,
          0x34
        ],
      );
    });

    test('FC15 write multiple coils packs bits LSB-first', () {
      expect(
        ModbusRequest.writeCoils(
          0x0006,
          1,
          start: 19,
          values: [true, false, true, true],
        ),
        // count 4, byte count 1, bitmap 0b00001101.
        [
          0x00, 0x06, 0x00, 0x00, 0x00, 0x08, 0x01, //
          0x0F, 0x00, 0x13, 0x00, 0x04, 0x01, 0x0D,
        ],
      );
    });

    test('FC16 write multiple registers', () {
      expect(
        ModbusRequest.writeRegisters(
          0x0007,
          1,
          start: 100,
          values: [0x1234, 0x5678],
        ),
        [
          0x00, 0x07, 0x00, 0x00, 0x00, 0x0B, 0x01, //
          0x10, 0x00, 0x64, 0x00, 0x02, 0x04, 0x12, 0x34, 0x56, 0x78,
        ],
      );
    });
  });

  group('response parsing', () {
    test('frameLength splits a TCP stream', () {
      final frame = Uint8List.fromList([
        0x00,
        0x01,
        0x00,
        0x00,
        0x00,
        0x05,
        0x01,
        0x03,
        0x02,
        0x12,
        0x34,
      ]);
      expect(ModbusResponse.frameLength(frame.sublist(0, 5)), isNull);
      expect(ModbusResponse.frameLength(frame.sublist(0, 8)), isNull);
      expect(ModbusResponse.frameLength(frame), 11);
    });

    test('FC3 registers payload', () {
      final response = ModbusResponse.decode(
        Uint8List.fromList([
          0x00, 0x01, 0x00, 0x00, 0x00, 0x09, 0x11, //
          0x03, 0x06, 0xAE, 0x41, 0x56, 0x52, 0x43, 0x40,
        ]),
      );
      expect(response.transactionId, 1);
      expect(response.unitId, 0x11);
      expect(response.function, 3);
      expect(response.registers(), [0xAE41, 0x5652, 0x4340]);
    });

    test('FC1 bits payload unpacks LSB-first', () {
      final response = ModbusResponse.decode(
        Uint8List.fromList([
          0x00, 0x01, 0x00, 0x00, 0x00, 0x06, 0x01, //
          0x01, 0x03, 0xCD, 0x6B, 0x05,
        ]),
      );
      final bits = response.bits(19);
      // 0xCD = 1100 1101 -> coils 0..7 = 1,0,1,1,0,0,1,1.
      expect(bits.sublist(0, 8), [
        true,
        false,
        true,
        true,
        false,
        false,
        true,
        true,
      ]);
      expect(bits[16], true); // 0x05 bit 0
      expect(bits, hasLength(19));
    });

    test('exception responses throw with the device code', () {
      expect(
        () => ModbusResponse.decode(
          Uint8List.fromList([
            0x00,
            0x01,
            0x00,
            0x00,
            0x00,
            0x03,
            0x11,
            0x83,
            0x02,
          ]),
        ),
        throwsA(
          isA<ModbusError>().having(
            (e) => e.isIllegalDataAddress,
            'isIllegalDataAddress',
            isTrue,
          ),
        ),
      );
    });

    test('non-Modbus and truncated frames are rejected', () {
      expect(
        () => ModbusResponse.decode(
          Uint8List.fromList([0, 1, 0, 1, 0, 3, 1, 3, 0]),
        ),
        throwsA(isA<ModbusError>()),
      );
      final short = ModbusResponse.decode(
        Uint8List.fromList([0, 1, 0, 0, 0, 3, 1, 3, 9]),
      );
      expect(() => short.registers(), throwsA(isA<ModbusError>()));
    });
  });
}
