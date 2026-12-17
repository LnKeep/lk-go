import 'dart:typed_data';

import 'package:eip_client/core.dart';
import 'package:eip_client/src/cip/message_router.dart';
import 'package:test/test.dart';

void main() {
  group('parameter address parsing', () {
    test('param:<n> is the Parameter Object shorthand', () {
      final spec = CipParamSpec.parse(name: 'Trip_Status', address: 'param:14');
      expect(spec.classCode, 0x0F);
      expect(spec.instance, 14);
      expect(spec.attribute, 1);
      expect(spec.type, 'INT');
      expect(spec.address, 'param:14');
    });

    test('class/instance/attr accepts decimal and hex', () {
      final spec = CipParamSpec.parse(
          name: 'Input_Word', address: '4/101/3', type: 'RAW');
      expect((spec.classCode, spec.instance, spec.attribute), (4, 101, 3));
      final hexSpec = CipParamSpec.parse(name: 'X', address: '0x93/1/9');
      expect(hexSpec.classCode, 0x93);
      expect(hexSpec.attribute, 9);
    });

    test('rejects bad addresses and types with readable reasons', () {
      expect(() => CipParamSpec.parse(name: 'X', address: 'param:x'),
          throwsFormatException);
      expect(() => CipParamSpec.parse(name: 'X', address: '4/101'),
          throwsFormatException);
      expect(
          () => CipParamSpec.parse(
              name: 'X', address: 'param:1', type: 'FLOAT64'),
          throwsFormatException);
    });

    test('JSON round trip is additive', () {
      final spec = CipParamSpec.parse(
          name: 'Avg_Current', address: 'param:1', type: 'REAL', scale: 0.1);
      final back = CipParamSpec.fromJson(spec.toJson())!;
      expect(back.name, 'Avg_Current');
      expect(back.address, 'param:1');
      expect(back.type, 'REAL');
      expect(back.scale, 0.1);
      // Defaults are omitted from the JSON.
      final plain = CipParamSpec.parse(name: 'X', address: 'param:2');
      expect(plain.toJson().keys, ['n', 'a']);
      expect(CipParamSpec.fromJson({'a': 'param:1'}), isNull);
    });

    test('the request bytes target the parsed path', () {
      final spec = CipParamSpec.parse(name: 'X', address: 'param:14');
      expect(
          CipRequest.getAttributeSingle(
              spec.classCode, spec.instance, spec.attribute),
          [0x0E, 0x03, 0x20, 0x0F, 0x24, 0x0E, 0x30, 0x01]);
    });
  });

  group('parameter decode', () {
    test('a 2-byte reply read as REAL is the plain number', () {
      expect(
          decodeCipParam(Uint8List.fromList([0xA9, 0x01]), 'REAL', null), 425);
    });

    test('4-byte REAL replies decode as IEEE-754', () {
      expect(
          decodeCipParam(
              Uint8List.fromList([0x00, 0x00, 0xC0, 0x3F]), 'REAL', null),
          1.5);
    });

    test('signedness follows the type', () {
      expect(decodeCipParam(Uint8List.fromList([0xFF, 0xFF]), 'INT', null), -1);
      expect(decodeCipParam(Uint8List.fromList([0xFF, 0xFF]), 'UINT', null),
          0xFFFF);
    });

    test('scale multiplies and rounds', () {
      expect(decodeCipParam(Uint8List.fromList([0x9A, 0x01]), 'REAL', 0.1),
          closeTo(41.0, 0.001));
    });

    test('RAW renders spaced hex, BOOL booleans', () {
      expect(decodeCipParam(Uint8List.fromList([0xAB, 0xCD]), 'RAW', null),
          'ab cd');
      expect(
          decodeCipParam(Uint8List.fromList([0x01, 0x00]), 'BOOL', null), true);
      expect(decodeCipParam(Uint8List.fromList([0x00, 0x00]), 'BOOL', null),
          false);
    });
  });

  group('legacy family classifier', () {
    test('routes catalogs like the gateway', () {
      expect(abLegacyFamily('1785-L40E'), 'plc5');
      expect(abLegacyFamily('PLC-5/40E'), 'plc5');
      expect(abLegacyFamily('1747-L552 SLC 5/05'), 'slc');
      expect(abLegacyFamily('1766-L32BXB B/9.00'), 'slc');
      expect(abLegacyFamily('MicroLogix 1100'), 'slc');
      expect(abLegacyFamily('1763-L16BWA'), 'slc');
      expect(abLegacyFamily('1769-L33ER CompactLogix'), isNull);
      expect(abLegacyFamily('PowerFlex 525'), isNull);
    });
  });
}
