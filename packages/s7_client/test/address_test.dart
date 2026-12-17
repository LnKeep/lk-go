import 'package:s7_client/core.dart';
import 'package:test/test.dart';

void main() {
  group('S7 address grammar', () {
    test('data block forms', () {
      final bit = S7Address.parse('DB1.DBX0.3');
      expect(bit.area, S7Area.dataBlock);
      expect(bit.dbNumber, 1);
      expect(bit.byteOffset, 0);
      expect(bit.bit, 3);
      expect(bit.typeName, 'BOOL');

      expect(S7Address.parse('DB1.DBB4').typeName, 'USINT');
      expect(S7Address.parse('DB1.DBW2').typeName, 'INT');
      expect(S7Address.parse('DB1.DBW2:u16').typeName, 'UINT');
      expect(S7Address.parse('DB1.DBD4').typeName, 'DINT');
      expect(S7Address.parse('DB1.DBD4:f32').typeName, 'REAL');
      expect(S7Address.parse('DB1.DBD4:u32').typeName, 'UDINT');
      expect(S7Address.parse('db1.dbd4:f32').canonical, 'DB1.DBD4:f32');
    });

    test('flag, input and output forms with German aliases', () {
      final m = S7Address.parse('M0.0');
      expect(m.area, S7Area.flags);
      expect(m.bit, 0);
      expect(S7Address.parse('MB2').typeName, 'USINT');
      expect(S7Address.parse('MW4').typeName, 'INT');
      expect(S7Address.parse('MD8:f32').typeName, 'REAL');

      expect(S7Address.parse('I0.1').area, S7Area.inputs);
      expect(S7Address.parse('E0.1').area, S7Area.inputs); // German
      expect(S7Address.parse('IW2').writable, isFalse);
      expect(S7Address.parse('Q0.0').area, S7Area.outputs);
      expect(S7Address.parse('A0.0').area, S7Area.outputs); // German
      expect(S7Address.parse('QB1').writable, isTrue);
      expect(S7Address.parse('MW4').writable, isTrue);
    });

    test('discovery spellings canonicalize to proper bit addresses', () {
      // XOR expansion appends ".bit" to swept bytes.
      expect(S7Address.parse('MB4.3').canonical, 'M4.3');
      expect(S7Address.parse('DB1.DBB4.3').canonical, 'DB1.DBX4.3');
      expect(S7Address.parse('IB2.1').canonical, 'I2.1');
    });

    test('rejects what the grammar does not cover', () {
      expect(S7Address.tryParse('M4'), isNull); // no width, no bit
      expect(S7Address.tryParse('M4.8'), isNull); // bit past 7
      expect(S7Address.tryParse('MW4.3'), isNull); // bit on a word
      expect(S7Address.tryParse('DB1.DBB4:f32'), isNull); // f32 on a byte
      expect(S7Address.tryParse('DB1.DBW2:u32'), isNull); // u32 on a word
      expect(S7Address.tryParse('hr100'), isNull); // Modbus spelling
      expect(S7Address.tryParse('Speed_SP'), isNull); // a Logix tag
      expect(() => S7Address.parse('junk'), throwsFormatException);
    });
  });
}
