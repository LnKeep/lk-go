import 'dart:convert';

import 'package:eip_client/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/state/tag_cache.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// A controller that answers everything and remembers what was written
/// to it, so a test can tell which PLC a widget's write reached.
class _RecordingDriver extends PlcDriver {
  final List<String> writes = [];
  bool _connected = false;

  @override
  Future<void> connect() async => _connected = true;

  @override
  Future<void> disconnect() async => _connected = false;

  @override
  bool get isConnected => _connected;

  @override
  Future<PlcValue> read(String address) async => PlcValue(
    address: address,
    typeName: 'BOOL',
    value: false,
    raw: const [0],
  );

  @override
  Future<void> write(String address, Object value) async =>
      writes.add('$address=$value');

  @override
  Future<List<TagInfo>> browse() async => const [];
}

/// A [TagCacheStore] that notes which PLC caches AppState throws away.
class _WatchedTagCache extends TagCacheStore {
  final List<String> deleted = [];

  @override
  Future<void> delete(String profileId, String plcId) {
    deleted.add('$profileId/$plcId');
    return super.delete(profileId, plcId);
  }
}

/// Ids of equipment, PLCs and attached devices are stamped from the
/// millisecond clock. Two of them asked for in one millisecond must
/// still differ — a widget finds its PLC by id — and profiles saved
/// before this rule keep the ids they have.
void main() {
  const profilesKey = 'profiles.v2';

  /// The millisecond every id of a frozen state is asked for in.
  const stamp = 1759500000000;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  /// A state whose id clock stands still.
  Future<AppState> frozenState({TagCacheStore? tagCache}) async {
    final state = AppState(tagCache: tagCache)
      ..debugIdClock = () => DateTime.fromMillisecondsSinceEpoch(stamp);
    await state.load();
    return state;
  }

  /// Hands every PLC a recording driver, kept by the PLC's host.
  Map<String, _RecordingDriver> recordDrivers(AppState state) {
    final drivers = <String, _RecordingDriver>{};
    state.debugDriverFactory = (profile, plc) {
      expect(drivers, isNot(contains(plc.host)), reason: 'one driver per PLC');
      return drivers[plc.host] = _RecordingDriver();
    };
    return drivers;
  }

  DashboardWidgetConfig button(String id, String plcId) =>
      DashboardWidgetConfig(
        id: id,
        tag: 'Start_PB',
        kind: WidgetKind.pulse,
        plcId: plcId,
      );

  /// What the store holds for the profile with [id], as saved JSON text.
  Future<String> savedProfile(String id) async {
    final raw = await SharedPreferencesAsync().getString(profilesKey);
    final entry = (jsonDecode(raw!) as List).singleWhere(
      (p) => (p as Map)['id'] == id,
    );
    return jsonEncode(entry);
  }

  group('new ids', () {
    test('addEquipment then addPlc twice in one millisecond', () async {
      final state = await frozenState();
      final profile = await state.addEquipment('Line', 'Main', '10.0.0.5', 0);
      await state.addPlc(profile, 'Filler', '10.0.0.6', 0);
      await state.addPlc(profile, 'Capper', '10.0.0.7', 0);

      // The first id is the clock's, as before; the rest are bumped.
      expect(profile.id, '$stamp');
      expect(
        [for (final plc in profile.plcs) plc.id],
        ['plc$stamp', 'plc${stamp + 1}', 'plc${stamp + 2}'],
      );
    });

    test('back-to-back calls on the real clock', () async {
      final state = AppState();
      await state.load();
      final profile = await state.addEquipment('Line', 'Main', '10.0.0.5', 0);
      for (var i = 0; i < 20; i++) {
        await state.addPlc(profile, 'PLC $i', '10.0.1.$i', 0);
      }
      final ids = {for (final plc in profile.plcs) plc.id};
      expect(ids, hasLength(21));
      expect(ids.every(RegExp(r'^plc\d+$').hasMatch), isTrue);
    });

    test('widgets resolve and write to the PLC they are bound to', () async {
      final state = await frozenState();
      final drivers = recordDrivers(state);
      final profile = await state.addEquipment('Line', 'Main', '10.0.0.5', 0);
      await state.addPlc(profile, 'Filler', '10.0.0.6', 0);
      final main = profile.plcs[0];
      final filler = profile.plcs[1];
      final onMain = button('a', main.id);
      final onFiller = button('b', filler.id);
      profile.widgets.add(onMain);
      profile.panel.add(onFiller);

      expect(profile.plcFor(onMain), same(main));
      expect(profile.plcFor(onFiller), same(filler));

      await state.openEquipment(profile);
      await state.writeWidget(onFiller, true);
      expect(drivers['10.0.0.6']!.writes, ['Start_PB=true']);
      expect(drivers['10.0.0.5']!.writes, isEmpty);

      await state.writeWidget(onMain, true);
      expect(drivers['10.0.0.5']!.writes, ['Start_PB=true']);
      expect(drivers['10.0.0.6']!.writes, hasLength(1));
      await state.disconnect();
    });

    test('equipment and device ids in one millisecond', () async {
      final state = await frozenState();
      final shell = await state.addEquipmentShell('Extruder');
      final second = await state.addEquipmentShell('Mixer');
      final line = await state.addEquipment('Line', 'Main', '10.0.0.5', 0);
      final imported = await state.importProfileFromText(
        profileToShareJson(line),
      );
      final assembled = await state.addAssembledProfile(
        EquipmentProfile(id: 'from-gateway', name: 'Gateway', plcs: const []),
      );
      expect(
        [shell.id, second.id, line.id, imported.id, assembled.id],
        [for (var i = 0; i < 5; i++) '${stamp + i}'],
      );
      // The first PLC still carries its equipment's number.
      expect(line.plcs.single.id, 'plc${line.id}');

      EquipmentDevice drive(String name) =>
          EquipmentDevice(id: '', name: name, host: '10.0.0.7', kind: 'drive');
      final infeed = await state.addDeviceToEquipment(shell, drive('Infeed'));
      final outfeed = await state.addDeviceToEquipment(shell, drive('Outfeed'));
      expect([infeed.id, outfeed.id], ['dev$stamp', 'dev${stamp + 1}']);

      // Removal goes by id: with one id on both it took both away.
      await state.removeDevice(shell, infeed);
      expect(shell.devices.single, same(outfeed));
    });
  });

  group('saved profiles', () {
    // The shape the app writes, with ids of the kind it has always made.
    Map<String, Object?> tile(String id, String plcId, String kind) => {
      'id': id,
      'tag': 'Start_PB',
      'kind': kind,
      'plcId': plcId,
      'label': 'Start',
      'unit': '',
      'min': 0.0,
      'max': 100.0,
      'bits': 0,
      'accent': 'blue',
    };
    final saved = <String, Object?>{
      'id': '$stamp',
      'name': 'Packaging line',
      'isDemo': false,
      'plcs': [
        {'id': 'plc$stamp', 'name': 'Main', 'host': '10.0.0.5', 'slot': 0},
        {
          'id': 'plc${stamp + 1}',
          'name': 'Meter',
          'host': '10.0.0.6',
          'slot': 0,
          'protocol': 'modbus',
          'unitId': 3,
        },
      ],
      'widgets': [tile('1759500000100', 'plc$stamp', 'led')],
      'panel': [tile('1759500000200', 'plc${stamp + 1}', 'pulse')],
      'devices': [
        {'id': 'dev1759500000300', 'name': 'Scale', 'host': '10.0.0.7'},
      ],
    };

    test('round-trip unchanged, and new ids keep clear of them', () async {
      expect(
        jsonEncode(EquipmentProfile.fromJson(saved).toJson()),
        jsonEncode(saved),
      );

      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.withData({
            profilesKey: jsonEncode([saved]),
          });
      // Loading saves the store again: what comes back is what went in.
      final state = await frozenState();
      expect(await savedProfile('$stamp'), jsonEncode(saved));

      // The clock stands on the first saved PLC's millisecond.
      final profile = state.profiles.singleWhere((p) => p.id == '$stamp');
      await state.addPlc(profile, 'Capper', '10.0.0.8', 0);
      expect(
        [for (final plc in profile.plcs) plc.id],
        ['plc$stamp', 'plc${stamp + 1}', 'plc${stamp + 2}'],
      );
      final other = await state.addEquipment('Line 2', 'Main', '10.0.0.9', 0);
      expect(other.id, '${stamp + 1}');
    });

    // One id on two PLCs — the app no longer makes such a profile, but a
    // store or a file may hold one.
    final twins = <String, Object?>{
      'id': 'twins',
      'name': 'Twins',
      'isDemo': false,
      'plcs': [
        {'id': 'plc1', 'name': 'First', 'host': '10.0.0.5', 'slot': 0},
        {'id': 'plc1', 'name': 'Second', 'host': '10.0.0.6', 'slot': 0},
      ],
      'widgets': [tile('w1', 'plc1', 'led')],
      'panel': [tile('b1', 'plc1', 'pulse')],
    };

    Future<(AppState, EquipmentProfile, _WatchedTagCache)> loadTwins() async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.withData({
            profilesKey: jsonEncode([twins]),
          });
      final cache = _WatchedTagCache();
      final state = await frozenState(tagCache: cache);
      final profile = state.profiles.singleWhere((p) => p.id == 'twins');
      return (state, profile, cache);
    }

    test('one id on two PLCs loads untouched; the first owns it', () async {
      final (state, profile, _) = await loadTwins();
      expect(await savedProfile('twins'), jsonEncode(twins));

      final first = profile.plcs[0];
      final second = profile.plcs[1];
      expect(profile.ownsId(first), isTrue);
      expect(profile.ownsId(second), isFalse);
      final start = profile.panel.single;
      expect(profile.plcFor(start), same(first));

      // Both ways of opening connect the first PLC only, so the write of
      // a widget bound to the shared id reaches the PLC it names.
      for (final open in [state.connect, state.openEquipment]) {
        final drivers = recordDrivers(state);
        await open(profile);
        expect(drivers.keys, ['10.0.0.5']);
        expect(state.plcById('plc1'), same(first));
        await state.writeWidget(start, true);
        expect(drivers['10.0.0.5']!.writes, ['Start_PB=true']);
        await state.disconnect();
      }

      // A PLC added now gets an id of its own.
      await state.addPlc(profile, 'Third', '10.0.0.7', 0);
      expect(profile.plcs.last.id, 'plc$stamp');
    });

    test('the second of two PLCs with one id owns nothing', () async {
      final (state, profile, cache) = await loadTwins();
      final second = profile.plcs[1];

      // Editing or removing it leaves the first PLC's widgets and cache.
      await state.updatePlcConnection(
        profile,
        second,
        name: 'Second',
        host: '10.0.0.6',
        slot: 0,
        protocol: 'modbus',
        port: 0,
        unitId: 1,
      );
      await state.removePlc(profile, second);
      expect(cache.deleted, isEmpty);
      expect(profile.plcs.single.name, 'First');
      expect(profile.widgets, hasLength(1));
      expect(profile.panel, hasLength(1));
    });

    test('removing the first of two PLCs with one id takes its widgets — '
        'they never pass to the second', () async {
      final (state, profile, cache) = await loadTwins();
      await state.removePlc(profile, profile.plcs[0]);
      expect(cache.deleted, ['twins/plc1']);
      expect(profile.plcs.single.name, 'Second');
      expect(profile.widgets, isEmpty);
      expect(profile.panel, isEmpty);
    });
  });
}
