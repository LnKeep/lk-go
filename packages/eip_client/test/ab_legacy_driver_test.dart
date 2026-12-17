import 'dart:typed_data';

import 'package:eip_client/eip_client.dart';
import 'package:eip_client/testing.dart';
import 'package:test/test.dart';

Uint8List _words(List<int> words) => Uint8List.fromList([
      for (final w in words) ...[w & 0xFF, (w >> 8) & 0xFF]
    ]);

void main() {
  late FakePcccServer plc;

  setUp(() async {
    plc = FakePcccServer();
    await plc.start();
  });

  tearDown(() => plc.stop());

  Future<AbLegacyDriver> connect(
      {AbLegacyFamily family = AbLegacyFamily.slc,
      int maxRangeWords = 60}) async {
    final driver = AbLegacyDriver('127.0.0.1',
        family: family, tcpPort: plc.port, maxRangeWords: maxRangeWords);
    await driver.connect();
    addTearDown(driver.disconnect);
    return driver;
  }

  group('SLC reads', () {
    test('ten consecutive words go out as one range request', () async {
      plc.slcFiles['N7'] = _words([for (var i = 0; i < 10; i++) i * 11]);
      final driver = await connect();
      final entries =
          await driver.readMany([for (var i = 0; i < 10; i++) 'N7:$i']);
      expect(plc.fncs, [0xA2]);
      for (var i = 0; i < 10; i++) {
        expect(entries[i].isOk, isTrue, reason: entries[i].toString());
        expect(entries[i].value!.value, i * 11);
        expect(entries[i].value!.typeName, 'INT');
      }
    });

    test('two-word files halve the range cap', () async {
      plc.slcFiles['F8'] = Uint8List(40 * 4);
      final driver = await connect(maxRangeWords: 20);
      final entries =
          await driver.readMany([for (var i = 0; i < 40; i++) 'F8:$i']);
      expect(entries.every((e) => e.isOk), isTrue);
      expect(plc.fncs.length, 4); // 40 REAL elements / 10 per range
    });

    test('a rejected range falls back to per-element reads', () async {
      plc.slcFiles['N7'] = _words([1, 2, 3]);
      plc.rejectRanges = true;
      final driver = await connect();
      final entries = await driver.readMany(['N7:0', 'N7:1', 'N7:2']);
      expect(entries.map((e) => e.value!.value), [1, 2, 3]);
      expect(plc.fncs.length, 4); // 1 failed range + 3 singles
    });

    test('bits, members and strings', () async {
      plc.slcFiles['B3'] = _words([0x20]);
      plc.slcFiles['T4'] = Uint8List.fromList(
          [0x00, 0x60, 0xF4, 0x01, 0x2C, 0x01]); // TT+DN, PRE 500, ACC 300
      final st = Uint8List(84);
      st[0] = 5;
      st.setRange(2, 8, [0x45, 0x48, 0x4C, 0x4C, 0x20, 0x4F]);
      plc.slcFiles['ST9'] = st;
      final driver = await connect();
      final entries = await driver.readMany(
          ['B3:0/5', 'B3:0.6', 'T4:0.ACC', 'T4:0.DN', 'ST9:0', 'T4:0']);
      expect(entries[0].value!.value, isTrue);
      expect(entries[1].value!.value, isFalse);
      expect(entries[2].value!.value, 300);
      expect(entries[3].value!.value, isTrue);
      expect(entries[4].value!.value, 'HELLO');
      expect(entries[5].isOk, isFalse);
      expect('${entries[5].error}', contains('read a member'));
      // B3:0 served both bits with one read; T4:0 served both members
      // with one read; ST9:0 was the third request.
      expect(plc.fncs, hasLength(3));
    });

    test('invalid addresses fail without touching the wire', () async {
      final driver = await connect();
      final entries = await driver.readMany(['N7:0/16', 'S:0']);
      expect(entries[0].isOk, isFalse);
      expect('${entries[0].error}', contains('out of range 0-15'));
      expect(entries[1].isOk, isFalse); // S file absent in this fake
    });
  });

  group('SLC writes', () {
    test('word, float, member and atomic bit writes', () async {
      plc.slcFiles['N7'] = _words([0, 0, 0, 0]);
      plc.slcFiles['F8'] = Uint8List(8);
      plc.slcFiles['B3'] = _words([0x01]);
      plc.slcFiles['T4'] = Uint8List(6);
      final driver = await connect();

      await driver.write('N7:3', 42);
      expect(plc.slcFiles['N7']![6] | (plc.slcFiles['N7']![7] << 8), 42);

      await driver.write('F8:1', 1.5);
      expect(plc.slcFiles['F8']!.sublist(4, 8), [0x00, 0x00, 0xC0, 0x3F]);

      await driver.write('B3:0/3', true);
      expect(plc.slcFiles['B3']![0], 0x09); // masked: kept bit 0, set bit 3
      await driver.write('B3:0/0', false);
      expect(plc.slcFiles['B3']![0], 0x08);

      await driver.write('T4:0.PRE', 500);
      expect(plc.slcFiles['T4']![2] | (plc.slcFiles['T4']![3] << 8), 500);

      expect(plc.fncs.where((f) => f == 0xAB), hasLength(2));
      expect(plc.fncs.where((f) => f == 0xAA), hasLength(3));
    });

    test('read-only points are refused before the wire', () async {
      final driver = await connect();
      for (final (address, reason) in [
        ('I:1.0', 'read-only'),
        ('S:6', 'read-only'),
        ('ST9:0', 'not supported'),
        ('T4:0.DN', 'processor-owned'),
        ('T4:0', 'write a member'),
      ]) {
        await expectLater(
            driver.write(address, 1),
            throwsA(isA<PcccError>()
                .having((e) => e.message, 'message', contains(reason))));
      }
      expect(plc.fncs, isEmpty);
    });
  });

  group('SLC discovery', () {
    test('file directory becomes a browse tree', () async {
      plc.processorType = '1766-L32BXB';
      final layout = sys0LayoutFor('1766-L32BXB');
      plc.directoryLayout = layout;
      final file0 = Uint8List(233 + 4 * 10);
      void row(int index, int code, int sizeBytes) {
        final base = 233 + index * 10;
        file0[base] = code;
        file0[base + 1] = sizeBytes & 0xFF;
        file0[base + 2] = (sizeBytes >> 8) & 0xFF;
      }

      row(0, 0x84, 8); // S, 4 elements
      row(1, 0x85, 4); // B1, 2 elements
      row(2, 0x89, 6); // N2, 3 elements
      row(3, 0x86, 12); // T3, 2 elements
      plc.directoryData = file0;

      final driver = await connect();
      final tags = await driver.browse();
      expect(tags.map((t) => t.name), ['B1', 'N2', 'S', 'T3']);
      final n2 = tags.firstWhere((t) => t.name == 'N2');
      expect(n2.isStructure, isTrue);
      expect(n2.members.map((m) => m.name), ['N2:0', 'N2:1', 'N2:2']);
      expect(n2.members.first.members, hasLength(16)); // bit children
      final t3 = tags.firstWhere((t) => t.name == 'T3');
      expect(t3.members.first.members.map((m) => m.name),
          ['T3:0.PRE', 'T3:0.ACC', 'T3:0.EN', 'T3:0.TT', 'T3:0.DN']);
    });

    test('probe fallback finds the standard files', () async {
      plc.slcFiles['S'] = _words([0, 0]); // 2 elements
      plc.slcFiles['N7'] = _words([1, 2, 3]);
      plc.slcFiles['B3'] = _words([0]);
      final driver = await connect();
      final tags = await driver.browse();
      expect(tags.map((t) => t.name), ['B3', 'N7', 'S']);
      expect(tags.firstWhere((t) => t.name == 'N7').members, hasLength(3));
      expect(tags.firstWhere((t) => t.name == 'S').members, hasLength(2));
    });
  });

  group('PLC-5', () {
    test('grouped word reads, floats and members', () async {
      plc.plc5Files['N7'] = [for (var i = 0; i < 10; i++) i + 100];
      plc.plc5Files['F8'] = [0x0000, 0x3FC0, 0x0000, 0x4000]; // 1.5, 2.0
      plc.plc5Files['T4'] = [300];
      final driver = await connect(family: AbLegacyFamily.plc5);
      final entries = await driver.readMany([
        for (var i = 0; i < 10; i++) 'N7:$i',
        'F8:0',
        'F8:1',
        'T4:0.ACC',
        'N7:0/2',
      ]);
      expect(plc.fncs.where((f) => f == 0x01), hasLength(4));
      expect(entries[0].value!.value, 100);
      expect(entries[9].value!.value, 109);
      expect(entries[10].value!.value, 1.5);
      expect(entries[11].value!.value, 2.0);
      expect(entries[12].value!.value, 300);
      expect(entries[13].value!.value, isTrue); // 100 = 0b1100100, bit 2
    });

    test('word write and read-modify-write bit write', () async {
      plc.plc5Files['N7'] = [0, 0];
      plc.plc5Files['B3'] = [0x01];
      final driver = await connect(family: AbLegacyFamily.plc5);
      await driver.write('N7:1', -2);
      expect(plc.plc5Files['N7']![1], 0xFFFE);
      await driver.write('B3:0/3', true);
      expect(plc.plc5Files['B3']![0], 0x09);
      await driver.write('B3:0/0', 0);
      expect(plc.plc5Files['B3']![0], 0x08);
    });

    test('ST is refused and browse is empty', () async {
      final driver = await connect(family: AbLegacyFamily.plc5);
      final entries = await driver.readMany(['ST9:0']);
      expect('${entries[0].error}', contains('ST files'));
      expect(await driver.browse(), isEmpty);
    });
  });

  test('single read returns the value or throws the entry error', () async {
    plc.slcFiles['N7'] = _words([7]);
    final driver = await connect();
    expect((await driver.read('N7:0')).value, 7);
    await expectLater(driver.read('N7:9'), throwsA(isA<PcccError>()));
  });
}
