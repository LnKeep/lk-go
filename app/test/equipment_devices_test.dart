import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/model/scan_result.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/state/seen_devices.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// Attached devices (drives / generic CIP gear) as equipment members:
/// model additivity, the scan routing rule, and the seen-devices list
/// resetting when a new scan starts.
void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test('EquipmentDevice and device-only profiles round-trip additively', () {
    final profile = EquipmentProfile(
      id: 'e1',
      name: 'Extruder',
      plcs: const [],
      devices: [
        EquipmentDevice(
          id: 'd1',
          name: 'Main drive',
          host: '10.0.0.7',
          kind: 'drive',
          driveFamily: 'pf75x',
          productName: 'PowerFlex 753',
          category: 'AC drive',
          serial: '00c0ffee',
          revision: '11.3',
        ),
        EquipmentDevice(id: 'd2', name: 'Load cell', host: '10.0.0.8'),
      ],
    );
    final restored = EquipmentProfile.fromJson(profile.toJson());
    expect(restored.plcs, isEmpty);
    expect(restored.devices, hasLength(2));
    final drive = restored.devices.first;
    expect(drive.kind, 'drive');
    expect(drive.driveFamily, 'pf75x');
    expect(drive.productName, 'PowerFlex 753');
    final cell = restored.devices.last;
    expect(cell.kind, 'cip');
    // Defaults are omitted from the JSON.
    expect(cell.toJson().keys.toList(), ['id', 'name', 'host']);

    // Profiles from before devices existed read unchanged.
    final legacy = EquipmentProfile.fromJson({
      'id': 'p1',
      'name': 'Mixer',
      'plcs': [
        {'id': 'plc1', 'name': 'Main', 'host': '1.2.3.4', 'slot': 0},
      ],
    });
    expect(legacy.devices, isEmpty);
    expect(legacy.toJson().containsKey('devices'), isFalse);
  });

  test('scan member kind: PLCs stay PLCs, drives and gear become cards', () {
    ScanDevice device({
      bool driveMonitor = false,
      bool deviceView = false,
      int? deviceType,
    }) => ScanDevice(
      address: '10.0.0.9',
      title: 'X',
      findings: const [],
      driveMonitor: driveMonitor,
      deviceView: deviceView,
      deviceType: deviceType,
    );

    // A CompactLogix: EIP-identified, device type 0x0E — PLC connection.
    expect(
      AppState.scanMemberKind(device(deviceView: true, deviceType: 0x0E)),
      isNull,
    );
    // A PowerFlex with a monitor profile — drive card.
    expect(
      AppState.scanMemberKind(device(driveMonitor: true, deviceType: 0x02)),
      'drive',
    );
    // A Kinetix / overload relay / load cell — generic device card.
    expect(
      AppState.scanMemberKind(device(deviceView: true, deviceType: 0x25)),
      'cip',
    );
    // Modbus/S7-only gear (no EIP identity) — PLC form as before.
    expect(AppState.scanMemberKind(device()), isNull);
  });

  test('device CRUD on a profile persists through AppState', () async {
    final state = AppState();
    await state.load();
    final profile = await state.addEquipmentShell('Extruder');
    expect(profile.plcs, isEmpty);

    final device = await state.addDeviceToEquipment(
      profile,
      EquipmentDevice(
        id: '',
        name: 'Main drive',
        host: '10.0.0.7',
        kind: 'drive',
      ),
    );
    expect(device.id, isNotEmpty);
    expect(profile.devices.single.name, 'Main drive');

    device.kind = 'cip';
    device.driveFamily = null;
    await state.updateDevice(profile);
    await state.removeDevice(profile, device);
    expect(profile.devices, isEmpty);
  });

  test('a new scan resets the seen-devices list', () async {
    final store = SeenDeviceStore.instance;
    await store.clear();
    await store.note(
      SeenDevice(
        address: '10.0.0.5',
        title: 'PowerFlex 525',
        lastSeen: DateTime.now(),
        memberKind: 'drive',
      ),
    );
    expect(store.devices, hasLength(1));
    expect(store.devices.single.memberKind, 'drive');

    // Round-trips through JSON with the member kind intact.
    final json = store.devices.single.toJson();
    expect(SeenDevice.fromJson(json)!.memberKind, 'drive');

    await store.clear(); // what scanNetworkLive does on start
    expect(store.devices, isEmpty);
  });
}
