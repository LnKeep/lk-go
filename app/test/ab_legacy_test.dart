import 'dart:typed_data';

import 'package:eip_client/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/screens/main_shell.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

Uint8List _words(List<int> words) => Uint8List.fromList([
  for (final w in words) ...[w & 0xFF, (w >> 8) & 0xFF],
]);

/// Legacy Allen-Bradley behind the PlcDriver seam — model additivity,
/// write gating by data-file address, and the app browsing and polling
/// an in-process fake SLC end to end.
void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test('PlcConnection ab_slc/ab_plc5 fields round-trip additively', () {
    final slc = PlcConnection(
      id: 's1',
      name: 'Palletizer',
      host: '10.0.0.12',
      protocol: 'ab_slc',
    );
    final restored = PlcConnection.fromJson(slc.toJson());
    expect(restored.isAbSlc, isTrue);
    expect(restored.isAbLegacy, isTrue);
    // The SLC browses its file directory — no address book screen.
    expect(restored.isAddressBased, isFalse);

    final plc5 = PlcConnection.fromJson(
      PlcConnection(
        id: 'p5',
        name: 'Old line',
        host: 'x',
        protocol: 'ab_plc5',
      ).toJson(),
    );
    expect(plc5.isAbPlc5, isTrue);
    // The PLC-5 cannot be browsed — points come from the address book.
    expect(plc5.isAddressBased, isTrue);

    // Version-1-shaped JSON stays EtherNet/IP.
    final legacy = PlcConnection.fromJson({
      'id': 'p1',
      'name': 'Main',
      'host': '1.2.3.4',
      'slot': 0,
    });
    expect(legacy.isAbLegacy, isFalse);
  });

  test('canWriteTag follows the SLC data-file address', () async {
    final state = AppState();
    await state.load();
    state.active = EquipmentProfile(
      id: 'e',
      name: 'Palletizer',
      plcs: [
        PlcConnection(id: 's1', name: 'SLC', host: 'x', protocol: 'ab_slc'),
      ],
    );
    expect(state.canWriteTag('N7:0', plcId: 's1'), isTrue);
    expect(state.canWriteTag('B3:0/5', plcId: 's1'), isTrue);
    expect(state.canWriteTag('T4:0.PRE', plcId: 's1'), isTrue);
    expect(state.canWriteTag('O:0.0/2', plcId: 's1'), isTrue);
    expect(state.canWriteTag('I:1.0', plcId: 's1'), isFalse); // input image
    expect(state.canWriteTag('S:6', plcId: 's1'), isFalse); // status file
    expect(state.canWriteTag('T4:0.DN', plcId: 's1'), isFalse); // runtime bit
    expect(state.canWriteTag('ST9:0', plcId: 's1'), isFalse); // strings
    expect(state.canWriteTag('garbage', plcId: 's1'), isFalse);
  });

  test('SLC equipment connects, discovers files, polls and writes', () async {
    final server = FakePcccServer()
      ..processorType = '1747-L552'
      ..directoryLayout = sys0LayoutFor('1747-L552')
      ..slcFiles['S'] = _words([0, 0])
      ..slcFiles['B3'] = _words([0x01])
      ..slcFiles['N7'] = _words([for (var i = 0; i < 5; i++) i * 100]);
    // File 0 (SLC 5/05 layout: rows of 10 bytes from offset 79), laid
    // out like a real default project: O0 I1 S2 B3 T4 C5 [reserved] N7.
    final file0 = Uint8List(79 + 8 * 10);
    void row(int index, int code, int sizeBytes) {
      file0[79 + index * 10] = code;
      file0[79 + index * 10 + 1] = sizeBytes & 0xFF;
      file0[79 + index * 10 + 2] = (sizeBytes >> 8) & 0xFF;
    }

    row(0, 0x82, 2); // O0
    row(1, 0x83, 2); // I1
    row(2, 0x84, 4); // S, 2 elements
    row(3, 0x85, 2); // B3, 1 element
    row(4, 0x86, 0); // T4, empty
    row(5, 0x87, 0); // C5, empty
    row(6, 0x81, 0); // reserved slot -> file number advances
    row(7, 0x89, 10); // N7, 5 elements
    server.directoryData = file0;
    await server.start();

    final state = AppState();
    await state.load();
    final profile = await state.addEquipment(
      'Palletizer',
      'SLC 5/05',
      '127.0.0.1',
      0,
      protocol: 'ab_slc',
      port: server.port,
    );
    final plcId = profile.plcs.single.id;
    expect(await state.connect(profile), isTrue);

    // The data files came from the processor's own directory.
    final tags = state.tagsByPlc[plcId] ?? const [];
    expect(tags.map((t) => t.name), containsAll(['B3', 'N7', 'S']));
    final n7 = tags.firstWhere((t) => t.name == 'N7');
    expect(n7.members, hasLength(5));

    state.watchTags(plcId, ['N7:3']);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(state.latest[AppState.valueKey(plcId, 'N7:3')]?.value, 300);

    // An atomic masked bit write reaches the data table.
    await state.writeTag(plcId, 'B3:0/3', true);
    expect(server.slcFiles['B3']![0], 0x09);

    await state.disconnect();
    await server.stop();
  });

  testWidgets('Tags screen shows the discovered SLC file tree', (tester) async {
    late FakePcccServer server;
    late AppState state;
    await tester.runAsync(() async {
      server = FakePcccServer()
        ..slcFiles['S'] = _words([0, 0])
        ..slcFiles['N7'] = _words([1, 2, 3])
        ..slcFiles['B3'] = _words([0]);
      // No directory configured — the probe fallback finds the files.
      await server.start();
      state = AppState();
      await state.load();
      final profile = await state.addEquipment(
        'Palletizer',
        'SLC 5/05',
        '127.0.0.1',
        0,
        protocol: 'ab_slc',
        port: server.port,
      );
      await state.connect(profile);
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(theme: buildAppTheme(), home: const MainShell()),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Machine'));
    await tester.pump();
    await tester.tap(find.text('SLC 5/05'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // The browse tree replaced the empty state: files as sections.
    expect(find.text('N7'), findsOneWidget);
    expect(find.text('B3'), findsOneWidget);
    expect(find.text('S'), findsOneWidget);
    expect(find.textContaining('INT file'), findsWidgets);

    await tester.runAsync(() async {
      await state.disconnect();
      await server.stop();
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  });
}
