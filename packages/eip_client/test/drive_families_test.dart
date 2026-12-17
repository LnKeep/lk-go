import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:eip_client/eip_client.dart';
import 'package:eip_client/src/cip/message_router.dart';
import 'package:eip_client/src/eip/encapsulation.dart';
import 'package:test/test.dart';

Uint8List u16(int value) => Uint8List.fromList([value & 0xFF, value >> 8]);

Uint8List real(double value) {
  final bd = ByteData(4)..setFloat32(0, value, Endian.little);
  return bd.buffer.asUint8List();
}

Uint8List dint(int value) {
  final bd = ByteData(4)..setInt32(0, value, Endian.little);
  return bd.buffer.asUint8List();
}

/// A fake drive: answers Get Attribute Single by exact request bytes,
/// unknown requests get a CIP error — the strategy-fallback exerciser.
class FakeDrive {
  FakeDrive(this.replies);

  final Map<String, Uint8List> replies;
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
    seen.add(cip);
    final reply = replies[keyOf(cip)] ??
        Uint8List.fromList([cip[0] | 0x80, 0, 0x08, 0]); // service unsupported
    socket.add(EncapPacket.sendRRData(0x11223344, reply).encode());
  }

  Future<void> stop() => _server.close();
}

Uint8List valueReply(List<int> bytes) =>
    Uint8List.fromList([0x8E, 0, 0, 0, ...bytes]);

void main() {
  group('family registry', () {
    DriveProfile? p(String name) => DriveProfile.forProduct(name);

    test('routes product names to the right family, in order', () {
      expect(p('PowerFlex 525'), isA<PowerFlex520Profile>());
      expect(p('PowerFlex 523'), isA<PowerFlex520Profile>());
      expect(p('PowerFlex 753'), isA<PowerFlex750Profile>());
      expect(p('PowerFlex 755T'), isA<PowerFlex750Profile>());
      expect(p('PowerFlex 70 EC'), isA<PowerFlex7Profile>());
      expect(p('PowerFlex 700'), isA<PowerFlex7Profile>());
      expect(p('PowerFlex 40'), isA<PowerFlex4Profile>());
      expect(p('PowerFlex 4M'), isA<PowerFlex4Profile>());
      expect(p('CompactLogix 5380'), isNull);
      // Kinetix has no monitor profile — it gets the device card instead.
      expect(p('Kinetix 5500'), isNull);
    });

    test('experimental flags and fault families', () {
      expect(const PowerFlex520Profile().experimental, isFalse);
      expect(const PowerFlex750Profile().experimental, isTrue);
      expect(const PowerFlex4Profile().experimental, isTrue);
      expect(const PowerFlex520Profile().faultFamily, 'pf52x');
      expect(const PowerFlex750Profile().faultFamily, 'pf75x');
      expect(const PowerFlex7Profile().faultFamily, isNull);
    });
  });

  group('PowerFlex 750 profile', () {
    const profile = PowerFlex750Profile();

    test('decodes native REAL host parameters', () {
      final reading = profile.decode({
        1: real(42.75),
        7: real(3.12),
        8: real(402.5),
        11: real(561.4),
        951: dint(0),
      });
      expect(reading.heroValue, '42.75');
      expect(reading.rows.map((r) => r.value), ['3.12', '402.5', '561.4']);
      expect(reading.faulted, isFalse);
    });

    test('P951 is a memory, not an active alarm', () {
      final reading = profile.decode({951: dint(5)});
      expect(reading.faultCode, 5);
      expect(reading.faultIsCurrent, isFalse);
      expect(reading.faulted, isFalse); // last fault, drive may run fine
      expect(reading.faultText, contains('OverVoltage'));
      expect(reading.faultCause, isNotEmpty);
    });
  });

  group('PowerFlex 4 profile', () {
    const profile = PowerFlex4Profile();

    test('scales the display group at 0.1 Hz and 0.01 A', () {
      final reading = profile.decode({
        1: u16(605),
        2: u16(600),
        3: u16(250),
        4: u16(230),
        5: u16(324),
        7: u16(0),
      });
      expect(reading.heroValue, '60.5');
      expect(reading.rows.first.value, '60.0');
      expect(reading.rows[1].value, '2.50');
      expect(reading.faulted, isFalse);
    });

    test('faults decode from the pf4 catalog', () {
      final reading = profile.decode({7: u16(5)});
      expect(reading.faulted, isTrue);
      expect(reading.faultText, 'F5 OverVoltage');
    });
  });

  group('PowerFlex 70/700 profile', () {
    test('shows raw values and never claims a fault', () {
      const profile = PowerFlex7Profile();
      final reading = profile.decode({
        1: u16(500),
        3: u16(23),
        6: u16(460),
        12: u16(648),
      });
      expect(reading.heroValue, '500');
      expect(reading.heroCaption, contains('raw'));
      expect(reading.faulted, isFalse);
      expect(profile.footnote, contains('not field-verified'));
    });
  });

  group('access strategy fallback', () {
    late FakeDrive drive;

    tearDown(() => drive.stop());

    test('latches the working path after one failed attempt', () async {
      // 0x93 answers "service unsupported"; 0x0F carries the value.
      drive = FakeDrive({
        FakeDrive.keyOf(CipRequest.getAttributeSingle(0x0F, 1, 1)):
            valueReply([0xB3, 0x10]), // 4275
        FakeDrive.keyOf(CipRequest.getAttributeSingle(0x0F, 7, 1)):
            valueReply([0x00, 0x00]),
      });
      await drive.start();
      final client = PowerFlexClient('127.0.0.1',
          profile: const PowerFlex520Profile(), tcpPort: drive.port);
      await client.connect();
      addTearDown(client.close);

      final first = await client.readParameter(1);
      expect(ByteData.sublistView(first).getUint16(0, Endian.little), 4275);
      // First read tried 0x93, fell back to 0x0F.
      expect(drive.seen, hasLength(2));

      await client.readParameter(7);
      // Latched: the second parameter went straight to 0x0F.
      expect(drive.seen, hasLength(3));
      expect(drive.seen.last[3], 0x0F);
    });

    test('all paths failing surfaces the CIP error', () async {
      drive = FakeDrive({});
      await drive.start();
      final client = PowerFlexClient('127.0.0.1',
          profile: const PowerFlex750Profile(), tcpPort: drive.port);
      await client.connect();
      addTearDown(client.close);
      await expectLater(client.readParameter(1), throwsA(isA<CipError>()));
    });
  });
}
