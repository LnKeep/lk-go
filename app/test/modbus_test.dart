import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modbus_client/testing.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/screens/main_shell.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// Stage 1: Modbus TCP behind the PlcDriver seam — model additivity,
/// write gating by address area, and the app talking to an in-process
/// fake Modbus device end to end.
void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test('PlcConnection modbus fields and address book round-trip', () {
    final plc = PlcConnection(
      id: 'm1',
      name: 'VFD',
      host: '10.0.0.9',
      protocol: 'modbus',
      port: 1502,
      unitId: 3,
      swapWords: true,
      addressBook: [
        NamedAddress(name: 'Line speed', address: 'hr100:f32', scale: 0.1),
      ],
    );
    final restored = PlcConnection.fromJson(plc.toJson());
    expect(restored.isModbus, isTrue);
    expect(restored.port, 1502);
    expect(restored.unitId, 3);
    expect(restored.swapWords, isTrue);
    expect(restored.addressBook.single.name, 'Line speed');
    expect(restored.addressBook.single.address, 'hr100:f32');
    expect(restored.addressBook.single.scale, 0.1);

    // Version-1-shaped JSON stays EtherNet/IP with defaults…
    final legacy = PlcConnection.fromJson({
      'id': 'p1',
      'name': 'Main',
      'host': '1.2.3.4',
      'slot': 2,
    });
    expect(legacy.isModbus, isFalse);
    expect(legacy.unitId, 1);
    expect(legacy.addressBook, isEmpty);
    // …and an EIP connection writes none of the new keys (additive).
    expect(legacy.toJson().keys.toList(), ['id', 'name', 'host', 'slot']);
  });

  test('canWriteTag follows the Modbus address area', () async {
    final state = AppState();
    await state.load();
    state.active = EquipmentProfile(
      id: 'e',
      name: 'Mixer',
      plcs: [
        PlcConnection(id: 'm1', name: 'VFD', host: 'x', protocol: 'modbus'),
      ],
    );
    expect(state.canWriteTag('co3', plcId: 'm1'), isTrue);
    expect(state.canWriteTag('hr7', plcId: 'm1'), isTrue);
    expect(state.canWriteTag('hr7.3', plcId: 'm1'), isTrue);
    expect(state.canWriteTag('di3', plcId: 'm1'), isFalse); // read-only
    expect(state.canWriteTag('ir3', plcId: 'm1'), isFalse); // read-only
    expect(state.canWriteTag('garbage', plcId: 'm1'), isFalse);
  });

  test('parseWriteValue takes unsigned register types', () {
    final state = AppState();
    expect(state.parseWriteValue('42', 'UINT'), 42);
    expect(state.parseWriteValue('62.5', 'UINT', scale: 0.1), 625);
    expect(state.parseWriteValue('7', 'UDINT'), 7);
  });

  test(
    'modbus equipment connects, polls the register map and writes',
    () async {
      final server = FakeModbusServer(
        holding: {for (var i = 0; i < 20; i++) i: 0}..[10] = 620,
        coils: {5: false},
      );
      await server.start();

      final state = AppState();
      await state.load();
      final profile = await state.addEquipment(
        'Mixer',
        'VFD',
        '127.0.0.1',
        0,
        protocol: 'modbus',
        port: server.port,
      );
      final plcId = profile.plcs.single.id;
      expect(await state.connect(profile), isTrue);
      // Nothing to browse on Modbus — the register map takes over.
      expect(state.tagsByPlc[plcId], isEmpty);

      await state.saveNamedAddress(
        plcId,
        NamedAddress(name: 'Speed', address: 'hr10', scale: 0.1),
      );
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(state.latest[AppState.valueKey(plcId, 'hr10')]?.value, 620);

      await state.writeTag(plcId, 'co5', true);
      expect(server.coils[5], isTrue);

      // The word-order toggle reaches the live driver without reconnect.
      await state.setWordSwap(plcId, true);
      expect(profile.plcs.single.swapWords, isTrue);

      await state.disconnect();
      await server.stop();
    },
  );

  testWidgets('Tags screen shows the Modbus register map', (tester) async {
    late FakeModbusServer server;
    late AppState state;
    await tester.runAsync(() async {
      server = FakeModbusServer(holding: {10: 620});
      await server.start();
      state = AppState();
      await state.load();
      final profile = await state.addEquipment(
        'Mixer',
        'VFD',
        '127.0.0.1',
        0,
        protocol: 'modbus',
        port: server.port,
      );
      profile.plcs.single.addressBook.add(
        NamedAddress(name: 'Line speed', address: 'hr10', scale: 0.1),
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
    await tester.tap(find.text('VFD'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // The manual address entry replaces the tag browser.
    expect(find.text('Add address'), findsOneWidget);
    expect(find.text('Line speed'), findsOneWidget);
    expect(find.textContaining('hr10'), findsOneWidget);
    // 620 in the register, ÷10 display — shown like the machine screen.
    expect(find.text('62.0'), findsOneWidget);

    await tester.runAsync(() async {
      await state.disconnect();
      await server.stop();
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  });
}
