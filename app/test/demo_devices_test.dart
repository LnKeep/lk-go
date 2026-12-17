import 'package:eip_client/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/driver/sim_devices.dart';
import 'package:plc_dashboard/screens/drive_screen.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/state/device_params_store.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// The demo equipment's simulated devices: two drive cards (one healthy
/// 753, one 525 tripped on a real catalog fault) and a generic device
/// card with pre-seeded parameters.
void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test('demo profile carries the three simulated devices', () async {
    final state = AppState();
    await state.load();
    final demo = state.profiles.firstWhere((p) => p.isDemo);
    expect(demo.devices, hasLength(3));
    expect(demo.devices.where((d) => d.kind == 'drive'), hasLength(2));
    expect(demo.devices.map((d) => d.host), contains(simFaultedDriveHost));
    for (final device in demo.devices) {
      expect(isSimDeviceHost(device.host), isTrue);
    }
    // The demo scale opens with two mapped parameters.
    final params = await DeviceParamsStore().load('demo-scale');
    expect(params.map((p) => p.name), ['Net weight', 'Filling valve']);
  });

  test(
    'faulted demo 525 decodes OverVoltage through the real profile',
    () async {
      final monitor = SimDriveMonitor(
        simFaultedDriveHost,
        profile: const PowerFlex520Profile(),
      );
      await monitor.connect();
      final reading = await monitor.read();
      expect(reading.faulted, isTrue);
      expect(reading.faultCode, 5);
      expect(reading.faultText, contains('OverVoltage'));
      expect(reading.faultCause, isNotEmpty);
      expect(reading.faultAction, isNotEmpty);
      expect(reading.heroValue, '0.00');
    },
  );

  test('healthy demo 753 runs and remembers a fault as information', () async {
    final monitor = SimDriveMonitor(
      'sim:pf753',
      profile: const PowerFlex750Profile(),
    );
    await monitor.connect();
    final reading = await monitor.read();
    expect(double.parse(reading.heroValue), closeTo(45.0, 1.5));
    // P951 memory: a code with text, but not an active alarm.
    expect(reading.faultCode, 64);
    expect(reading.faulted, isFalse);
    expect(reading.faultText, contains('Drive OverLoad'));
    final again = await monitor.read();
    expect(again.heroValue, isNot(reading.heroValue));
  });

  test('sim device card answers mapped parameters', () async {
    final monitor = SimCipDeviceMonitor('sim:scale');
    await monitor.connect();
    final weight = await monitor.readParam(
      const CipParamSpec(
        name: 'Net weight',
        classCode: 0x0F,
        instance: 1,
        attribute: 1,
        type: 'REAL',
      ),
    );
    expect(weight, isA<double>());
    expect(weight as double, closeTo(12.4, 0.5));
    final custom = await monitor.readParam(
      const CipParamSpec(
        name: 'Custom',
        classCode: 0x93,
        instance: 9,
        attribute: 3,
      ),
    );
    expect(custom, isA<int>());
  });

  testWidgets('drive screen renders the demo fault with cause and action', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: const DriveScreen(
          address: simFaultedDriveHost,
          productName: 'PowerFlex 525',
        ),
      ),
    );
    // Simulated connect takes 100 ms, then the first poll fills the card.
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    expect(find.textContaining('OverVoltage'), findsWidgets);
    expect(find.textContaining('dynamic brake'), findsOneWidget);
    // Tear down to cancel the 1 s poll timer.
    await tester.pumpWidget(const SizedBox());
  });
}
