import 'dart:typed_data';

import 'package:eip_client/src/pccc/file_directory.dart';
import 'package:eip_client/src/pccc/slc_address.dart';
import 'package:eip_client/src/pccc/slc_codec.dart';
import 'package:test/test.dart';

const rid = [0x07, 0x4C, 0x4B, 0x00, 0x00, 0x00, 0x00];

void main() {
  group('address parser accepts', () {
    // Ported from the gateway's tests/test_ab_legacy_batching.py matrix.
    test('canonical forms', () {
      expect(SlcAddress.parse('n7:3').canonical, 'N7:3');
      expect(SlcAddress.parse('B3:0/5').canonical, 'B3:0/5');
      expect(SlcAddress.parse('T4:0.ACC').canonical, 'T4:0.ACC');
      expect(SlcAddress.parse('T4:0.DN').canonical, 'T4:0.DN');
      expect(SlcAddress.parse('S:6').canonical, 'S:6');
      expect(SlcAddress.parse('S2:6').canonical, 'S:6');
      expect(SlcAddress.parse('I:1.0/4').canonical, 'I:1.0/4');
      expect(SlcAddress.parse('F8:2').canonical, 'F8:2');
      expect(SlcAddress.parse('ST9:0').canonical, 'ST9:0');
    });

    test('the app bit-row form N7:0.5 canonicalizes to N7:0/5', () {
      expect(SlcAddress.parse('N7:0.5').canonical, 'N7:0/5');
      expect(SlcAddress.parse('B3:2.15').canonical, 'B3:2/15');
      expect(SlcAddress.parse('S:1.15').canonical, 'S:1/15');
    });

    test('types and grouping', () {
      expect(SlcAddress.parse('N7:0').defaultType, 'INT');
      expect(SlcAddress.parse('F8:0').defaultType, 'REAL');
      expect(SlcAddress.parse('L9:0').defaultType, 'DINT');
      expect(SlcAddress.parse('ST9:0').defaultType, 'STRING');
      expect(SlcAddress.parse('B3:0/5').defaultType, 'BOOL');
      expect(SlcAddress.parse('T4:0.DN').defaultType, 'BOOL');
      expect(SlcAddress.parse('T4:0.ACC').defaultType, 'INT');
      expect(SlcAddress.parse('N7:0').groupable, isTrue);
      expect(SlcAddress.parse('N7:0/1').groupable, isFalse);
      expect(SlcAddress.parse('T4:0.ACC').groupable, isFalse);
      expect(SlcAddress.parse('I:1.0').groupable, isFalse);
    });

    test('write gating', () {
      expect(SlcAddress.parse('N7:0').writable, isTrue);
      expect(SlcAddress.parse('O:0.0/2').writable, isTrue);
      expect(SlcAddress.parse('T4:0.PRE').writable, isTrue);
      expect(SlcAddress.parse('I:1.0').writable, isFalse);
      expect(SlcAddress.parse('S:6').writable, isFalse);
      expect(SlcAddress.parse('ST9:0').writable, isFalse);
      expect(SlcAddress.parse('T4:0.DN').writable, isFalse);
    });
  });

  group('address parser rejects', () {
    for (final bad in [
      'N7', 'N:0', 'X9:0', 'T4:0.ACC/3', 'N7:0.ACC', 'I:1.XYZ', //
      'ST9:0/1', 'N7/0', 'N7:0/16', 'N7:0.16', 'F8:0.3',
    ]) {
      test(bad, () {
        expect(() => SlcAddress.parse(bad), throwsFormatException);
        expect(SlcAddress.tryParse(bad), isNull);
      });
    }

    test('error messages explain the problem', () {
      expect(() => SlcAddress.parse('N7:0/16'),
          throwsA(predicate((e) => '$e'.contains('out of range 0-15'))));
      expect(() => SlcAddress.parse('N:0'),
          throwsA(predicate((e) => '$e'.contains('file number required'))));
      expect(() => SlcAddress.parse('ST9:0/1'),
          throwsA(predicate((e) => '$e'.contains('no bits'))));
    });
  });

  group('typed read frames', () {
    test('N7:0 single element golden (TNS 0x1234)', () {
      expect(buildSlcTypedRead(0x1234, SlcAddress.parse('N7:0')), [
        ...rid,
        0x0F, 0x00, // CMD, STS
        0x34, 0x12, // TNS LE
        0xA2, // protected typed logical read, 3 address fields
        0x02, // byte size
        0x07, // file number
        0x89, // file type N
        0x00, // element
        0x00, // sub-element
      ]);
    });

    test('N7:0 x10 range golden', () {
      expect(
          buildSlcTypedRead(1, SlcAddress.parse('N7:0'), elementCount: 10)
              .sublist(rid.length),
          [0x0F, 0x00, 0x01, 0x00, 0xA2, 0x14, 0x07, 0x89, 0x00, 0x00]);
    });

    test('T4:0.ACC reads the whole element from its start', () {
      expect(buildSlcTypedRead(1, SlcAddress.parse('T4:0.ACC')).sublist(11),
          [0xA2, 0x06, 0x04, 0x86, 0x00, 0x00]);
    });

    test('I:1.0/4 carries the image word in the sub-element field', () {
      expect(buildSlcTypedRead(1, SlcAddress.parse('I:1.0/4')).sublist(11),
          [0xA2, 0x02, 0x01, 0x83, 0x01, 0x00]);
      expect(buildSlcTypedRead(1, SlcAddress.parse('O:0.1')).sublist(11),
          [0xA2, 0x02, 0x00, 0x82, 0x00, 0x01]);
    });

    test('bare S file defaults to file 2', () {
      expect(buildSlcTypedRead(1, SlcAddress.parse('S:6')).sublist(11),
          [0xA2, 0x02, 0x02, 0x84, 0x06, 0x00]);
    });

    test('element 300 uses the 0xFF 16-bit escape', () {
      expect(buildSlcTypedRead(1, SlcAddress.parse('N7:300')).sublist(11),
          [0xA2, 0x02, 0x07, 0x89, 0xFF, 0x2C, 0x01, 0x00]);
    });
  });

  group('typed write frames', () {
    test('N7:3 = 42 golden (FNC 0xAA)', () {
      expect(
          buildSlcTypedWrite(
                  1, SlcAddress.parse('N7:3'), encodeSlcValue('N', 42))
              .sublist(11),
          [0xAA, 0x02, 0x07, 0x89, 0x03, 0x00, 0x2A, 0x00]);
    });

    test('F8:2 = 1.5 writes four bytes', () {
      expect(
          buildSlcTypedWrite(
                  1, SlcAddress.parse('F8:2'), encodeSlcValue('F', 1.5))
              .sublist(11),
          [0xAA, 0x04, 0x08, 0x8A, 0x02, 0x00, 0x00, 0x00, 0xC0, 0x3F]);
    });

    test('T4:0.PRE addresses the member via the sub-element field', () {
      expect(
          buildSlcTypedWrite(
                  1, SlcAddress.parse('T4:0.PRE'), encodeSlcValue('N', 500))
              .sublist(11),
          [0xAA, 0x02, 0x04, 0x86, 0x00, 0x01, 0xF4, 0x01]);
    });

    test('masked bit write golden (FNC 0xAB, atomic)', () {
      expect(
          buildSlcMaskedBitWrite(1, SlcAddress.parse('B3:0/5'), 5, true)
              .sublist(11),
          [0xAB, 0x02, 0x03, 0x85, 0x00, 0x00, 0x20, 0x00, 0x20, 0x00]);
      expect(
          buildSlcMaskedBitWrite(1, SlcAddress.parse('B3:0/5'), 5, false)
              .sublist(11),
          [0xAB, 0x02, 0x03, 0x85, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00]);
    });
  });

  group('value decode', () {
    test('elements decode by file letter', () {
      expect(decodeSlcElement('N', Uint8List.fromList([0xFF, 0xFF])), -1);
      expect(
          decodeSlcElement('L', Uint8List.fromList([0xC0, 0x1D, 0xFE, 0xFF])),
          -123456);
      expect(
          decodeSlcElement('F', Uint8List.fromList([0x00, 0x00, 0xC0, 0x3F])),
          1.5);
    });

    test('ST strings swap bytes within words', () {
      final bytes = Uint8List(84);
      bytes[0] = 5; // length
      // 'HELLO ' with the bytes of each 16-bit word swapped.
      bytes.setRange(2, 8, [0x45, 0x48, 0x4C, 0x4C, 0x20, 0x4F]);
      expect(decodeSlcString(bytes), 'HELLO');
    });

    test('members and bits extract from element bytes', () {
      // Timer element: control DN(13)+TT(14) set, PRE 500, ACC 300.
      final timer = Uint8List.fromList([0x00, 0x60, 0xF4, 0x01, 0x2C, 0x01]);
      expect(extractSlcValue(SlcAddress.parse('T4:0.PRE'), timer), 500);
      expect(extractSlcValue(SlcAddress.parse('T4:0.ACC'), timer), 300);
      expect(extractSlcValue(SlcAddress.parse('T4:0.DN'), timer), isTrue);
      expect(extractSlcValue(SlcAddress.parse('T4:0.TT'), timer), isTrue);
      expect(extractSlcValue(SlcAddress.parse('T4:0.EN'), timer), isFalse);
      final word = Uint8List.fromList([0x20, 0x00]); // bit 5
      expect(extractSlcValue(SlcAddress.parse('B3:0/5'), word), isTrue);
      expect(extractSlcValue(SlcAddress.parse('B3:0/6'), word), isFalse);
    });
  });

  group('file directory', () {
    test('processor type request and parse', () {
      expect(buildProcessorTypeRequest(0x0030).sublist(7),
          [0x06, 0x00, 0x30, 0x00, 0x03]);
      final payload = Uint8List.fromList([
        0, 0, 0, 0, 0, //
        ...'1766-L32BXB'.codeUnits,
        0x20, 0x20,
      ]);
      expect(parseProcessorType(payload), '1766-L32BXB');
    });

    test('layouts select by catalog prefix', () {
      expect(sys0LayoutFor('1766-L32BXB').fileTypeCode, 0x03);
      expect(sys0LayoutFor('1763-L16BWA').sizeConst, 19968);
      expect(sys0LayoutFor('1747-L552').filePosition, 79);
      expect(sys0LayoutFor('1761-L32').rowSize, 8);
    });

    test('size and chunk requests', () {
      final layout = sys0LayoutFor('1747-L552');
      expect(buildDirectorySizeRequest(1, layout).sublist(11),
          [0xA1, 0x04, 0x00, 0x01, 0x23]);
      expect(buildDirectoryChunkRequest(1, layout, 10, 0x50).sublist(11),
          [0xA1, 0x50, 0x00, 0x01, 0x0A]);
      expect(buildDirectoryChunkRequest(1, layout, 300, 0x20).sublist(11),
          [0xA1, 0x20, 0x00, 0x01, 0xFF, 0x2C, 0x01]);
    });

    test('parseFile0 walks rows and numbers files', () {
      final layout = sys0LayoutFor('1747-L552'); // position 79, row 10
      final data = Uint8List(79 + 6 * 10);
      void row(int index, int code, int sizeBytes) {
        final base = 79 + index * 10;
        data[base] = code;
        data[base + 1] = sizeBytes & 0xFF;
        data[base + 2] = (sizeBytes >> 8) & 0xFF;
      }

      row(0, 0x82, 4); // O0 (2 elements)
      row(1, 0x83, 6); // I1 (3 elements)
      row(2, 0x84, 132); // S (66 elements)
      row(3, 0x81, 0); // reserved -> advances the number
      row(4, 0x89, 100); // N4 (50 elements)
      row(5, 0x86, 60); // T5 (10 elements)
      expect(parseFile0(layout, data), {
        'O0': 2,
        'I1': 3,
        'S': 66,
        'N4': 50,
        'T5': 10,
      });
    });
  });
}
