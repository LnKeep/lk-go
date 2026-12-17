import 'package:modbus_client/core.dart';
import 'package:test/test.dart';

void main() {
  group('address grammar', () {
    test('parses the four areas', () {
      final co = ModbusAddress.parse('co34');
      expect(co.area, ModbusArea.coil);
      expect(co.offset, 34);
      expect(co.typeName, 'BOOL');
      expect(co.writable, isTrue);

      final di = ModbusAddress.parse('di12');
      expect(di.area, ModbusArea.discreteInput);
      expect(di.writable, isFalse);

      final hr = ModbusAddress.parse('hr100');
      expect(hr.area, ModbusArea.holdingRegister);
      expect(hr.type, ModbusType.uint16);
      expect(hr.typeName, 'UINT');
      expect(hr.writable, isTrue);

      final ir = ModbusAddress.parse('ir5');
      expect(ir.area, ModbusArea.inputRegister);
      expect(ir.writable, isFalse);
    });

    test('%MW is the Schneider alias for holding registers', () {
      final parsed = ModbusAddress.parse('%MW100');
      expect(parsed.area, ModbusArea.holdingRegister);
      expect(parsed.offset, 100);
      expect(parsed.canonical, 'hr100');
    });

    test('type suffixes select width and span', () {
      expect(ModbusAddress.parse('hr1:i16').typeName, 'INT');
      expect(ModbusAddress.parse('hr1:u16').canonical, 'hr1');
      expect(ModbusAddress.parse('hr1:i32').count, 2);
      expect(ModbusAddress.parse('hr1:u32').typeName, 'UDINT');
      final f = ModbusAddress.parse('HR1:F32');
      expect(f.typeName, 'REAL');
      expect(f.count, 2);
      expect(f.canonical, 'hr1:f32');
    });

    test('bit-in-register reads as BOOL', () {
      final parsed = ModbusAddress.parse('hr100.3');
      expect(parsed.bit, 3);
      expect(parsed.typeName, 'BOOL');
      expect(parsed.canonical, 'hr100.3');
      expect(parsed.count, 1);
    });

    test('rejects what the grammar does not cover', () {
      expect(ModbusAddress.tryParse('co34.1'), isNull); // bit on a coil
      expect(ModbusAddress.tryParse('hr100.16'), isNull); // bit past 15
      expect(ModbusAddress.tryParse('hr70000'), isNull); // offset > 65535
      expect(ModbusAddress.tryParse('hr65535:f32'), isNull); // spans past end
      expect(ModbusAddress.tryParse('hr1:x99'), isNull); // unknown type
      expect(ModbusAddress.tryParse('di1:i32'), isNull); // type on a bit area
      expect(ModbusAddress.tryParse('Speed_SP'), isNull); // a Logix tag
      expect(() => ModbusAddress.parse('junk'), throwsFormatException);
    });
  });
}
