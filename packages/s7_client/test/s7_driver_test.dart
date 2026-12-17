import 'dart:typed_data';

import 'package:s7_client/s7_client.dart';
import 'package:s7_client/testing.dart';
import 'package:test/test.dart';

void main() {
  late FakeS7Server server;
  late S7Driver driver;

  Future<void> start({
    Map<int, Uint8List>? dataBlocks,
    int merkerBytes = 2048,
    int pduSize = 960,
    bool putGetEnabled = true,
  }) async {
    server = FakeS7Server(
      dataBlocks: dataBlocks,
      merkerBytes: merkerBytes,
      pduSize: pduSize,
      putGetEnabled: putGetEnabled,
    );
    await server.start();
    driver = S7Driver('127.0.0.1', port: server.port);
    await driver.connect();
  }

  Future<void> stop() async {
    await driver.disconnect();
    await server.stop();
  }

  group('connect', () {
    test('negotiates the PDU size', () async {
      await start();
      expect(driver.pduSize, 960);
      await stop();

      await start(pduSize: 240);
      expect(driver.pduSize, 240);
      await stop();
    });
  });

  group('reads', () {
    test('every area and width decodes big-endian', () async {
      final db1 = Uint8List(16);
      ByteData.sublistView(db1)
        ..setInt16(0, -2)
        ..setFloat32(2, 3.14)
        ..setUint32(8, 70000);
      db1[6] = 0x08; // DBX6.3
      await start(dataBlocks: {1: db1});
      server.merker[10] = 0xFF;
      server.inputs[0] = 0x80;
      server.outputs[2] = 7;

      expect((await driver.read('DB1.DBW0')).value, -2);
      expect((await driver.read('DB1.DBW0:u16')).value, 0xFFFE);
      final real = (await driver.read('DB1.DBD2:f32')).value as double;
      expect(real, closeTo(3.14, 0.0001));
      expect((await driver.read('DB1.DBD8')).value, 70000);
      expect((await driver.read('DB1.DBX6.3')).value, true);
      expect((await driver.read('DB1.DBX6.2')).value, false);
      expect((await driver.read('MB10')).value, 255);
      expect((await driver.read('M10.7')).value, true);
      expect((await driver.read('I0.7')).value, true);
      expect((await driver.read('QB2')).value, 7);
      await stop();
    });

    test('a missing DB carries the optimized-block guide', () async {
      await start(dataBlocks: {1: Uint8List(4)});
      await expectLater(
        driver.read('DB99.DBW0'),
        throwsA(
          isA<S7Error>().having((e) => e.hint, 'hint', S7Hint.optimizedDb),
        ),
      );
      await stop();
    });

    test('PUT/GET disabled connects but refuses reads with the guide',
        () async {
      await start(putGetEnabled: false);
      await expectLater(
        driver.read('MW0'),
        throwsA(isA<S7Error>().having((e) => e.hint, 'hint', S7Hint.putGet)),
      );
      await stop();
    });
  });

  group('writes', () {
    test('words, reals and single bits round-trip', () async {
      final db1 = Uint8List(16);
      await start(dataBlocks: {1: db1});

      await driver.write('DB1.DBW0', -2);
      expect(ByteData.sublistView(server.dataBlocks[1]!).getInt16(0), -2);

      await driver.write('DB1.DBD2:f32', 3.14);
      final real = ByteData.sublistView(server.dataBlocks[1]!).getFloat32(2);
      expect(real, closeTo(3.14, 0.0001));

      // A bit write flips only its bit.
      server.merker[4] = 0x0F;
      await driver.write('M4.7', true);
      expect(server.merker[4], 0x8F);
      await driver.write('M4.0', false);
      expect(server.merker[4], 0x8E);
      await stop();
    });

    test('read-only inputs and bad values are rejected locally', () async {
      await start();
      await expectLater(driver.write('I0.0', true), throwsA(isA<S7Error>()));
      await expectLater(driver.write('IW2', 5), throwsA(isA<S7Error>()));
      await expectLater(
        driver.write('MW0', 1.5), // not a whole number
        throwsA(isA<S7Error>()),
      );
      await expectLater(
        driver.write('MW0', 70000), // does not fit INT
        throwsA(isA<S7Error>()),
      );
      expect(server.requestCount, 0); // nothing reached the CPU
      await stop();
    });
  });

  group('readMany coalescing', () {
    test('contiguous flag bytes fold into one Read Var item', () async {
      await start();
      final entries = await driver.readMany([
        for (var i = 0; i < 100; i++) 'MB$i',
      ]);
      expect(entries.every((e) => e.isOk), isTrue);
      expect(server.requestCount, 1);
      expect(
          server.readItems.single, (area: 0x83, db: 0, start: 0, count: 100));
      await stop();
    });

    test('disjoint runs share one request as separate items', () async {
      await start();
      final entries = await driver.readMany([
        'MB0', 'MB1', 'DB0.DBB0', // DB0 filtered below
      ]..removeLast());
      expect(entries.every((e) => e.isOk), isTrue);

      server.readItems.clear();
      server.requestCount = 0;
      await driver.readMany(['MB0', 'MB1', 'MB100', 'MB101']);
      expect(server.requestCount, 1);
      expect(server.readItems, [
        (area: 0x83, db: 0, start: 0, count: 2),
        (area: 0x83, db: 0, start: 100, count: 2),
      ]);
      await stop();
    });

    test('a small negotiated PDU splits the sweep into more requests',
        () async {
      await start(pduSize: 240);
      final entries = await driver.readMany([
        for (var i = 0; i < 500; i++) 'MB$i',
      ]);
      expect(entries.every((e) => e.isOk), isTrue);
      // 500 bytes with ~208-byte items in a 240-byte PDU: three requests.
      expect(server.requestCount, 3);
      for (final item in server.readItems) {
        expect(item.count, lessThanOrEqualTo(240 - 32));
      }
      await stop();
    });

    test('a smaller M area splits the run and caches dead bytes', () async {
      await start(merkerBytes: 512);
      final addresses = [for (var i = 0; i < 600; i++) 'MB$i'];

      final first = await driver.readMany(addresses);
      for (var i = 0; i < 512; i++) {
        expect(first[i].isOk, isTrue, reason: 'MB$i should read');
      }
      for (var i = 512; i < 600; i++) {
        expect(first[i].isOk, isFalse, reason: 'MB$i is past the area');
      }

      server.readItems.clear();
      final second = await driver.readMany(addresses);
      expect(second.take(512).every((e) => e.isOk), isTrue);
      for (final item in server.readItems) {
        expect(item.start + item.count, lessThanOrEqualTo(512));
      }
      await stop();
    });

    test('bits and words of one span share the block read', () async {
      await start();
      server.merker[4] = 0x08;
      ByteData.sublistView(server.merker).setInt16(6, 1234);
      final entries = await driver.readMany(['M4.3', 'MB5', 'MW6']);
      expect(entries[0].value!.value, true);
      expect(entries[2].value!.value, 1234);
      expect(server.requestCount, 1);
      expect(server.readItems.single, (area: 0x83, db: 0, start: 4, count: 4));
      await stop();
    });
  });

  group('identification', () {
    test('SZL 0x0011 yields the family, order number and version', () async {
      await start();
      final identity = await driver.identify();
      expect(identity.model, 'S7-1500');
      expect(identity.orderNumber, '6ES7 515-2AM01-0AB0');
      expect(identity.version, 'V2.9');
      await stop();
    });

    test('order numbers map to families', () {
      expect(S7Driver.modelFromOrderNumber('6ES7 214-1AG40-0XB0'), 'S7-1200');
      expect(S7Driver.modelFromOrderNumber('6ES7 315-2EH14-0AB0'), 'S7-300');
      expect(S7Driver.modelFromOrderNumber('6ES7 416-3XR05-0AB0'), 'S7-400');
      expect(S7Driver.modelFromOrderNumber('unknown'), 'S7 PLC');
    });
  });
}
