import 'dart:typed_data';

import 'package:eip_client/src/pccc/pccc_frames.dart';
import 'package:eip_client/src/pccc/plc5_codec.dart';
import 'package:eip_client/src/pccc/range_planner.dart';
import 'package:test/test.dart';

// The PLC-5 frame goldens are ported byte-identical from the LineKeeper
// gateway's tests/test_plc5_frames.py — both ends must stay in lockstep.

const rid = [0x07, 0x4C, 0x4B, 0x00, 0x00, 0x00, 0x00];

Uint8List reply(int tns,
    {List<int> payload = const [], int sts = 0x00, int cmd = 0x4F}) {
  return Uint8List.fromList(
      [...rid, cmd, sts, tns & 0xFF, (tns >> 8) & 0xFF, ...payload]);
}

void main() {
  group('requestor id', () {
    test('is 7 bytes and its length byte counts itself', () {
      expect(pcccRequestorId.length, 7);
      expect(pcccRequestorId[0], 0x07);
      expect(pcccRequestorId.sublist(1, 3), [0x4C, 0x4B]); // 'LK'
    });
  });

  group('PLC-5 word-range frames', () {
    test('logical ascii', () {
      expect(
          plc5LogicalAscii('N7:0'), [0x00, 0x24, 0x4E, 0x37, 0x3A, 0x30, 0x00]);
    });

    test('word-range read golden (N7:0, 10 words, TNS 0x1234)', () {
      expect(buildPlc5WordRangeRead(0x1234, 'N7:0', 10), [
        ...rid,
        0x0F, 0x00, // CMD, STS
        0x34, 0x12, // TNS LE
        0x01, // FNC word-range read
        0x00, 0x00, // packet offset
        0x0A, 0x00, // total transaction
        0x00, 0x24, 0x4E, 0x37, 0x3A, 0x30, 0x00, // "$N7:0"
        0x0A, // size
      ]);
    });

    test('word-range write golden (F8:2, two words, TNS 1)', () {
      expect(buildPlc5WordRangeWrite(0x0001, 'F8:2', [0x1111, 0x2222]), [
        ...rid,
        0x0F, 0x00,
        0x01, 0x00,
        0x00, // FNC word-range write
        0x00, 0x00,
        0x02, 0x00,
        0x00, 0x24, 0x46, 0x38, 0x3A, 0x32, 0x00, // "$F8:2"
        0x11, 0x11, 0x22, 0x22,
      ]);
    });

    test('word count bounds', () {
      expect(() => buildPlc5WordRangeRead(1, 'N7:0', 0),
          throwsA(isA<PcccError>()));
      expect(() => buildPlc5WordRangeRead(1, 'N7:0', 300),
          throwsA(isA<PcccError>()));
      expect(() => buildPlc5WordRangeWrite(1, 'N7:0', []),
          throwsA(isA<PcccError>()));
    });
  });

  group('reply parsing', () {
    test('success payload', () {
      expect(parsePcccReply(reply(7, payload: [0x2A, 0x00]), expectTns: 7),
          [0x2A, 0x00]);
    });

    test('STS error text by high nibble', () {
      expect(
          () => parsePcccReply(reply(7, sts: 0x70)),
          throwsA(isA<PcccError>()
              .having((e) => e.message, 'message', contains('Program mode'))));
    });

    test('extended status', () {
      expect(
          () => parsePcccReply(reply(7, sts: 0xF0, payload: [0x12])),
          throwsA(isA<PcccError>()
              .having((e) => e.message, 'message', contains('0x12'))));
    });

    test('TNS mismatch and short replies', () {
      expect(() => parsePcccReply(reply(9), expectTns: 7),
          throwsA(isA<PcccError>()));
      expect(() => parsePcccReply(Uint8List.fromList([0x07, 0x00])),
          throwsA(isA<PcccError>()));
    });

    test('missing echo bit on the command', () {
      expect(
          () => parsePcccReply(reply(7, cmd: 0x0F)), throwsA(isA<PcccError>()));
    });
  });

  group('PLC-5 value codecs', () {
    test('word files decode as signed 16-bit', () {
      expect(plc5WordsToValue([0xFFFF], 'N'), -1);
      expect(plc5WordsToValue([5], 'B'), 5);
    });

    test('REAL round trips low word first', () {
      final words = plc5ValueToWords(59.94, 'F');
      expect(words, [0xC28F, 0x426F]);
      final back = plc5WordsToValue(words, 'F') as double;
      expect(back, closeTo(59.94, 0.005));
      expect(plc5ValueToWords(3.14, 'F'), [0xF5C3, 0x4048]);
    });

    test('DINT round trips', () {
      final words = plc5ValueToWords(-123456, 'L');
      expect(words, [0x1DC0, 0xFFFE]);
      expect(plc5WordsToValue(words, 'L'), -123456);
    });

    test('words from bytes drops a trailing odd byte', () {
      expect(plc5WordsFromBytes(Uint8List.fromList([0x01, 0x00, 0xFF, 0xFF])),
          [1, 0xFFFF]);
      expect(plc5WordsFromBytes(Uint8List.fromList([0x01, 0x00, 0xAA])), [1]);
    });
  });

  group('transactions', () {
    test('wrap at 0xFFFF and never return 0', () {
      final tns = PcccTransactions(0xFFFE);
      expect(tns.next(), 0xFFFF);
      expect(tns.next(), 1);
    });
  });

  group('range planner', () {
    test('merges nearby elements and splits on the gap', () {
      final ranges = planRanges([
        for (final e in [0, 1, 2, 7, 20, 21]) (offset: e, size: 1)
      ], 4, 60);
      expect(ranges, [
        (start: 0, count: 8),
        (start: 20, count: 2),
      ]);
    });

    test('caps a range at maxLen', () {
      final ranges = planRanges(
          [for (var e = 0; e < 40; e++) (offset: e, size: 1)], 4, 10);
      expect(ranges, [
        (start: 0, count: 10),
        (start: 10, count: 10),
        (start: 20, count: 10),
        (start: 30, count: 10),
      ]);
    });
  });
}
