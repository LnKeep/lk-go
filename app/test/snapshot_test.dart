import 'dart:io';

import 'package:eip_client/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/state/history_store.dart';
import 'package:plc_dashboard/state/snapshot.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// Answers any address with a fixed INT — a stand-in for a register
/// protocol driver (the simulator only knows its Logix tag names).
class _AddressDriver extends PlcDriver {
  bool _connected = false;

  @override
  Future<void> connect() async => _connected = true;

  @override
  Future<void> disconnect() async => _connected = false;

  @override
  bool get isConnected => _connected;

  @override
  Future<PlcValue> read(String address) async =>
      PlcValue(address: address, typeName: 'INT', value: 7, raw: const []);

  @override
  Future<void> write(String address, Object value) async {}

  @override
  Future<List<TagInfo>> browse() async => const [];
}

/// The one-time parameter snapshot: address selection from a browse
/// tree, and the AppState flow — taken at first connect, never twice,
/// re-takeable manually, skipped for the demo.
void main() {
  group('snapshotAddresses', () {
    test('scalars, strings and array elements are included', () {
      final result = snapshotAddresses([
        TagInfo(
          name: 'Count',
          typeName: 'DINT',
          members: TagInfo.bitChildren('Count', 'DINT'),
        ),
        const TagInfo(name: 'Code', typeName: 'STRING'),
        const TagInfo(
          name: 'Words',
          typeName: 'INT',
          dimensions: 1,
          members: [
            TagInfo(name: 'Words[0]', typeName: 'INT'),
            TagInfo(name: 'Words[1]', typeName: 'INT'),
          ],
        ),
      ]);
      expect(result.addresses, ['Count', 'Code', 'Words[0]', 'Words[1]']);
      expect(result.truncated, isFalse);
    });

    test('struct members go one level; nested structures are skipped', () {
      final result = snapshotAddresses([
        const TagInfo(
          name: 'Mix_Timer',
          typeName: 'TIMER',
          isStructure: true,
          members: [
            TagInfo(name: 'Mix_Timer.PRE', typeName: 'DINT'),
            TagInfo(name: 'Mix_Timer.ACC', typeName: 'DINT'),
            TagInfo(
              name: 'Mix_Timer.Deep',
              typeName: 'STRUCT:0x1',
              isStructure: true,
            ),
            TagInfo(name: 'Mix_Timer.Bits', typeName: 'BOOL', dimensions: 1),
          ],
        ),
        const TagInfo(
          name: 'Recipes',
          typeName: 'RECIPE',
          dimensions: 1,
          isStructure: true,
          members: [
            TagInfo(name: 'Recipes[0]', typeName: 'RECIPE', isStructure: true),
          ],
        ),
      ]);
      expect(result.addresses, ['Mix_Timer.PRE', 'Mix_Timer.ACC']);
    });

    test('the cap truncates and says so', () {
      final result = snapshotAddresses([
        for (var i = 0; i < 10; i++) TagInfo(name: 'T$i', typeName: 'BOOL'),
      ], cap: 4);
      expect(result.addresses, hasLength(4));
      expect(result.truncated, isTrue);
    });
  });

  group('AppState snapshot flow', () {
    late Directory temp;
    late HistoryStore store;

    setUp(() {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      temp = Directory.systemTemp.createTempSync('snapshot_test');
      store = HistoryStore(rootPathProvider: () async => temp.path);
    });

    tearDown(() {
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    });

    EquipmentProfile eipProfile() => EquipmentProfile(
      id: 'mill',
      name: 'Mill',
      plcs: [PlcConnection(id: 'p1', name: 'Main', host: '10.0.0.9')],
    );

    Future<AppState> connectedState() async {
      final state = AppState(historyStore: store);
      await state.load();
      state.profiles.add(eipProfile());
      state.debugDriverFactory = (profile, plc) =>
          SimulatorDriver(variant: SimulatorVariant.line);
      expect(await state.connect(state.profiles.last), isTrue);
      return state;
    }

    Future<void> waitForSnapshot({bool expectIt = true}) async {
      final start = DateTime.now();
      while (!await store.snapshotExists('mill', 'p1')) {
        if (DateTime.now().difference(start) > const Duration(seconds: 8)) {
          if (expectIt) fail('snapshot never appeared');
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }

    test('first connect writes the snapshot once', () async {
      final state = await connectedState();
      await waitForSnapshot();

      final doc = await store.readSnapshot('mill', 'p1');
      expect(doc!.plcName, 'Main');
      expect(doc.protocol, 'eip');
      expect(doc.truncated, isFalse);
      expect(doc.entries, isNotEmpty);
      expect(doc.entries.map((e) => e.tag), contains('Line_Speed'));
      // No structures sneak in as values.
      for (final entry in doc.entries) {
        expect(entry.value, anyOf(isA<bool>(), isA<num>(), isA<String>()));
      }
      await state.disconnect();

      // Reconnect: the file is the marker — it is not rewritten.
      final saved = doc.savedAt;
      final again = AppState(historyStore: store);
      await again.load();
      again.profiles.add(eipProfile());
      again.debugDriverFactory = (profile, plc) =>
          SimulatorDriver(variant: SimulatorVariant.line);
      expect(await again.connect(again.profiles.last), isTrue);
      await Future<void>.delayed(const Duration(seconds: 2));
      final after = await store.readSnapshot('mill', 'p1');
      expect(after!.savedAt, saved);
      await again.disconnect();
    });

    test('retakeSnapshot overwrites', () async {
      final state = await connectedState();
      await waitForSnapshot();
      final first = (await store.readSnapshot('mill', 'p1'))!.savedAt;

      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await state.retakeSnapshot('p1'), isTrue);
      final second = (await store.readSnapshot('mill', 'p1'))!.savedAt;
      expect(second.isAfter(first), isTrue);
      await state.disconnect();
    });

    test('the demo line gets no automatic snapshot', () async {
      final state = AppState(historyStore: store);
      await state.load();
      final demo = state.profiles.firstWhere((p) => p.isDemo);
      expect(await state.connect(demo), isTrue);
      await Future<void>.delayed(const Duration(seconds: 2));
      for (final plc in demo.plcs) {
        expect(await store.snapshotExists(demo.id, plc.id), isFalse);
      }
      // But a manual re-take works — the App Review path.
      expect(await state.retakeSnapshot(demo.plcs.first.id), isTrue);
      expect(await store.snapshotExists(demo.id, demo.plcs.first.id), isTrue);
      await state.disconnect();
    });

    test('an address-based PLC snapshots its address book', () async {
      final state = AppState(historyStore: store);
      await state.load();
      final profile = EquipmentProfile(
        id: 'pump',
        name: 'Pump',
        plcs: [
          PlcConnection(
            id: 'm1',
            name: 'Modbus',
            host: '10.0.0.7',
            protocol: 'modbus',
            addressBook: [
              NamedAddress(address: 'hr0', name: 'Setpoint'),
              NamedAddress(address: 'co0', name: 'Run'),
            ],
          ),
        ],
      );
      state.profiles.add(profile);
      state.debugDriverFactory = (profile, plc) => _AddressDriver();
      expect(await state.connect(profile), isTrue);

      final start = DateTime.now();
      while (!await store.snapshotExists('pump', 'm1')) {
        if (DateTime.now().difference(start) > const Duration(seconds: 8)) {
          fail('snapshot never appeared');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final doc = await store.readSnapshot('pump', 'm1');
      expect(doc!.protocol, 'modbus');
      await state.disconnect();
    });
  });
}
