import 'dart:typed_data';

import 'package:eip_client/src/eip/encapsulation.dart';
import 'package:test/test.dart';

void main() {
  test('RegisterSession encodes to the canonical 28-byte packet', () {
    final bytes = EncapPacket.registerSession().encode();
    expect(bytes, [
      0x65, 0x00, // command
      0x04, 0x00, // data length
      0x00, 0x00, 0x00, 0x00, // session handle
      0x00, 0x00, 0x00, 0x00, // status
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // sender context
      0x00, 0x00, 0x00, 0x00, // options
      0x01, 0x00, // protocol version
      0x00, 0x00, // options flags
    ]);
  });

  test('decode round-trips an encoded packet', () {
    final original = EncapPacket(
      command: EncapCommand.sendRRData,
      sessionHandle: 0xDEADBEEF,
      data: Uint8List.fromList([1, 2, 3]),
    );
    final decoded = EncapPacket.decode(original.encode());
    expect(decoded.command, EncapCommand.sendRRData);
    expect(decoded.sessionHandle, 0xDEADBEEF);
    expect(decoded.status, 0);
    expect(decoded.data, [1, 2, 3]);
  });

  test('packetLength handles partial and concatenated buffers', () {
    final packet = EncapPacket(
      command: EncapCommand.registerSession,
      data: Uint8List.fromList([1, 0, 0, 0]),
    ).encode();
    expect(EncapPacket.packetLength(packet.sublist(0, 10)), null);
    expect(EncapPacket.packetLength(packet.sublist(0, 27)), null);
    expect(EncapPacket.packetLength(packet), 28);
    expect(EncapPacket.packetLength(Uint8List.fromList([...packet, ...packet])),
        28);
  });

  test('sendRRData wraps CIP into CPF and unpacks the reply', () {
    final cip = Uint8List.fromList([0xCC, 0x00, 0x00, 0x00]);
    final packet = EncapPacket.sendRRData(0x11223344, cip);
    final data = packet.data;
    final bd = ByteData.sublistView(data);
    expect(bd.getUint32(0, Endian.little), 0); // interface handle
    expect(bd.getUint16(6, Endian.little), 2); // item count
    expect(bd.getUint16(8, Endian.little), 0x0000); // null address item
    expect(bd.getUint16(12, Endian.little), 0x00B2); // data item
    expect(bd.getUint16(14, Endian.little), cip.length);
    expect(packet.unpackSendRRData(), cip);
  });
}
