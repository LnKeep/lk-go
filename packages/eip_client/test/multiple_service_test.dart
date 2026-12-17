import 'dart:typed_data';

import 'package:eip_client/src/cip/message_router.dart';
import 'package:test/test.dart';

void main() {
  test('builds header, offset table and concatenated requests', () {
    final a = CipRequest.readTag('Tag2'); // 10 bytes
    final b = CipRequest.readTag('MyTag'); // 12 bytes
    final packet = MultipleServicePacket.build([a, b]);
    expect(packet.sublist(0, 6), [0x0A, 0x02, 0x20, 0x02, 0x24, 0x01]);
    expect(packet.sublist(6, 8), [0x02, 0x00]); // count
    expect(packet.sublist(8, 10), [0x06, 0x00]); // first offset: 2 + 2*2
    expect(packet.sublist(10, 12), [0x06 + a.length, 0x00]);
    expect(packet.sublist(12, 12 + a.length), a);
    expect(packet.sublist(12 + a.length), b);
  });

  test('parses embedded replies in order, including failures', () {
    // Two embedded replies: DINT=7 success, then status 0x05 failure.
    final first = [0xCC, 0x00, 0x00, 0x00, 0xC4, 0x00, 7, 0, 0, 0];
    final second = [0xCC, 0x00, 0x05, 0x00];
    final data = Uint8List.fromList([
      0x02, 0x00, // count
      0x06, 0x00, // offset of first
      0x06 + first.length, 0x00, // offset of second
      ...first,
      ...second,
    ]);
    final replies = MultipleServicePacket.parseReplies(data);
    expect(replies.length, 2);
    expect(replies[0].isSuccess, true);
    expect(replies[0].data.sublist(0, 2), [0xC4, 0x00]);
    expect(replies[1].isSuccess, false);
    expect(replies[1].status, 0x05);
  });

  test('outer 0x1E passes checked() only when allowed', () {
    final outer = Uint8List.fromList([0x8A, 0x00, 0x1E, 0x00]);
    expect(CipResponse.parse(outer).checked(allowEmbeddedError: true).status,
        0x1E);
    expect(() => CipResponse.parse(outer).checked(), throwsA(anything));
  });

  test('rejects a corrupt offset table', () {
    final data = Uint8List.fromList([0x02, 0x00, 0x50, 0x00, 0x06, 0x00]);
    expect(() => MultipleServicePacket.parseReplies(data), throwsA(anything));
  });

  test('fragmented read request carries the byte offset', () {
    expect(CipRequest.readTagFragmented('Tag2', offset: 480), [
      0x52, 0x03,
      0x91, 0x04, 0x54, 0x61, 0x67, 0x32,
      0x01, 0x00, // elements
      0xE0, 0x01, 0x00, 0x00, // offset 480
    ]);
  });
}
