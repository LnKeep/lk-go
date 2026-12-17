// LK On as a data source in the UI: the sign-in sheet (Viewer role, the
// device's own error texts, one session under two keys), adding the
// source to equipment, the "Sign in" action when the token is missing,
// and the view-only write controls. The device is a fake HTTP server fed
// from test/fixtures/lkgo_source_examples.json (see
// test/gateway_driver_test.dart).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:eip_client/core.dart' show PlcValue;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/main.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/screens/connect_screen.dart';
import 'package:plc_dashboard/screens/devices_screen.dart';
import 'package:plc_dashboard/share/gateway_devices.dart';
import 'package:plc_dashboard/share/gateway_remote.dart';
import 'package:plc_dashboard/share/gateway_search.dart';
import 'package:plc_dashboard/share/gateway_sync.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/state/tag_cache.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:plc_dashboard/widgets/gateway_flows.dart';
import 'package:plc_dashboard/widgets/lkon_source.dart';
import 'package:plc_dashboard/widgets/tiles.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'support/fake_lkon_device.dart';
import 'support/lkon_device_routes.dart' show viewerSession;
import 'support/lkon_rig.dart';

const _addOnType = 'LineKeeper device (LK On)';

// No wait in this file is a guess at how long something takes: each one
// returns as soon as what it waits for is there (a widget, a field of the
// app state, a request that reached the fake device) and fails with a
// readable message at the rig's deadline. See test/support/lkon_rig.dart.

/// The device of the running test (started by the test itself).
FakeLkOnDevice? started;
FakeLkOnDevice get dev => started!;

void main() {
  late Directory tempDir;

  setUp(() {
    // flutter_test swaps in an HttpClient that answers 400 to everything;
    // these tests talk to a real (local) fake device.
    HttpOverrides.global = null;
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('lkon_widgets');
  });

  tearDown(() {
    // Not awaited: in a widget test this runs in the fake-async zone.
    unawaited(started?.close() ?? Future<void>.value());
    started = null;
    debugGatewaySearch = null;
    tempDir.deleteSync(recursive: true);
  });

  /// The device must be started on the real event loop, or its handler
  /// would stall in the widget tester's fake-async zone.
  Future<void> startDevice(WidgetTester tester) async {
    started = (await tester.runAsync(FakeLkOnDevice.start))!;
  }

  AppState newState() => AppState(
    tagCache: TagCacheStore(rootPathProvider: () async => tempDir.path),
  );

  Future<GatewaySession?> stored(String key) => GatewaySessionStore().read(key);

  group('sign-in sheet', () {
    Future<void> openSheet(WidgetTester tester, {String? role}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showGatewaySignIn(
                  context,
                  GatewayTarget.manual(host: dev.host, port: dev.port),
                  initialRole: role ?? 'engineer',
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    Finder password() => find.descendant(
      of: find.byType(GatewaySignInSheet),
      matching: find.byType(TextField),
    );

    testWidgets('offers Viewer next to Operator and Administrator', (
      tester,
    ) async {
      await startDevice(tester);
      await openSheet(tester);
      expect(find.text('Viewer'), findsOneWidget);
      expect(find.text('Operator'), findsOneWidget);
      expect(find.text('Administrator'), findsOneWidget);
    });

    testWidgets(
      'a viewer session is kept under both keys; sign-out clears them',
      (tester) async {
        await startDevice(tester);
        await openSheet(tester, role: 'viewer');
        await tester.enterText(password(), dev.viewerPassword);
        await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
        await networkUntilGone(tester, find.byType(GatewaySignInSheet));
        await tester.pumpAndSettle();

        expect(find.byType(GatewaySignInSheet), findsNothing);
        final byService = await tester.runAsync(
          () => stored('manual:${dev.host}:${dev.port}'),
        );
        final byDevice = await tester.runAsync(
          () => stored('device:${dev.deviceId}'),
        );
        expect(byService?.role, 'viewer');
        expect(byService?.token, dev.validToken);
        expect(byDevice?.token, dev.validToken);

        // Signing out drops the one session everywhere.
        final target = GatewayTarget.manual(
          host: dev.host,
          port: dev.port,
          deviceId: dev.deviceId,
        );
        await tester.runAsync(
          () => GatewaySessionStore().clearAll(target.sessionKeys),
        );
        expect(await tester.runAsync(() => stored(target.serviceKey)), isNull);
        expect(
          await tester.runAsync(() => stored('device:${dev.deviceId}')),
          isNull,
        );
      },
    );

    testWidgets('"turned off" is shown as the device wrote it', (tester) async {
      await startDevice(tester);
      dev.viewerEnabled = false;
      await openSheet(tester, role: 'viewer');
      await tester.enterText(password(), 'anything');
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await networkUntilFound(
        tester,
        find.text('Viewer access is turned off on this device'),
      );

      expect(
        find.text('Viewer access is turned off on this device'),
        findsOneWidget,
      );
      expect(find.text('Wrong password for this role.'), findsNothing);
    });

    testWidgets('a wrong password keeps the app text', (tester) async {
      await startDevice(tester);
      await openSheet(tester, role: 'viewer');
      await tester.enterText(password(), 'nope');
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await networkUntilFound(
        tester,
        find.text('Wrong password for this role.'),
      );
      expect(find.text('Wrong password for this role.'), findsOneWidget);
    });

    testWidgets('429 shows the device text and waits Retry-After', (
      tester,
    ) async {
      await startDevice(tester);
      dev.routes['POST /api/auth/login'] = (_) =>
          dev.example('login_rate_limited');
      await openSheet(tester, role: 'viewer');
      await tester.enterText(password(), 'x');
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await networkUntilFound(
        tester,
        find.text('Too many sign-in attempts. Try again in 42 s.'),
      );

      expect(
        find.text('Too many sign-in attempts. Try again in 42 s.'),
        findsOneWidget,
      );
      FilledButton button() => tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Try again in 42 s'),
      );
      expect(button().onPressed, isNull);

      await tester.pump(const Duration(seconds: 42));
      final again = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Sign in'),
      );
      expect(again.onPressed, isNotNull);
    });
  });

  group('Devices screen', () {
    testWidgets('finds a session made through an LK On source; sign-out clears '
        'both keys', (tester) async {
      await startDevice(tester);
      SharedPreferences.setMockInitialValues({
        'lk.manual.devices.v1': jsonEncode([
          {'host': dev.host, 'port': dev.port},
        ]),
      });
      // Signed in through an LK On source: stored under the device id only.
      await tester.runAsync(
        () => GatewaySessionStore().write(
          'device:${dev.deviceId}',
          GatewaySession(token: dev.validToken, role: 'viewer'),
        ),
      );
      final state = newState();
      await state.load();
      await tester.pumpWidget(
        AppScope(
          state: state,
          child: MaterialApp(
            theme: buildAppTheme(),
            home: const DevicesScreen(),
          ),
        ),
      );
      // Health told the screen the device id; the session shows up with
      // its role, and the card offers the signed-in actions.
      await networkUntil(
        tester,
        () => [
          'Viewer',
          'Copy dashboards',
          'Send…',
        ].every((text) => find.text(text).evaluate().isNotEmpty),
        reason: 'the signed-in card',
      );
      expect(find.text('Viewer'), findsOneWidget);
      expect(find.text('Copy dashboards'), findsOneWidget);
      expect(find.text('Send…'), findsOneWidget);

      await tester.tap(find.byTooltip('Sign out'));
      // The sessions are cleared before the card is redrawn.
      await networkUntil(
        tester,
        () =>
            find.text('Sign in').evaluate().isNotEmpty &&
            find.text('Copy dashboards').evaluate().isEmpty,
        reason: 'the card after sign-out',
      );
      expect(find.text('Sign in'), findsOneWidget);
      expect(
        await tester.runAsync(() => stored('device:${dev.deviceId}')),
        isNull,
      );
      expect(
        await tester.runAsync(() => stored('manual:${dev.host}:${dev.port}')),
        isNull,
      );

      // Dispose the screen (its poll timer) before the test ends.
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('Devices screen: Add to home screen', () {
    // A device added on the Devices screen is listed there only; the home
    // screen lists equipment. The card's button is the way across.
    testWidgets('sign in, name the equipment, and it is on the home screen', (
      tester,
    ) async {
      await startDevice(tester);
      tallScreen(tester);
      SharedPreferences.setMockInitialValues({
        'lk.manual.devices.v1': jsonEncode([
          {'host': dev.host, 'port': dev.port},
        ]),
      });
      final state = newState();
      await state.load();
      await tester.pumpWidget(PlcDashboardApp(state: state));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Find devices'));
      final add = find.widgetWithText(FilledButton, 'Add to home screen');
      await networkUntilFound(tester, add);
      await frames(tester); // the screen slides in

      await tester.tap(add);
      // No session yet: the sign-in sheet opens with Viewer selected.
      await networkUntilFound(tester, find.byType(GatewaySignInSheet));
      await frames(tester);
      await tester.enterText(
        find.descendant(
          of: find.byType(GatewaySignInSheet),
          matching: find.byType(TextField),
        ),
        dev.viewerPassword,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      // The Add equipment form opens with this device as the source.
      final chosen = find.text('${dev.host}:${dev.port} · Signed in as Viewer');
      await networkUntilFound(tester, chosen);
      await frames(tester);
      expect(find.text('Add equipment'), findsOneWidget);
      expect(find.text('IP address'), findsNothing);

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Equipment name'),
        'Packaging line',
      );
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await networkUntil(
        tester,
        () => find.byType(DevicesScreen).evaluate().isEmpty,
        reason: 'back on the home screen',
      );
      await frames(tester);

      expect(find.text('Packaging line'), findsOneWidget);
      final plc = state.profiles
          .firstWhere((p) => p.name == 'Packaging line')
          .plcs
          .single;
      expect(plc.isLkOn, true);
      expect(plc.host, dev.host);
      expect(plc.port, dev.port);
      expect(plc.gatewayKey, 'device:${dev.deviceId}');

      // Dispose the app (its timers) before the test ends.
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a device that is a source already says where it is', (
      tester,
    ) async {
      await startDevice(tester);
      SharedPreferences.setMockInitialValues({
        'lk.manual.devices.v1': jsonEncode([
          {'host': dev.host, 'port': dev.port},
        ]),
      });
      final state = newState();
      await state.load();
      await state.addEquipment(
        'Packaging line',
        'Main PLC',
        dev.host,
        0,
        protocol: 'lkon',
        port: dev.port,
        gatewayKey: 'device:${dev.deviceId}',
      );
      await tester.pumpWidget(
        AppScope(
          state: state,
          child: MaterialApp(
            theme: buildAppTheme(),
            home: const DevicesScreen(),
          ),
        ),
      );
      await networkUntilFound(
        tester,
        find.text('On the home screen as "Packaging line"'),
      );
      expect(find.text('Add to home screen'), findsNothing);

      // Dispose the screen (its poll timer) before the test ends.
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('search by address when mDNS stays silent', () {
    /// The search finds the running device, as the sweep of the phone's
    /// own subnet would.
    void searchFindsTheDevice() {
      debugGatewaySearch = () => Stream.value(
        GatewayTarget.manual(
          host: dev.host,
          port: dev.port,
          deviceId: dev.deviceId,
        ),
      );
    }

    testWidgets('Devices screen lists the found device, and does not save it', (
      tester,
    ) async {
      await startDevice(tester);
      searchFindsTheDevice();
      final state = newState();
      await state.load();
      await tester.pumpWidget(
        AppScope(
          state: state,
          child: MaterialApp(
            theme: buildAppTheme(),
            home: const DevicesScreen(),
          ),
        ),
      );
      // Nothing was added by address and no browse answers in a test.
      expect(find.text('${dev.host}:${dev.port}'), findsNothing);
      await advance(tester, gatewaySearchDelay.inSeconds + 1);
      await networkUntilFound(tester, find.text('${dev.host}:${dev.port}'));
      // Its health was read: the card is a full one.
      await networkUntilFound(tester, find.text('Add to home screen'));
      expect(find.text('online'), findsOneWidget);
      // Found, not added: nothing to remove and nothing saved.
      expect(find.byTooltip('Remove this device'), findsNothing);
      expect(await tester.runAsync(ManualDeviceStore().all), isEmpty);

      // Dispose the screen (its poll timer) before the test ends.
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the device picker offers the found device', (tester) async {
      await startDevice(tester);
      searchFindsTheDevice();
      tallScreen(tester);
      final state = newState();
      await state.load();
      await tester.pumpWidget(PlcDashboardApp(state: state));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(_addOnType));
      await tester.tap(find.text(_addOnType));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose'));
      await frames(tester); // the sheet slides in
      final row = find.text('${dev.host}:${dev.port}');
      expect(row, findsNothing);
      await advance(tester, gatewaySearchDelay.inSeconds + 1);
      await networkUntilFound(tester, row);

      await tester.tap(row);
      // Picked like any other device: health check, then the sign-in.
      await networkUntilFound(tester, find.byType(GatewaySignInSheet));
      await frames(tester);
      expect(find.byType(GatewaySignInSheet), findsOneWidget);

      // Dispose the app (its timers) before the test ends.
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('adding an LK On source', () {
    Future<AppState> openAddSheet(WidgetTester tester) async {
      tallScreen(tester);
      // The device is already in the "added by address" list, as after
      // adding it once on the Devices screen.
      SharedPreferences.setMockInitialValues({
        'lk.manual.devices.v1': jsonEncode([
          {'host': dev.host, 'port': dev.port},
        ]),
      });
      final state = newState();
      await state.load();
      await tester.pumpWidget(PlcDashboardApp(state: state));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(_addOnType));
      await tester.tap(find.text(_addOnType));
      await tester.pumpAndSettle();
      return state;
    }

    /// Picks the device in the picker and waits for what the flow shows
    /// next ([next]: the sign-in sheet, the chosen device, an error text).
    Future<void> pickDevice(WidgetTester tester, Finder next) async {
      await tester.tap(find.text('Choose'));
      // Not pumpAndSettle: the picker shows a spinner while it searches.
      // The picker lists the manual device by its address.
      final row = find.text('${dev.host}:${dev.port}');
      await networkUntilFound(tester, row);
      await frames(tester); // the sheet slides in
      await tester.tap(row);
      await networkUntilFound(tester, next);
      await frames(tester); // and the next one
    }

    testWidgets('pick, health check, sign in, then save', (tester) async {
      await startDevice(tester);
      final state = await openAddSheet(tester);

      // The type shows its own picker instead of an IP field.
      expect(find.text('Choose a LineKeeper device'), findsOneWidget);
      expect(find.text('IP address'), findsNothing);
      expect(find.textContaining('View only'), findsOneWidget);

      await pickDevice(tester, find.byType(GatewaySignInSheet));
      // No session yet: the sign-in sheet opens with Viewer selected.
      expect(find.byType(GatewaySignInSheet), findsOneWidget);
      expect(dev.count('GET', '/api/health'), greaterThanOrEqualTo(1));
      await tester.enterText(
        find.descendant(
          of: find.byType(GatewaySignInSheet),
          matching: find.byType(TextField),
        ),
        dev.viewerPassword,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await networkUntilFound(
        tester,
        find.text('${dev.host}:${dev.port} · Signed in as Viewer'),
      );
      await tester.pumpAndSettle();

      expect(find.byType(GatewaySignInSheet), findsNothing);
      expect(
        find.text('${dev.host}:${dev.port} · Signed in as Viewer'),
        findsOneWidget,
      );

      await tester.enterText(find.byType(TextField).first, 'Packaging line');
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final profile = state.profiles.firstWhere(
        (p) => p.name == 'Packaging line',
      );
      final plc = profile.plcs.single;
      expect(plc.protocol, 'lkon');
      expect(plc.isLkOn, true);
      expect(plc.host, dev.host);
      expect(plc.port, dev.port);
      expect(plc.gatewayKey, 'device:${dev.deviceId}');
      // The token went to the session store, not into the profile.
      expect(jsonEncode(profile.toJson()), isNot(contains(dev.validToken)));
      final session = await tester.runAsync(
        () => stored('device:${dev.deviceId}'),
      );
      expect(session?.token, dev.validToken);
    });

    testWidgets('an existing session is reused without asking again', (
      tester,
    ) async {
      await startDevice(tester);
      await openAddSheet(tester);
      // Signed in earlier, from the Devices screen (service key only).
      await tester.runAsync(
        () => GatewaySessionStore().write(
          'manual:${dev.host}:${dev.port}',
          GatewaySession(token: dev.validToken, role: 'viewer'),
        ),
      );
      await pickDevice(
        tester,
        find.text('${dev.host}:${dev.port} · Signed in as Viewer'),
      );
      await tester.pumpAndSettle();

      expect(find.byType(GatewaySignInSheet), findsNothing);
      expect(
        find.text('${dev.host}:${dev.port} · Signed in as Viewer'),
        findsOneWidget,
      );
      // It is now also reachable by the device id.
      final byDevice = await tester.runAsync(
        () => stored('device:${dev.deviceId}'),
      );
      expect(byDevice?.token, dev.validToken);
    });

    testWidgets('a device without device_id gets the plain update message', (
      tester,
    ) async {
      await startDevice(tester);
      dev.removeDeviceId();
      final state = await openAddSheet(tester);
      await pickDevice(
        tester,
        find.text('Update LK On to use it as a data source.'),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Update LK On to use it as a data source.'),
        findsOneWidget,
      );
      expect(find.byType(GatewaySignInSheet), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.enterText(find.byType(TextField).first, 'Old device');
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(state.profiles.where((p) => p.name == 'Old device'), isEmpty);
    });

    testWidgets('saving without choosing a device is refused', (tester) async {
      await startDevice(tester);
      final state = await openAddSheet(tester);
      await tester.enterText(find.byType(TextField).first, 'No device');
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      // The tile title and the validation message both say it.
      expect(find.text('Choose a LineKeeper device'), findsNWidgets(2));
      expect(state.profiles.where((p) => p.name == 'No device'), isEmpty);
    });

    test('an unreachable address says so', () async {
      started = await FakeLkOnDevice.start();
      final spare = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final closed = spare.port;
      await spare.close();
      await expectLater(
        probeLkOnDevice(GatewayTarget.manual(host: dev.host, port: closed)),
        throwsA(
          isA<GatewayException>().having(
            (e) => e.message,
            'message',
            contains('Cannot reach the device'),
          ),
        ),
      );
    });
  });

  group('editing the connection', () {
    Future<(AppState, EquipmentProfile)> openEdit(
      WidgetTester tester, {
      required String protocol,
    }) async {
      tallScreen(tester);
      final state = newState();
      await state.load();
      final profile = await state.addEquipment(
        'Line',
        'Main PLC',
        '192.168.1.38',
        0,
        protocol: protocol,
        gatewayKey: protocol == 'lkon' ? 'device:abc' : null,
      );
      await tester.pumpWidget(
        AppScope(
          state: state,
          child: MaterialApp(
            theme: buildAppTheme(),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showEditPlcSheet(
                    context,
                    state,
                    profile,
                    profile.plcs.single,
                  ),
                  child: const Text('edit'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('edit'));
      await tester.pumpAndSettle();
      return (state, profile);
    }

    testWidgets('a saved LK On source keeps its device and key', (
      tester,
    ) async {
      final (_, profile) = await openEdit(tester, protocol: 'lkon');
      // The saved device is shown instead of an IP field.
      expect(find.text('192.168.1.38:5000'), findsOneWidget);
      expect(find.text('IP address'), findsNothing);

      await tester.enterText(find.byType(TextField).first, 'Renamed');
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final plc = profile.plcs.single;
      expect(plc.name, 'Renamed');
      expect(plc.protocol, 'lkon');
      expect(plc.host, '192.168.1.38');
      expect(plc.port, 0);
      expect(plc.gatewayKey, 'device:abc');
    });

    testWidgets('switching a source back to a direct PLC drops the key', (
      tester,
    ) async {
      final (_, profile) = await openEdit(tester, protocol: 'lkon');
      await tester.ensureVisible(find.text('EtherNet/IP'));
      await tester.tap(find.text('EtherNet/IP'));
      await tester.pumpAndSettle();
      expect(find.text('IP address'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextFormField, 'IP address'),
        '10.0.0.7',
      );
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final plc = profile.plcs.single;
      expect(plc.protocol, 'eip');
      expect(plc.host, '10.0.0.7');
      expect(plc.gatewayKey, isNull);
      expect(plc.toJson().containsKey('gatewayKey'), false);
    });
  });

  group('missing or expired token on saved equipment', () {
    /// The equipment opened in the background, over a device that refuses
    /// the stored sign-in ([session]; null: there is none) or is not fit to
    /// be a source ([configure]), with the strip showing why. Waits for the
    /// poller's first failed attempt.
    Future<LkOnRig> openedWithoutSession(
      WidgetTester tester, {
      GatewaySession? Function(FakeLkOnDevice dev)? session,
      void Function(FakeLkOnDevice dev)? configure,
    }) async {
      final rig = await LkOnRig.open(
        tester,
        pro: false,
        configure: configure,
        session: session ?? (_) => null,
        waitForLink: false,
      );
      await tester.runAsync(
        () => realUntil(
          () => rig.state.plcErrors[rig.plcId] != null,
          reason: 'the first attempt to reach the source to fail',
        ),
      );
      await tester.pumpWidget(rig.shell());
      await tester.pump();
      return rig;
    }

    testWidgets('the link state offers Sign in; signing in reconnects', (
      tester,
    ) async {
      final rig = await openedWithoutSession(tester);
      final state = rig.state;
      final plc = rig.profile.plcs.single;

      // The reason is on the strip, with the action next to Reconnect.
      expect(state.linkUp, false);
      expect(state.plcsNeedingSignIn, [plc]);
      expect(state.plcErrors[plc.id], contains('Sign in'));
      expect(find.text('Sign in to the device'), findsOneWidget);
      expect(find.text('Sign in'), findsOneWidget);
      expect(find.text('Reconnect'), findsOneWidget);
      // No token was ever sent: there was none.
      expect(rig.dev.count('GET', '/api/auth/check'), 0);

      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();
      expect(find.byType(GatewaySignInSheet), findsOneWidget);
      await tester.enterText(
        find.descendant(
          of: find.byType(GatewaySignInSheet),
          matching: find.byType(TextField),
        ),
        rig.dev.viewerPassword,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      // Sign-in, the health lookup behind it, then the poller's next cycle.
      await networkUntil(
        tester,
        () =>
            state.plcLink[plc.id] == true &&
            find.text('Sign in to the device').evaluate().isEmpty,
        reason: 'the source to come up after signing in',
      );
      await tester.pumpAndSettle();

      expect(state.plcLink[plc.id], true);
      expect(state.plcsNeedingSignIn, isEmpty);
      expect(state.linkUp, true);
      expect(find.text('Sign in to the device'), findsNothing);
      expect(rig.dev.count('GET', '/api/auth/check'), greaterThanOrEqualTo(1));
      expect(
        (await tester.runAsync(
          () => stored('device:${rig.dev.deviceId}'),
        ))?.token,
        rig.dev.validToken,
      );

      await rig.close(tester);
    });

    testWidgets('an expired token asks for a sign-in the same way', (
      tester,
    ) async {
      final rig = await openedWithoutSession(
        tester,
        session: (_) => GatewaySession(token: 'expired-token', role: 'viewer'),
      );

      expect(rig.state.plcsNeedingSignIn, [rig.profile.plcs.single]);
      expect(find.text('Sign in'), findsOneWidget);
      expect(
        rig.state.plcErrors[rig.plcId],
        contains('expired or was refused'),
      );
      await rig.close(tester);
    });

    testWidgets('a different failure does not offer Sign in', (tester) async {
      final rig = await openedWithoutSession(
        tester,
        session: viewerSession,
        configure: (dev) => dev.removeDeviceId(),
      );

      expect(rig.state.linkUp, false);
      expect(rig.state.plcsNeedingSignIn, isEmpty);
      expect(
        rig.state.plcErrors[rig.state.active!.plcs.single.id],
        'Update LK On to use it as a data source.',
      );
      expect(find.text('Sign in'), findsNothing);
      expect(find.text('Reconnect'), findsOneWidget);
      await rig.close(tester);
    });
  });

  group('view only', () {
    DashboardTile tile(
      DashboardWidgetConfig config, {
      required List<String> log,
      bool viewOnly = true,
    }) => DashboardTile(
      config: config,
      value: null,
      history: const [],
      stale: false,
      viewOnly: viewOnly,
      onViewOnly: () => log.add('notice'),
      onToggle: (v) => log.add('toggle $v'),
      onEdit: () => log.add('edit'),
      onPulse: () => log.add('pulse'),
      onLatch: () => log.add('latch'),
      onHoldStart: () => log.add('hold start'),
      onHoldEnd: () => log.add('hold end'),
    );

    Future<void> show(WidgetTester tester, Widget child) => tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(body: SizedBox(width: 240, height: 200, child: child)),
      ),
    );

    for (final kind in [
      WidgetKind.pulse,
      WidgetKind.latch,
      WidgetKind.toggle,
      WidgetKind.input,
    ]) {
      testWidgets('${kind.name} tile does not write; a tap says why', (
        tester,
      ) async {
        final log = <String>[];
        final config = DashboardWidgetConfig(
          id: 'w',
          tag: 'Start_PB',
          kind: kind,
          label: 'Start',
        );
        await show(tester, tile(config, log: log));
        await tester.tap(find.byType(DashboardTile));
        await tester.pump();
        expect(log, ['notice']);
      });
    }

    testWidgets('a hold-to-run button never starts a hold', (tester) async {
      final log = <String>[];
      final config = DashboardWidgetConfig(
        id: 'w',
        tag: 'Jog',
        kind: WidgetKind.button,
        label: 'Jog',
      );
      await show(tester, tile(config, log: log));
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(DashboardTile)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pump();
      expect(log.where((e) => e.startsWith('hold')), isEmpty);
      expect(find.text('VIEW ONLY'), findsOneWidget);
    });

    testWidgets('the toggle switch is disabled', (tester) async {
      final log = <String>[];
      final config = DashboardWidgetConfig(
        id: 'w',
        tag: 'Run',
        kind: WidgetKind.toggle,
        label: 'Run',
      );
      await show(
        tester,
        DashboardTile(
          config: config,
          value: const PlcValue(
            address: 'Run',
            typeName: 'BOOL',
            value: true,
            raw: [],
          ),
          history: const [],
          stale: false,
          viewOnly: true,
          onViewOnly: () => log.add('notice'),
          onToggle: (v) => log.add('toggle $v'),
        ),
      );
      final switchWidget = tester.widget<Switch>(find.byType(Switch));
      expect(switchWidget.onChanged, isNull);
    });

    testWidgets('a source that is not view only keeps its controls', (
      tester,
    ) async {
      final log = <String>[];
      final config = DashboardWidgetConfig(
        id: 'w',
        tag: 'Start_PB',
        kind: WidgetKind.pulse,
        label: 'Start',
      );
      await show(tester, tile(config, log: log, viewOnly: false));
      await tester.tap(find.byType(DashboardTile));
      await tester.pump();
      expect(log, ['pulse']);
      expect(find.text('PUSH'), findsOneWidget);
    });

    test('the app refuses every write path to an LK On source', () async {
      started = await FakeLkOnDevice.start();
      final state = newState();
      await state.load();
      final profile = await state.addEquipment(
        'Mixed',
        'Direct',
        '10.0.0.5',
        0,
      );
      await state.addPlc(
        profile,
        'Via LK On',
        dev.host,
        0,
        protocol: 'lkon',
        port: dev.port,
        gatewayKey: 'device:${dev.deviceId}',
      );
      state.active = profile;
      final direct = profile.plcs[0];
      final lk = profile.plcs[1];
      // Two PLCs added back to back are told apart (ids come from the
      // clock, see test/unique_ids_test.dart).
      expect(lk.id, isNot(direct.id));

      expect(state.canWriteTag('Start_PB', plcId: direct.id), true);
      expect(state.canWriteTag('Start_PB', plcId: lk.id), false);
      expect(state.isViewOnlyPlc(direct.id), false);
      expect(state.isViewOnlyPlc(lk.id), true);
      // Nothing is known about the device's remote control here (the
      // state was never read), so nothing is sent; with a 404 answer the
      // refusal says "Update LK On…" (see remote_widgets_test.dart).
      await expectLater(
        state.writeTag(lk.id, 'Start_PB', true),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains(RemoteCaptions.checking),
          ),
        ),
      );
      expect(dev.requests.where((r) => r.method != 'GET'), isEmpty);
    });

    testWidgets('panel and dashboard on an LK On source: taps only explain', (
      tester,
    ) async {
      tallScreen(tester);
      // Not Pro: the paywall below must stay away because the write never
      // gets that far, not because the phone is unlocked.
      final rig = await LkOnRig.open(
        tester,
        pro: false,
        // A snapshot that answers every asked name: BOOLs false, numbers 0.
        configure: (dev) => dev.routes['POST /api/read'] = dev.authed((req) {
          final tags = ((req.body as Map)['tags'] as List).cast<String>();
          return FakeReply(200, {
            'status': 'online',
            'age_ms': 5,
            'values': [
              for (final tag in tags)
                if (tag == 'SP')
                  {'tag': tag, 'type': 'REAL', 'value': 12.0}
                else
                  {'tag': tag, 'type': 'BOOL', 'value': false},
            ],
          });
        }),
        panel: (rig) => [
          DashboardWidgetConfig(
            id: 'p1',
            plcId: rig.plcId,
            tag: 'Start_PB',
            kind: WidgetKind.pulse,
            label: 'Start',
          ),
          DashboardWidgetConfig(
            id: 'p2',
            plcId: rig.plcId,
            tag: 'Run_Cmd',
            kind: WidgetKind.latch,
            label: 'Run',
          ),
          DashboardWidgetConfig(
            id: 'p3',
            plcId: rig.plcId,
            tag: 'SP',
            kind: WidgetKind.input,
            label: 'Setpoint',
          ),
        ],
      );
      // The rig waited for the link: the source is up and read. This
      // device has no remote control (it answers 404 to its state): view
      // only, and every control says what to do about it.
      expect(rig.state.plcLink[rig.plcId], true);
      await tester.runAsync(
        () => realUntil(
          () => rig.state.remoteSnapshot(rig.plcId)?.supported == false,
          reason: 'the remote control answer of the device',
        ),
      );

      await tester.pumpWidget(rig.shell());
      await tester.pump();
      await tester.tap(find.text('Panel'));
      await tester.pump();

      // The caption sits under each of the three controls; there is no bar.
      final caption = find.text(RemoteCaptions.updateDevice);
      final notice = find.descendant(
        of: find.byType(SnackBar),
        matching: caption,
      );
      expect(find.text('VIEW ONLY'), findsNothing);
      expect(
        find.descendant(of: find.byType(DashboardTile), matching: caption),
        findsNWidgets(3),
      );
      expect(find.text('Take control'), findsNothing);
      await tester.tap(find.text('START'));
      await tester.pump();
      expect(notice, findsOneWidget);
      // No paywall, no safety disclaimer: the write never gets that far.
      expect(find.text('Unlock LineKeeper Pro'), findsNothing);
      expect(find.text('Writing to a controller'), findsNothing);

      await advance(tester, 5);
      await tester.tap(find.text('RUN'));
      await tester.pump();
      expect(notice, findsOneWidget);

      await advance(tester, 5);
      await tester.tap(find.text('SETPOINT'));
      await tester.pump();
      expect(notice, findsOneWidget);
      expect(find.text('Write value'), findsNothing);

      expect(
        rig.dev.requests.where(
          (r) => r.method == 'POST' && r.path != '/api/read',
        ),
        isEmpty,
      );
      expect(tester.takeException(), isNull);

      await rig.close(tester);
    });
  });
}
