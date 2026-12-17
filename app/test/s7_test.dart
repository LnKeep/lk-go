import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/screens/main_shell.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:s7_client/testing.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// Stage 3 app integration: S7 behind the PlcDriver seam — additive
/// model, write gating by area, and the app talking to an in-process
/// fake CPU end to end.
void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test('PlcConnection carries S7 rack/slot additively', () {
    final plc = PlcConnection(
      id: 's1',
      name: 'Filler',
      host: '10.0.0.7',
      protocol: 's7',
      slot: 1,
      rack: 0,
      addressBook: [NamedAddress(name: 'Speed', address: 'DB1.DBD4:f32')],
    );
    final restored = PlcConnection.fromJson(plc.toJson());
    expect(restored.isS7, isTrue);
    expect(restored.isAddressBased, isTrue);
    expect(restored.slot, 1);
    expect(restored.addressBook.single.address, 'DB1.DBD4:f32');
    // rack 0 is the default and is not written.
    expect(plc.toJson().containsKey('rack'), isFalse);
  });

  test('canWriteTag follows S7 area writability', () async {
    final state = AppState();
    await state.load();
    state.active = EquipmentProfile(
      id: 'e',
      name: 'Line',
      plcs: [PlcConnection(id: 's1', name: 'CPU', host: 'x', protocol: 's7')],
    );
    expect(state.canWriteTag('M0.0', plcId: 's1'), isTrue);
    expect(state.canWriteTag('DB1.DBW2', plcId: 's1'), isTrue);
    expect(state.canWriteTag('Q0.1', plcId: 's1'), isTrue);
    expect(state.canWriteTag('I0.1', plcId: 's1'), isFalse); // read-only
    expect(state.canWriteTag('IW4', plcId: 's1'), isFalse);
    expect(state.canWriteTag('nonsense', plcId: 's1'), isFalse);
  });

  test('S7 equipment connects, polls the address book and writes', () async {
    final server = FakeS7Server(dataBlocks: {1: Uint8List(16)});
    ByteData.sublistView(server.dataBlocks[1]!).setFloat32(4, 12.5);
    await server.start();

    final state = AppState();
    await state.load();
    final profile = await state.addEquipment(
      'Line',
      'CPU',
      '127.0.0.1',
      1,
      protocol: 's7',
      port: server.port,
    );
    final plcId = profile.plcs.single.id;
    expect(await state.connect(profile), isTrue);
    expect(state.tagsByPlc[plcId], isEmpty); // nothing to browse

    await state.saveNamedAddress(
      plcId,
      NamedAddress(name: 'Speed', address: 'DB1.DBD4:f32'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    final value = state.latest[AppState.valueKey(plcId, 'DB1.DBD4:f32')]?.value;
    expect(value, isA<double>());
    expect(value as double, closeTo(12.5, 0.001));

    await state.writeTag(plcId, 'M0.0', true);
    expect(server.merker[0] & 1, 1);

    await state.disconnect();
    await server.stop();
  });

  testWidgets('Tags screen shows the S7 address book', (tester) async {
    late FakeS7Server server;
    late AppState state;
    await tester.runAsync(() async {
      server = FakeS7Server(dataBlocks: {1: Uint8List(16)});
      ByteData.sublistView(server.dataBlocks[1]!).setInt16(2, 1234);
      await server.start();
      state = AppState();
      await state.load();
      final profile = await state.addEquipment(
        'Line',
        'CPU',
        '127.0.0.1',
        1,
        protocol: 's7',
        port: server.port,
      );
      profile.plcs.single.addressBook.add(
        NamedAddress(name: 'Batch count', address: 'DB1.DBW2'),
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
    await tester.tap(find.text('CPU'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Add address'), findsOneWidget);
    expect(find.text('Batch count'), findsOneWidget);
    expect(find.textContaining('DB1.DBW2'), findsOneWidget);
    expect(find.text('1234'), findsOneWidget);

    await tester.runAsync(() async {
      await state.disconnect();
      await server.stop();
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  });
}
