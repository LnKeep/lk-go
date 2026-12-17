import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/main.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// The "+" sheet lets the first member of a new equipment be a PLC (as
/// before), an AC drive, or a generic device card.
void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  Future<void> openAddSheet(WidgetTester tester, AppState state) async {
    await tester.pumpWidget(PlcDashboardApp(state: state));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
  }

  testWidgets('defaults to a PLC first member', (tester) async {
    final state = AppState();
    await state.load();
    await openAddSheet(tester, state);

    expect(find.text('DEVICE TYPE'), findsOneWidget);
    expect(find.text('PLC name'), findsOneWidget);
    expect(find.text('Device name'), findsNothing);
  });

  testWidgets('AC drive type creates device-only equipment with the family', (
    tester,
  ) async {
    final state = AppState();
    await state.load();
    await openAddSheet(tester, state);

    await tester.tap(find.text('AC drive'));
    await tester.pumpAndSettle();
    expect(find.text('PLC name'), findsNothing);
    expect(find.text('Device name'), findsOneWidget);

    // Sheet fields in order: equipment name, device name, IP address.
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'Extruder');
    await tester.enterText(fields.at(1), 'Main drive');
    await tester.enterText(fields.at(2), '10.0.0.7');
    await tester.tap(find.text('PF 750'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final profile = state.profiles.firstWhere((p) => p.name == 'Extruder');
    expect(profile.plcs, isEmpty);
    final device = profile.devices.single;
    expect(device.kind, 'drive');
    expect(device.driveFamily, 'pf75x');
    expect(device.name, 'Main drive');
    expect(device.host, '10.0.0.7');
  });

  testWidgets('device card type creates a generic device member', (
    tester,
  ) async {
    final state = AppState();
    await state.load();
    await openAddSheet(tester, state);

    await tester.tap(find.text('Device card'));
    await tester.pumpAndSettle();
    // No drive family chips for a generic device.
    expect(find.text('PF 750'), findsNothing);

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'Scale');
    await tester.enterText(fields.at(1), 'Load cell');
    await tester.enterText(fields.at(2), '10.0.0.8');
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final profile = state.profiles.firstWhere((p) => p.name == 'Scale');
    expect(profile.plcs, isEmpty);
    final device = profile.devices.single;
    expect(device.kind, 'cip');
    expect(device.driveFamily, isNull);
  });

  testWidgets('a bad IP blocks saving a device member', (tester) async {
    final state = AppState();
    await state.load();
    await openAddSheet(tester, state);

    await tester.tap(find.text('AC drive'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'Extruder');
    await tester.enterText(fields.at(1), 'Main drive');
    await tester.enterText(fields.at(2), 'not-an-ip');
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(
      find.text('Enter an IPv4 address like 192.168.1.10'),
      findsOneWidget,
    );
    expect(state.profiles.where((p) => p.name == 'Extruder'), isEmpty);
  });
}
