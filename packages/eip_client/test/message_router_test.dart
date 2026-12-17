import 'dart:typed_data';

import 'package:eip_client/src/cip/cip_status.dart';
import 'package:eip_client/src/cip/cip_types.dart';
import 'package:eip_client/src/cip/message_router.dart';
import 'package:test/test.dart';

void main() {
  test('Read Tag request bytes', () {
    expect(CipRequest.readTag('MyTag'), [
      0x4C, 0x04, // service, path words
      0x91, 0x05, 0x4D, 0x79, 0x54, 0x61, 0x67, 0x00,
      0x01, 0x00, // element count
    ]);
  });

  test('Unconnected Send wraps and routes to slot 0', () {
    final embedded = CipRequest.readTag('MyTag');
    expect(CipRequest.unconnectedSend(embedded), [
      0x52, 0x02, 0x20, 0x06, 0x24, 0x01, // service, CM path
      0x0A, 0x05, // priority, timeout ticks
      0x0C, 0x00, // embedded size = 12
      ...embedded,
      0x01, 0x00, // route words, reserved
      0x01, 0x00, // backplane port 1, slot 0
    ]);
  });

  test('Unconnected Send pads odd embedded requests', () {
    final odd = Uint8List.fromList([0x4C, 0x01, 0x91]);
    final wrapped = CipRequest.unconnectedSend(odd, slot: 3);
    expect(wrapped.sublist(wrapped.length - 5), [0x00, 0x01, 0x00, 0x01, 0x03]);
  });

  test('Write Tag request carries type, count and value', () {
    expect(CipRequest.writeTag('Tag2', CipType.dint, 1234), [
      0x4D, 0x03,
      0x91, 0x04, 0x54, 0x61, 0x67, 0x32,
      0xC4, 0x00, // DINT
      0x01, 0x00, // one element
      0xD2, 0x04, 0x00, 0x00, // 1234
    ]);
  });

  test('parses a successful DINT read reply', () {
    final reply = Uint8List.fromList(
        [0xCC, 0x00, 0x00, 0x00, 0xC4, 0x00, 0xD2, 0x04, 0x00, 0x00]);
    final response = CipResponse.parse(reply).checked();
    final result = TagReadResult.parse(response.data);
    expect(result.isStructure, false);
    expect(result.typeCode, CipType.dint);
    expect(CipType.decode(result.typeCode, result.raw), 1234);
  });

  test('parses a structure reply and its handle', () {
    final reply = Uint8List.fromList(
        [0xCC, 0x00, 0x00, 0x00, 0xA0, 0x02, 0xCE, 0x0F, 0x01, 0x02]);
    final result = TagReadResult.parse(CipResponse.parse(reply).checked().data);
    expect(result.isStructure, true);
    expect(result.structureHandle, 0x0FCE);
    expect(result.raw, [0x01, 0x02]);
  });

  test('error reply raises CipError with the CIP status text', () {
    final reply = Uint8List.fromList([0xCC, 0x00, 0x05, 0x00]);
    expect(
      () => CipResponse.parse(reply).checked(context: 'NoSuchTag'),
      throwsA(isA<CipError>()
          .having((e) => e.message, 'message', contains('tag not found'))),
    );
  });

  test('extended status words are extracted', () {
    final reply = Uint8List.fromList([0xCC, 0x00, 0xFF, 0x01, 0x07, 0x21]);
    final response = CipResponse.parse(reply);
    expect(response.status, 0xFF);
    expect(response.extendedStatus, [0x2107]);
  });

  test('STRING structure decodes by template', () {
    final bytes = Uint8List.fromList(
        [0x05, 0x00, 0x00, 0x00, 0x48, 0x65, 0x6C, 0x6C, 0x6F, 0x00, 0x00]);
    expect(CipType.decodeLogixString(bytes), 'Hello');
  });

  test('REAL and BOOL decode', () {
    expect(
        CipType.decode(
            CipType.real, Uint8List.fromList([0x00, 0x00, 0x02, 0x42])),
        32.5);
    expect(CipType.decode(CipType.boolType, Uint8List.fromList([0xFF])), true);
    expect(CipType.decode(CipType.boolType, Uint8List.fromList([0x00])), false);
  });

  test('arrays decode into lists', () {
    final bytes =
        Uint8List.fromList([0x01, 0x00, 0x02, 0x00, 0x03, 0x00, 0x04, 0x00]);
    expect(CipType.decode(CipType.intType, bytes), [1, 2, 3, 4]);
  });
}
