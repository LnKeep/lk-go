import 'dart:io';
import 'dart:typed_data';

import 'package:modbus_client/modbus_client.dart';
import 'package:modbus_client/testing.dart';
import 'package:test/test.dart';

void main() {
  late FakeModbusServer server;
  late ModbusDriver driver;

  Future<void> start({
    Map<int, int>? holding,
    Map<int, int>? input,
    Map<int, bool>? coils,
    Map<int, bool>? discrete,
    int unitId = 1,
    bool swapWords = false,
  }) async {
    server = FakeModbusServer(
      holding: holding,
      input: input,
      coils: coils,
      discrete: discrete,
    );
    await server.start();
    driver = ModbusDriver(
      '127.0.0.1',
      port: server.port,
      unitId: unitId,
      swapWords: swapWords,
    );
    await driver.connect();
  }

  Future<void> stop() async {
    await driver.disconnect();
    await server.stop();
  }

  group('single reads', () {
    test('all four areas round-trip', () async {
      await start(
        holding: {100: 0x1234},
        input: {5: 777},
        coils: {34: true},
        discrete: {12: false},
      );
      expect((await driver.read('hr100')).value, 0x1234);
      expect((await driver.read('hr100')).typeName, 'UINT');
      expect((await driver.read('ir5')).value, 777);
      expect((await driver.read('co34')).value, true);
      expect((await driver.read('di12')).value, false);
      await stop();
    });

    test('signed, 32-bit and float decode respect word order', () async {
      // 0x4048F5C3 is 3.14 as IEEE-754; high word first by default.
      await start(
        holding: {
          0: 0xFFFE, // -2 as i16
          10: 0x4048, 11: 0xF5C3, // f32 3.14 big word order
          20: 0xF5C3, 21: 0x4048, // the same float, words swapped
          30: 0x0001, 31: 0x0000, // i32 65536 high-first
        },
      );
      expect((await driver.read('hr0:i16')).value, -2);
      expect((await driver.read('hr0')).value, 0xFFFE);
      final pi = (await driver.read('hr10:f32')).value as double;
      expect(pi, closeTo(3.14, 0.0001));
      expect((await driver.read('hr30:i32')).value, 65536);
      expect((await driver.read('hr30:u32')).value, 65536);

      driver.swapWords = true;
      final swapped = (await driver.read('hr20:f32')).value as double;
      expect(swapped, closeTo(3.14, 0.0001));
      await stop();
    });

    test('bit-in-register reads as BOOL', () async {
      await start(holding: {100: 0x0008});
      expect((await driver.read('hr100.3')).value, true);
      expect((await driver.read('hr100.2')).value, false);
      expect((await driver.read('hr100.3')).typeName, 'BOOL');
      await stop();
    });

    test('missing points surface the device error', () async {
      await start(holding: {0: 1});
      await expectLater(
        driver.read('hr999'),
        throwsA(
          isA<ModbusError>().having(
            (e) => e.isIllegalDataAddress,
            'illegal address',
            isTrue,
          ),
        ),
      );
      await stop();
    });

    test('unit id travels in every frame', () async {
      await start(holding: {0: 1}, unitId: 17);
      await driver.read('hr0');
      expect(server.requests.single.unit, 17);
      await stop();
    });
  });

  group('writes', () {
    test('FC5 coil, FC6 register, FC16 pair, bit RMW', () async {
      await start(holding: {50: 0x00F0, 60: 0, 61: 0}, coils: {7: false});

      await driver.write('co7', true);
      expect(server.coils[7], isTrue);

      await driver.write('hr50', 4660);
      expect(server.holding[50], 4660);

      await driver.write('hr60:f32', 3.14);
      expect(server.holding[60], 0x4048);
      expect(server.holding[61], 0xF5C3);

      // Bit RMW touches only its bit: 4660 = 0x1234, set bit 0.
      await driver.write('hr50.0', true);
      expect(server.holding[50], 0x1235);
      await driver.write('hr50.4', false);
      expect(server.holding[50], 0x1225);
      await stop();
    });

    test('word swap applies to 32-bit writes', () async {
      await start(holding: {60: 0, 61: 0}, swapWords: true);
      await driver.write('hr60:u32', 65536);
      expect(server.holding[60], 0x0000); // low word first
      expect(server.holding[61], 0x0001);
      await stop();
    });

    test('FC15 writes a run of coils in one request', () async {
      await start(coils: {for (var i = 0; i < 20; i++) i: false});
      await driver.writeCoils(4, [true, false, true, true, false, true]);
      expect(
        [for (var i = 4; i < 10; i++) server.coils[i]],
        [true, false, true, true, false, true],
      );
      final write = server.requests.single;
      expect((write.function, write.start, write.count), (15, 4, 6));
      await stop();
    });

    test('read-only areas and bad values are rejected locally', () async {
      await start(input: {1: 5}, discrete: {1: true}, holding: {1: 0});
      await expectLater(driver.write('ir1', 1), throwsA(isA<ModbusError>()));
      await expectLater(driver.write('di1', true), throwsA(isA<ModbusError>()));
      await expectLater(
        driver.write('hr1', 70000), // does not fit u16
        throwsA(isA<ModbusError>()),
      );
      await expectLater(
        driver.write('hr1:i16', -40000),
        throwsA(isA<ModbusError>()),
      );
      await expectLater(
        driver.write('hr1', 1.5), // not a whole number
        throwsA(isA<ModbusError>()),
      );
      // Nothing reached the device.
      expect(server.requests.where((r) => r.function >= 5), isEmpty);
      await stop();
    });
  });

  group('stale replies', () {
    test('a late exception reply cannot fail the next request', () async {
      // Scripted raw server: full control over reply timing.
      final raw = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      late Socket peer;
      final received = BytesBuilder();
      raw.listen((socket) {
        peer = socket;
        socket.listen(received.add);
      });

      final d = ModbusDriver(
        '127.0.0.1',
        port: raw.port,
        timeout: const Duration(milliseconds: 150),
      );
      await d.connect();

      // Every read here is one FC3 request: 7-byte MBAP + 5-byte PDU.
      Future<List<Uint8List>> requests(int count) async {
        while (received.length < count * 12) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        final bytes = received.toBytes();
        return [
          for (var i = 0; i < count; i++)
            Uint8List.sublistView(bytes, i * 12, i * 12 + 12),
        ];
      }

      Uint8List mbap(int transactionId, int unit, List<int> pdu) {
        final reply = Uint8List(7 + pdu.length);
        ByteData.sublistView(reply)
          ..setUint16(0, transactionId)
          ..setUint16(4, pdu.length + 1);
        reply[6] = unit;
        reply.setAll(7, pdu);
        return reply;
      }

      // Request A gets no reply and times out.
      await expectLater(d.read('hr0'), throwsA(isA<ModbusError>()));

      // Request B goes out; while it waits, A's late ILLEGAL DATA
      // ADDRESS exception lands. It must be dropped, not fail B.
      final b = d.read('hr1');
      final frames = await requests(2);
      final tidA = ByteData.sublistView(frames[0]).getUint16(0);
      peer.add(mbap(tidA, frames[0][6], [0x83, 0x02]));

      // The real reply to B follows: hr1 = 42.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final tidB = ByteData.sublistView(frames[1]).getUint16(0);
      peer.add(mbap(tidB, frames[1][6], [0x03, 0x02, 0x00, 0x2A]));

      expect((await b).value, 42);
      await d.disconnect();
      await raw.close();
    });
  });

  group('readMany coalescing', () {
    test('contiguous registers fold into 125-register blocks', () async {
      await start(holding: {for (var i = 0; i <= 300; i++) i: i});
      final entries = await driver.readMany([
        for (var i = 0; i <= 300; i++) 'hr$i',
      ]);
      expect(entries.every((e) => e.isOk), isTrue);
      expect(entries[250].value!.value, 250);

      final reads = server.requests.where((r) => r.function == 3).toList();
      expect(reads, hasLength(3)); // 301 registers / 125 per request
      expect(reads[0].start, 0);
      expect(reads[0].count, 125);
      expect(reads[2].start, 250);
      expect(reads[2].count, 51);
      await stop();
    });

    test('gaps split runs; areas never mix', () async {
      await start(
        holding: {0: 1, 1: 2, 200: 9},
        coils: {3: true, 4: false},
      );
      final entries = await driver.readMany([
        'hr0',
        'hr1',
        'hr200',
        'co3',
        'co4',
      ]);
      expect(entries.every((e) => e.isOk), isTrue);

      final reads = server.requests.where((r) => r.function <= 4).toList();
      expect(reads.map((r) => (r.function, r.start, r.count)), [
        (3, 0, 2),
        (3, 200, 1),
        (1, 3, 2),
      ]);
      await stop();
    });

    test('a 32-bit point extends its block', () async {
      await start(holding: {0: 0, 1: 0, 2: 0});
      final entries = await driver.readMany(['hr0', 'hr1:u32']);
      expect(entries.every((e) => e.isOk), isTrue);
      final read = server.requests.single;
      expect((read.start, read.count), (0, 3));
      await stop();
    });

    test('bits of one register share a single read', () async {
      await start(holding: {10: 0x0005});
      final entries = await driver.readMany(['hr10.0', 'hr10.1', 'hr10.2']);
      expect(entries.map((e) => e.value!.value), [true, false, true]);
      expect(server.requests, hasLength(1));
      await stop();
    });

    test('missing registers split the block and are cached as dead', () async {
      // The device only has 0..99; a discovery-style sweep asks 0..149.
      await start(holding: {for (var i = 0; i < 100; i++) i: i});
      final addresses = [for (var i = 0; i < 150; i++) 'hr$i'];

      final first = await driver.readMany(addresses);
      for (var i = 0; i < 100; i++) {
        expect(first[i].isOk, isTrue, reason: 'hr$i should read');
        expect(first[i].value!.value, i);
      }
      for (var i = 100; i < 150; i++) {
        expect(first[i].isOk, isFalse, reason: 'hr$i should fail');
      }

      // Second sweep: the dead range is remembered — every request the
      // device sees now stays inside 0..99.
      server.requests.clear();
      final second = await driver.readMany(addresses);
      expect(second.take(100).every((e) => e.isOk), isTrue);
      expect(second.skip(100).every((e) => !e.isOk), isTrue);
      for (final read in server.requests) {
        expect(read.start + read.count - 1, lessThan(100));
      }
      await stop();
    });
  });
}
