import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// Editing a PLC's connection in place: the same machine reached over a
/// different network path (WiFi -> patch cable) keeps its id, so every
/// dashboard and panel widget stays bound — no re-scan, no rebuild.
void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test('changing the host keeps the PLC id and its widgets', () async {
    final state = AppState();
    await state.load();
    final profile = await state.addEquipment(
      'Packaging line',
      'Main PLC',
      '192.168.8.100',
      0,
    );
    final plc = profile.plcs.single;
    final plcId = plc.id;
    profile.widgets.add(
      DashboardWidgetConfig(
        id: 'w1',
        tag: 'Line_Speed',
        kind: WidgetKind.number,
        plcId: plcId,
      ),
    );

    await state.updatePlcConnection(
      profile,
      plc,
      name: 'Main PLC',
      host: '192.168.1.10',
      slot: 0,
      protocol: 'eip',
      port: 0,
      unitId: 1,
    );

    expect(plc.id, plcId);
    expect(plc.host, '192.168.1.10');
    expect(profile.widgets.single.plcId, plcId);

    // Survives a restart: the rewritten host is what gets persisted.
    final reloaded = AppState();
    await reloaded.load();
    final saved = reloaded.profiles.firstWhere((p) => p.id == profile.id);
    expect(saved.plcs.single.id, plcId);
    expect(saved.plcs.single.host, '192.168.1.10');
    expect(saved.widgets.single.plcId, plcId);
  });

  test('protocol and port edits are persisted the same way', () async {
    final state = AppState();
    await state.load();
    final profile = await state.addEquipment(
      'Utilities',
      'Meter',
      '10.0.0.20',
      0,
      protocol: 'modbus',
      unitId: 3,
    );
    final plc = profile.plcs.single;

    await state.updatePlcConnection(
      profile,
      plc,
      name: 'Meter',
      host: '10.0.0.20',
      slot: 0,
      protocol: 'modbus',
      port: 1502,
      unitId: 5,
    );

    final reloaded = AppState();
    await reloaded.load();
    final saved = reloaded.profiles.firstWhere((p) => p.id == profile.id);
    expect(saved.plcs.single.port, 1502);
    expect(saved.plcs.single.unitId, 5);
    expect(saved.plcs.single.protocol, 'modbus');
  });
}
