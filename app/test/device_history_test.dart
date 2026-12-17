import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/driver/sim_devices.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/state/device_history.dart';
import 'package:plc_dashboard/state/history_store.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// While a machine is open, its attached devices are recorded into the
/// machine history: drive fault transitions and display values, plus
/// the generic device card's mapped parameters.
void main() {
  late Directory temp;
  late HistoryStore store;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    temp = Directory.systemTemp.createTempSync('device_history_test');
    store = HistoryStore(rootPathProvider: () async => temp.path);
  });

  tearDown(() {
    temp.deleteSync(recursive: true);
  });

  test('demo drives and scale land in the machine history', () async {
    final state = AppState(historyStore: store);
    await state.load();
    final demo = state.profiles.firstWhere((p) => p.isDemo);
    await state.connect(demo);
    // Pollers fire immediately; sim connect takes ~100 ms per device.
    await Future<void>.delayed(const Duration(milliseconds: 800));
    await state.flushHistory();

    final faulted = demo.devices.firstWhere(
      (d) => d.host == simFaultedDriveHost,
    );
    final faultedLog = await store.readAll(
      demo.id,
      DeviceHistoryService.logId(faulted),
    );
    expect(faultedLog['Fault'], isNotEmpty);
    expect('${faultedLog['Fault']!.last.value}', contains('OverVoltage'));

    final running = demo.devices.firstWhere((d) => d.host == 'sim:pf753');
    final runningLog = await store.readAll(
      demo.id,
      DeviceHistoryService.logId(running),
    );
    expect(runningLog['Fault']!.last.value, 'OK');
    // The 753's hero value (Output Hz) is recorded as a number.
    expect(runningLog['Output Hz'], isNotEmpty);
    expect(runningLog['Output Hz']!.last.value, isA<num>());

    // The demo scale's pre-seeded parameters are recorded too.
    final scale = demo.devices.firstWhere((d) => d.host == 'sim:scale');
    final scaleLog = await store.readAll(
      demo.id,
      DeviceHistoryService.logId(scale),
    );
    expect(scaleLog['Net weight'], isNotEmpty);

    await state.disconnect();

    // Recording stops with the machine: no poller survives disconnect.
    final after = await store.readAll(
      demo.id,
      DeviceHistoryService.logId(faulted),
    );
    final count = after['Fault']!.length;
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final later = await store.readAll(
      demo.id,
      DeviceHistoryService.logId(faulted),
    );
    expect(later['Fault']!.length, count);
  });
}
