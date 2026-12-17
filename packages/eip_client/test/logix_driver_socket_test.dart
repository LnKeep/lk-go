import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:eip_client/eip_client.dart';
import 'package:eip_client/src/cip/message_router.dart';
import 'package:eip_client/src/eip/encapsulation.dart';
import 'package:test/test.dart';

/// A fake Logix controller: real TCP 44818 framing, canned CIP replies.
/// Requests are matched by their exact embedded bytes, so the test
/// exercises the driver's real encoding end to end.
class FakeLogix {
  FakeLogix(this.replies);

  /// Embedded CIP request bytes (hex string) -> CIP reply bytes.
  final Map<String, Uint8List> replies;

  /// Every embedded request the server saw, in order.
  final List<Uint8List> seen = [];

  late final ServerSocket _server;
  int get port => _server.port;

  static String keyOf(Uint8List request) =>
      request.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((socket) {
      final buffer = BytesBuilder();
      socket.listen((chunk) {
        buffer.add(chunk);
        var bytes = buffer.toBytes();
        while (true) {
          final length = EncapPacket.packetLength(bytes);
          if (length == null) break;
          final packet = EncapPacket.decode(bytes);
          bytes = Uint8List.sublistView(bytes, length);
          _handle(socket, packet);
        }
        buffer.clear();
        buffer.add(bytes);
      });
    });
  }

  void _handle(Socket socket, EncapPacket packet) {
    if (packet.command == EncapCommand.registerSession) {
      socket.add(EncapPacket(
        command: EncapCommand.registerSession,
        sessionHandle: 0x11223344,
        data: packet.data,
      ).encode());
      return;
    }
    if (packet.command != EncapCommand.sendRRData) return;
    final cip = packet.unpackSendRRData();
    // Strip the Unconnected Send wrapper: service, path, priority/ticks,
    // embedded size, embedded request.
    final pathWords = cip[1];
    final headerEnd = 2 + pathWords * 2 + 2;
    final embeddedSize =
        ByteData.sublistView(cip).getUint16(headerEnd, Endian.little);
    final embedded =
        Uint8List.sublistView(cip, headerEnd + 2, headerEnd + 2 + embeddedSize);
    seen.add(embedded);
    final reply = replies[keyOf(embedded)] ??
        Uint8List.fromList([embedded[0] | 0x80, 0, 0x05, 0]); // path unknown
    socket.add(EncapPacket.sendRRData(0x11223344, reply).encode());
  }

  Future<void> stop() => _server.close();
}

/// Success reply for a Read Tag: type code + little-endian value bytes.
Uint8List readReply(int typeCode, List<int> valueBytes) {
  final data = Uint8List(4 + 2 + valueBytes.length);
  data[0] = 0x4C | 0x80;
  ByteData.sublistView(data).setUint16(4, typeCode, Endian.little);
  data.setRange(6, 6 + valueBytes.length, valueBytes);
  return data;
}

Uint8List dintReply(int value) {
  final bytes = ByteData(4)..setInt32(0, value, Endian.little);
  return readReply(CipType.dint, bytes.buffer.asUint8List());
}

/// Wraps per-request replies into a Multiple Service Packet reply.
Uint8List multiReply(List<Uint8List> parts) {
  final out = BytesBuilder();
  out.add([0x0A | 0x80, 0, 0x00, 0]);
  final count = ByteData(2)..setUint16(0, parts.length, Endian.little);
  out.add(count.buffer.asUint8List());
  var offset = 2 + 2 * parts.length;
  for (final part in parts) {
    final o = ByteData(2)..setUint16(0, offset, Endian.little);
    out.add(o.buffer.asUint8List());
    offset += part.length;
  }
  for (final part in parts) {
    out.add(part);
  }
  return out.toBytes();
}

void main() {
  // Shift_Reg = bits 0, 7, 14, 21 set.
  const shiftValue = 0x00204081;

  late FakeLogix plc;
  late LogixDriver driver;

  Uint8List readRequest(String tag) => CipRequest.readTag(tag);

  setUp(() async {
    final read = dintReply(shiftValue);
    final speed = dintReply(1200);
    plc = FakeLogix({
      // Single reads (used when a batch has one request).
      FakeLogix.keyOf(readRequest('Shift_Reg')): read,
      FakeLogix.keyOf(readRequest('Speed')): speed,
      // The batched pair, either request order.
      FakeLogix.keyOf(MultipleServicePacket.build(
              [readRequest('Shift_Reg'), readRequest('Speed')])):
          multiReply([read, speed]),
      FakeLogix.keyOf(MultipleServicePacket.build(
              [readRequest('Speed'), readRequest('Shift_Reg')])):
          multiReply([speed, read]),
      // 'Nope.3' folds to parent 'Nope', which the controller rejects.
      FakeLogix.keyOf(MultipleServicePacket.build(
          [readRequest('Speed'), readRequest('Nope')])): multiReply([
        speed,
        Uint8List.fromList([0x4C | 0x80, 0, 0x05, 0])
      ]),
      FakeLogix.keyOf(MultipleServicePacket.build(
          [readRequest('Nope'), readRequest('Speed')])): multiReply([
        Uint8List.fromList([0x4C | 0x80, 0, 0x05, 0]),
        speed
      ]),
    });
    await plc.start();
    driver = LogixDriver('127.0.0.1');
  });

  tearDown(() async {
    await driver.disconnect();
    await plc.stop();
  });

  Future<void> connect() async {
    driver = LogixDriver('127.0.0.1', tcpPort: plc.port);
    await driver.connect();
  }

  test('readMany folds bit addresses into one parent read', () async {
    await connect();
    final entries = await driver
        .readMany(['Shift_Reg.0', 'Shift_Reg.3', 'Shift_Reg.21', 'Speed']);
    expect(entries, hasLength(4));
    expect(entries[0].value!.value, isTrue); // bit 0
    expect(entries[0].value!.typeName, 'BOOL');
    expect(entries[1].value!.value, isFalse); // bit 3
    expect(entries[2].value!.value, isTrue); // bit 21
    expect(entries[3].value!.value, 1200);
    // Shift_Reg read once despite three bit addresses.
    final reads = plc.seen
        .where((r) => FakeLogix.keyOf(r).contains(
            FakeLogix.keyOf(Uint8List.fromList('Shift_Reg'.codeUnits))))
        .length;
    expect(reads, 1);
  });

  test('readMany with duplicates and parent+bit mixed', () async {
    await connect();
    final entries = await driver
        .readMany(['Shift_Reg', 'Shift_Reg.7', 'Shift_Reg', 'Shift_Reg.8']);
    expect(entries, hasLength(4));
    expect(entries[0].value!.value, shiftValue);
    expect(entries[1].value!.value, isTrue);
    expect(entries[2].value!.value, shiftValue);
    expect(entries[3].value!.value, isFalse);
  });

  test('unknown tag fails its entry, not the batch', () async {
    await connect();
    final entries = await driver.readMany(['Speed', 'Nope.3']);
    expect(entries[0].isOk, isTrue);
    expect(entries[1].isOk, isFalse);
  });

  test('bit write sends Read-Modify-Write with the tag size', () async {
    await connect();
    plc.replies[FakeLogix.keyOf(
            CipRequest.readModifyWrite('Shift_Reg', 4, 1 << 5, -1))] =
        Uint8List.fromList([0x4E | 0x80, 0, 0x00, 0]);
    await driver.write('Shift_Reg.5', true);
    final rmw = plc.seen.last;
    expect(rmw[0], 0x4E);
  });
}
