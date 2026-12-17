import 'dart:typed_data';

import 'package:s7_client/core.dart';
import 'package:s7_client/src/frame.dart';
import 'package:test/test.dart';

/// Golden-byte tests for the S7 stack: TPKT/COTP framing, setup, Read
/// and Write Var, and the error mapping that feeds the built-in
/// troubleshooting guide.
void main() {
  group('encoding', () {
    test('COTP connection request carries the rack/slot TSAP', () {
      expect(cotpConnectRequest(rack: 0, slot: 2), [
        0x03, 0x00, 0x00, 0x16, // TPKT
        17, 0xE0, 0x00, 0x00, 0x00, 0x01, 0x00, // CR
        0xC0, 0x01, 0x0A, // TPDU size
        0xC1, 0x02, 0x01, 0x00, // source TSAP
        0xC2, 0x02, 0x01, 0x02, // destination TSAP: rack 0 slot 2
      ]);
    });

    test('setup communication negotiates a 960-byte PDU', () {
      expect(setupRequest(reference: 1, pduSize: 960), [
        0x03, 0x00, 0x00, 0x19, 0x02, 0xF0, 0x80, // TPKT + COTP DT
        0x32, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x08, 0x00, 0x00, // header
        0xF0, 0x00, 0x00, 0x01, 0x00, 0x01, 0x03, 0xC0, // param
      ]);
    });

    test('Read Var item spec addresses the M area in bits', () {
      final frame = readRequest(
        reference: 2,
        items: [(S7Address.parse('MB0'), 4)],
      );
      expect(frame, [
        0x03, 0x00, 0x00, 0x1F, 0x02, 0xF0, 0x80, //
        0x32, 0x01, 0x00, 0x00, 0x00, 0x02, 0x00, 0x0E, 0x00, 0x00, //
        0x04, 0x01, // read var, one item
        0x12, 0x0A, 0x10, 0x02, 0x00, 0x04, 0x00, 0x00, 0x83, 0x00, 0x00, 0x00,
      ]);
    });

    test('Write Var of one bit uses the BIT transport', () {
      final frame = writeRequest(
        reference: 3,
        address: S7Address.parse('M2.1'),
        bytes: Uint8List.fromList([1]),
        asBit: true,
      );
      expect(frame, [
        0x03, 0x00, 0x00, 0x24, 0x02, 0xF0, 0x80, //
        0x32, 0x01, 0x00, 0x00, 0x00, 0x03, 0x00, 0x0E, 0x00, 0x05, //
        0x05, 0x01, //
        // Item spec: BIT transport, count 1, M area, bit address 17.
        0x12, 0x0A, 0x10, 0x01, 0x00, 0x01, 0x00, 0x00, 0x83, 0x00, 0x00, 0x11,
        0x00, 0x03, 0x00, 0x01, 0x01, // data: bit transport, 1 bit, ON
      ]);
    });
  });

  group('decoding', () {
    S7Pdu roundTrip(List<int> pdu) {
      final frame = s7Frame(Uint8List.fromList(pdu));
      return S7Pdu.decode(s7Payload(frame)!);
    }

    test('Read Var reply distributes item bytes and padding', () {
      final pdu = roundTrip([
        0x32, 0x03, 0x00, 0x00, 0x00, 0x02, 0x00, 0x02, 0x00, 0x0D, //
        0x00, 0x00, // no error
        0x04, 0x02, // two items
        0xFF, 0x04, 0x00, 0x18, 0xAA, 0xBB, 0xCC, // 3 bytes (24 bits)
        0x00, // pad to even
        0xFF, 0x03, 0x00, 0x01, 0x01, // one bit, ON
      ]);
      final items = parseReadItems(pdu, 2);
      expect(items[0].ok, isTrue);
      expect(items[0].bytes, [0xAA, 0xBB, 0xCC]);
      expect(items[1].bytes, [0x01]);
    });

    test('item errors map to the troubleshooting hints', () {
      final missingDb = S7ItemCode.toError(
        S7ItemCode.objectMissing,
        S7Address.parse('DB7.DBW0'),
      );
      expect(missingDb.hint, S7Hint.optimizedDb);
      expect(missingDb.message, contains('DB7'));
      expect(S7Error.guideFor(missingDb.hint), contains('Optimized block'));

      final denied = S7ItemCode.toError(
        S7ItemCode.accessDenied,
        S7Address.parse('MW0'),
      );
      expect(denied.hint, S7Hint.putGet);
      expect(S7Error.guideFor(denied.hint), contains('PUT/GET'));

      final range = S7ItemCode.toError(
        S7ItemCode.outOfRange,
        S7Address.parse('MW5000'),
      );
      expect(range.hint, S7Hint.none);
    });

    test('header error 0x8104 is the PUT/GET-disabled signature', () {
      final pdu = roundTrip([
        0x32, 0x03, 0x00, 0x00, 0x00, 0x05, 0x00, 0x02, 0x00, 0x00, //
        0x81, 0x04, // function not allowed
        0x04, 0x00,
      ]);
      expect(
        pdu.checkHeaderError,
        throwsA(
          isA<S7Error>().having((e) => e.hint, 'hint', S7Hint.putGet),
        ),
      );
    });

    test('a truncated PDU is rejected, not misread', () {
      expect(
        () => S7Pdu.decode(
          Uint8List.fromList([0x32, 0x03, 0, 0, 0, 1, 0, 20, 0, 0, 0, 0]),
        ),
        throwsA(isA<S7Error>()),
      );
    });
  });

  group('SZL module records', () {
    S7Pdu szlPdu(List<int> ausbg1, List<int> ausbg2) {
      final record = Uint8List(28);
      ByteData.sublistView(record).setUint16(0, 0x0001);
      record.setRange(2, 22, '6ES7 315-2EH14-0AB0'.padRight(20).codeUnits);
      record.setRange(24, 26, ausbg1);
      record.setRange(26, 28, ausbg2);
      final data = Uint8List.fromList([
        0xFF, 0x09, 0x00, 32, // success, byte count
        0x00, 0x11, 0x00, 0x00, // SZL id + index
        0x00, 28, 0x00, 0x01, // record length + count
        ...record,
      ]);
      return S7Pdu(
        rosctr: S7Rosctr.userData,
        reference: 1,
        errorClass: 0,
        errorCode: 0,
        param: Uint8List(0),
        data: data,
      );
    }

    test('the firmware version comes from Ausbg2 when it is set', () {
      final records = szlPdu([0x00, 0x01], [0x03, 0x02]);
      expect(parseSzlModuleRecords(records).single.version, 'V3.2');
    });

    test('a zero Ausbg2 falls back to Ausbg1', () {
      final records = szlPdu([0x03, 0x03], [0x00, 0x00]);
      expect(parseSzlModuleRecords(records).single.version, 'V3.3');
    });
  });
}
