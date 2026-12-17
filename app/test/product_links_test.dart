/// Quiet links to the sister products (LK On, LK Up): exact URLs, the LK On
/// card in the Devices empty state, and the "More from LineKeeper" section
/// at the bottom of the connect screen. No panel/kiosk mode, no dialogs.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/screens/connect_screen.dart';
import 'package:plc_dashboard/screens/devices_screen.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:plc_dashboard/util/product_links.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:url_launcher/url_launcher.dart';

/// Replaces the launcher for one test and records what it was asked to
/// open; restored on teardown.
List<({Uri url, LaunchMode mode})> recordLaunches({bool result = true}) {
  final launched = <({Uri url, LaunchMode mode})>[];
  productLinkLauncher =
      (Uri url, {LaunchMode mode = LaunchMode.platformDefault}) async {
        launched.add((url: url, mode: mode));
        return result;
      };
  addTearDown(() => productLinkLauncher = launchUrl);
  return launched;
}

Widget app(AppState state, Widget home) => AppScope(
  state: state,
  child: MaterialApp(theme: buildAppTheme(), home: home),
);

void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    // The Devices screen reads its manual addresses via the legacy API.
    SharedPreferences.setMockInitialValues({});
  });

  group('links', () {
    test('URLs are exact: no extra parameters, nothing personal', () {
      expect(lkOnUrl, 'https://lnkeep.tech/on?utm_source=lkgo');
      expect(lkUpUrl, 'https://lnkeep.tech/up?utm_source=lkgo');
    });

    test('openProductPage uses the external browser', () async {
      final launched = recordLaunches();
      expect(await openProductPage(lkOnUrl), true);
      expect(launched, hasLength(1));
      expect(launched.single.url, Uri.parse(lkOnUrl));
      expect(launched.single.mode, LaunchMode.externalApplication);
    });

    test('a launcher that fails or throws stays silent', () async {
      recordLaunches(result: false);
      expect(await openProductPage(lkUpUrl), false);

      productLinkLauncher =
          (Uri url, {LaunchMode mode = LaunchMode.platformDefault}) =>
              throw StateError('no browser');
      addTearDown(() => productLinkLauncher = launchUrl);
      expect(await openProductPage(lkUpUrl), false);
    });

    test('copy carries no price and no download promise', () {
      for (final line in [lkOnLine, lkUpLine]) {
        expect(line, isNot(contains(r'$')));
        expect(line.toLowerCase(), isNot(contains('download')));
        expect(line.toLowerCase(), isNot(contains('install')));
      }
    });
  });

  group('Devices empty state', () {
    testWidgets('shows the LK On card; its button opens the /on page', (
      tester,
    ) async {
      final launched = recordLaunches();
      final state = AppState();
      await state.load();

      await tester.pumpWidget(app(state, const DevicesScreen()));
      // Discovery has no platform plugin in tests, so the screen falls
      // into its error empty state; the card sits under it either way.
      await tester.pump();
      await tester.pump();

      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(lkOnName), findsOneWidget);
      expect(find.text(lkOnLine), findsOneWidget);
      // One card, one button; LK Up is not offered here.
      expect(find.text(lkUpName), findsNothing);
      expect(find.byType(TextButton), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'About LK On'));
      await tester.pump();
      expect(launched, hasLength(1));
      expect(launched.single.url.toString(), lkOnUrl);
      expect(launched.single.mode, LaunchMode.externalApplication);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('stays reachable on a small phone', (tester) async {
      tester.view.physicalSize = const Size(320, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      recordLaunches();
      final state = AppState();
      await state.load();

      await tester.pumpWidget(app(state, const DevicesScreen()));
      await tester.pump();
      await tester.pump();

      await tester.scrollUntilVisible(find.text('About LK On'), 100);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('is hidden in panel mode', (tester) async {
      final state = AppState();
      await state.load();
      // Real async: the wakelock plugin call inside never resolves under
      // the widget tester's fake clock.
      await tester.runAsync(() => state.setPanelMode(true));

      await tester.pumpWidget(app(state, const DevicesScreen()));
      await tester.pump();
      await tester.pump();

      expect(find.text(lkOnName), findsNothing);
      expect(find.text('About LK On'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });
  });

  group('Connect screen', () {
    testWidgets('shows both rows at the bottom; each opens its own page', (
      tester,
    ) async {
      final launched = recordLaunches();
      final state = AppState();
      await state.load();

      await tester.pumpWidget(app(state, const ConnectScreen()));
      await tester.pumpAndSettle();

      // Last thing in the list, below the LineKeeper devices card.
      await tester.scrollUntilVisible(find.text(lkUpName), 200);
      expect(find.text('MORE FROM LINEKEEPER'), findsOneWidget);
      expect(find.text(lkOnName), findsOneWidget);
      expect(find.text(lkOnLine), findsOneWidget);
      expect(find.text(lkUpLine), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('MORE FROM LINEKEEPER')).dy,
        greaterThan(tester.getTopLeft(find.text('LINEKEEPER DEVICES')).dy),
      );
      expect(find.byType(AlertDialog), findsNothing);

      await tester.tap(find.text(lkOnName));
      await tester.pump();
      expect(launched.map((l) => l.url.toString()), [lkOnUrl]);

      await tester.tap(find.text(lkUpName));
      await tester.pump();
      expect(launched.map((l) => l.url.toString()), [lkOnUrl, lkUpUrl]);
      expect(
        launched.map((l) => l.mode),
        everyElement(LaunchMode.externalApplication),
      );
    });

    testWidgets('is hidden in panel mode', (tester) async {
      final state = AppState();
      await state.load();
      // Real async: the wakelock plugin call inside never resolves under
      // the widget tester's fake clock.
      await tester.runAsync(() => state.setPanelMode(true));

      await tester.pumpWidget(app(state, const ConnectScreen()));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('LINEKEEPER DEVICES'), 200);

      expect(find.text('MORE FROM LINEKEEPER'), findsNothing);
      expect(find.text(lkOnName), findsNothing);
      expect(find.text(lkUpName), findsNothing);
    });
  });
}
