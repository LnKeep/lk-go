// The "Why is it off?" screen, driven by an injected fetch function that
// answers with the golden responses (see logic_explanation_test.dart for how
// test/fixtures/logic_*.json are made).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/screens/logic_screen.dart';
import 'package:plc_dashboard/share/gateway_devices.dart';
import 'package:plc_dashboard/share/gateway_logic.dart';
import 'package:plc_dashboard/share/gateway_sync.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

Object? fixture(String name) =>
    jsonDecode(File('test/fixtures/logic_$name.json').readAsStringSync());

final _target = GatewayTarget.manual(host: '127.0.0.1', port: 5000);
final _session = GatewaySession(token: 'tok', role: 'engineer');

/// A fetch function that answers with a fixture and logs the tags asked.
LogicFetcher answering(String name, [List<String>? log]) =>
    (host, port, token, tag, {int depth = 6}) async {
      log?.add(tag);
      return LogicExplanation.fromJson(fixture(name));
    };

Widget screen({
  LogicFetcher? fetch,
  String tag = 'Gate_Extend_Cmd',
  Duration refresh = const Duration(seconds: 2),
}) {
  return MaterialApp(
    theme: buildAppTheme(),
    home: LogicScreen(
      target: _target,
      session: _session,
      tag: tag,
      fetch: fetch ?? answering('off'),
      refreshInterval: refresh,
    ),
  );
}

/// A phone-width surface tall enough that the lazy list builds everything.
void phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(420, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Finder keyed(String prefix, {String suffix = ''}) => find.byWidgetPredicate(
  (w) =>
      w.key is ValueKey<String> &&
      (w.key! as ValueKey<String>).value.startsWith(prefix) &&
      (w.key! as ValueKey<String>).value.endsWith(suffix),
);

Color? colorOf(WidgetTester tester, Finder f) =>
    tester.widget<Text>(f).style?.color;

/// A leaf row of the gate's own rung (rung 8, instruction 4).
Finder gateLeaf(int idx) => find.byKey(
  ValueKey('leaf:Gate_Extend_Cmd|MainProgram/MainRoutine:8#4|L$idx'),
);

/// Taps a leaf row on its chevron, away from the tag name (which opens
/// the tag's own screen).
Future<void> tapRow(WidgetTester tester, Finder row) =>
    tester.tapAt(tester.getTopRight(row) + const Offset(-14, 16));

Future<void> unmount(WidgetTester tester) =>
    tester.pumpWidget(const SizedBox.shrink());

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('shows a spinner until the device answers', (tester) async {
    phone(tester);
    final done = Completer<LogicExplanation>();
    await tester.pumpWidget(
      screen(fetch: (h, p, t, tag, {int depth = 6}) => done.future),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('WHAT HOLDS IT'), findsNothing);
    done.complete(LogicExplanation.fromJson(fixture('off')));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('WHAT HOLDS IT'), findsOneWidget);
    await unmount(tester);
  });

  group('OFF tag', () {
    testWidgets('header names the tag, its label and its state', (
      tester,
    ) async {
      phone(tester);
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(screen());
      await tester.pump();

      expect(find.text('Why is it off?'), findsOneWidget); // app bar
      // the label next to the address, never instead of it
      expect(find.text('Gate 2 extend command'), findsOneWidget);
      expect(find.text('Gate_Extend_Cmd'), findsOneWidget);
      expect(find.byKey(const ValueKey('header-state')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('header-state'))).data,
        'OFF',
      );
      expect(find.bySemanticsLabel('off'), findsWidgets);
      expect(find.text('LIVE VALUES'), findsOneWidget);
      expect(find.textContaining('emulator_gate.L5X'), findsOneWidget);
      semantics.dispose();
      await unmount(tester);
    });

    testWidgets('"What holds it" comes before the rung cards', (tester) async {
      phone(tester);
      await tester.pumpWidget(screen());
      await tester.pump();

      final holds = tester.getTopLeft(find.text('WHAT HOLDS IT')).dy;
      final rungs = tester.getTopLeft(find.text('RUNGS THAT WRITE IT')).dy;
      final card = tester.getTopLeft(keyed('rung:Gate_Extend_Cmd|')).dy;
      expect(holds, lessThan(rungs));
      expect(rungs, lessThan(card));

      // the frontier: tag, label, live value and kind of each place to check
      final input = keyed('frontier:Local:1:I.Data.7');
      expect(input, findsOneWidget);
      expect(
        find.descendant(of: input, matching: find.text('PHYSICAL INPUT')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: input, matching: find.text('OFF')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: input,
          matching: find.text('via Cycle_Step → Gate_Extended'),
        ),
        findsOneWidget,
      );
      final button = keyed('frontier:Machine_Start_PB');
      expect(
        find.descendant(
          of: button,
          matching: find.text('Start pushbutton on the main pedestal'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: button, matching: find.text('Machine_Start_PB')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: button,
          matching: find.text('SET OUTSIDE THE LADDER'),
        ),
        findsOneWidget,
      );
      // and the wording stays neutral: no single cause is named
      expect(find.textContaining('A tree, not a verdict'), findsOneWidget);
      expect(find.textContaining('root cause'), findsNothing);
      await unmount(tester);
    });

    testWidgets('a rung card says where it is and what it does', (
      tester,
    ) async {
      phone(tester);
      await tester.pumpWidget(screen());
      await tester.pump();

      final card = keyed('rung:Gate_Extend_Cmd|');
      expect(card, findsOneWidget);
      for (final text in [
        'MainProgram / MainRoutine · rung 8',
        'OTE(Gate_Extend_Cmd)',
        'sets it while powered',
        'NOT POWERED',
        '3 condition(s) not met',
      ]) {
        expect(
          find.descendant(of: card, matching: find.text(text)),
          findsOneWidget,
          reason: text,
        );
      }
      expect(
        find.descendant(
          of: card,
          matching: find.textContaining('commanded out'),
        ),
        findsOneWidget,
      );
      await unmount(tester);
    });

    testWidgets('conditions: series = all, parallel legs = any, with colours', (
      tester,
    ) async {
      phone(tester);
      await tester.pumpWidget(screen());
      await tester.pump();

      expect(find.text('all of these · none holds'), findsNothing);
      expect(find.text('all of these'), findsOneWidget);
      expect(find.text('any one of these · none holds'), findsOneWidget);

      // XIC(Conveyor_Running) holds the rung off: stop colour
      final held = gateLeaf(0);
      final heldValue = find.descendant(of: held, matching: find.text('OFF'));
      expect(colorOf(tester, heldValue), AppColors.red);
      expect(
        find.descendant(of: held, matching: find.text('needs ON')),
        findsOneWidget,
      );
      // XIC(Auto_Mode) is satisfied: run colour
      final met = gateLeaf(1);
      final metValue = find.descendant(of: met, matching: find.text('ON'));
      expect(colorOf(tester, metValue), AppColors.accent);
      // comparisons read in words: the step is 0, the leg needs = 1
      final compare = gateLeaf(2);
      expect(
        find.descendant(of: compare, matching: find.text('Cycle_Step')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: compare, matching: find.text('needs = 1')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: compare, matching: find.text('0')),
        findsOneWidget,
      );
      await unmount(tester);
    });

    testWidgets('a leaf with a nested explanation opens in place', (
      tester,
    ) async {
      phone(tester);
      await tester.pumpWidget(screen());
      await tester.pump();

      final leaf = gateLeaf(0);
      expect(find.text('Main conveyor running'), findsOneWidget); // the leaf
      expect(find.text('Machine_Start_PB'), findsOneWidget); // frontier only
      expect(find.text('MainProgram / MainRoutine · rung 1'), findsNothing);

      await tapRow(tester, leaf);
      await tester.pump();
      // the rung that writes the conveyor, one level down
      expect(find.text('MainProgram / MainRoutine · rung 1'), findsOneWidget);
      expect(find.text('Machine_Start_PB'), findsNWidgets(2)); // + the leaf
      // its own leaves are closed until tapped
      expect(
        find.text(
          'Nothing in the ladder writes it: an HMI, a pushbutton or a message does.',
        ),
        findsNothing,
      );

      // the start pushbutton leaf of that rung opens to the outside signal
      await tapRow(tester, keyed('leaf:', suffix: '|L0').last);
      await tester.pump();
      expect(
        find.text(
          'Nothing in the ladder writes it: an HMI, a pushbutton or a '
          'message does. (button)',
        ),
        findsOneWidget,
      );

      // tapping again closes it
      await tapRow(tester, leaf);
      await tester.pump();
      expect(find.text('MainProgram / MainRoutine · rung 1'), findsNothing);
      await unmount(tester);
    });

    testWidgets('a seal-in leaf says it refers back, not a new cause', (
      tester,
    ) async {
      phone(tester);
      await tester.pumpWidget(screen());
      await tester.pump();
      await tapRow(tester, gateLeaf(0));
      await tester.pump();
      // XIC(Conveyor_Running) inside the conveyor's own rung
      await tapRow(tester, keyed('leaf:', suffix: '|L1').first);
      await tester.pump();
      expect(
        find.textContaining('Refers back to a signal above'),
        findsOneWidget,
      );
      await unmount(tester);
    });

    testWidgets('tapping a leaf tag opens a new screen for that tag', (
      tester,
    ) async {
      phone(tester);
      final asked = <String>[];
      await tester.pumpWidget(screen(fetch: answering('off', asked)));
      await tester.pump();
      expect(asked, ['Gate_Extend_Cmd']);

      final leaf = gateLeaf(0);
      await tester.tap(
        find.descendant(of: leaf, matching: find.text('Conveyor_Running')),
      );
      await tester.pumpAndSettle();
      expect(asked, ['Gate_Extend_Cmd', 'Conveyor_Running']);
      expect(find.byType(LogicScreen, skipOffstage: false), findsNWidgets(2));
      await unmount(tester);
    });

    testWidgets('a frontier tag opens its own explanation', (tester) async {
      phone(tester);
      final asked = <String>[];
      await tester.pumpWidget(screen(fetch: answering('off', asked)));
      await tester.pump();
      await tester.tap(
        find.descendant(
          of: keyed('frontier:Machine_Start_PB'),
          matching: find.text('Machine_Start_PB'),
        ),
      );
      await tester.pumpAndSettle();
      expect(asked.last, 'Machine_Start_PB');
      await unmount(tester);
    });
  });

  testWidgets('an ON tag: lamp lit, title and the empty frontier say so', (
    tester,
  ) async {
    phone(tester);
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(screen(fetch: answering('on')));
    await tester.pump();

    expect(find.text('Why is it on?'), findsOneWidget);
    final state = find.byKey(const ValueKey('header-state'));
    expect(tester.widget<Text>(state).data, 'ON');
    expect(colorOf(tester, state), AppColors.accent);
    expect(find.bySemanticsLabel('on'), findsWidgets);
    expect(find.text('POWERED'), findsOneWidget);
    // nothing blocks it, and the section still comes first
    expect(
      find.textContaining('No blocking condition was found'),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(find.text('WHAT HOLDS IT')).dy,
      lessThan(tester.getTopLeft(keyed('rung:Gate_Extend_Cmd|')).dy),
    );
    semantics.dispose();
    await unmount(tester);
  });

  testWidgets('conditions that cannot be judged say "unknown" in warn colour', (
    tester,
  ) async {
    phone(tester);
    await tester.pumpWidget(screen(fetch: answering('unknown')));
    await tester.pump();

    expect(find.text('POWER UNKNOWN'), findsOneWidget);
    expect(find.text('4 cannot be judged'), findsOneWidget);
    final leaf = gateLeaf(0);
    final word = find.descendant(of: leaf, matching: find.text('unknown'));
    expect(word, findsOneWidget);
    expect(colorOf(tester, word), AppColors.amber);
    expect(
      colorOf(tester, find.byKey(const ValueKey('header-state'))),
      AppColors.amber,
    );
    await unmount(tester);
  });

  testWidgets('the alias is shown next to the address, not instead of it', (
    tester,
  ) async {
    phone(tester);
    await tester.pumpWidget(
      screen(fetch: answering('alias'), tag: 'Program:MainProgram.Local_Seal'),
    );
    await tester.pump();
    final row = keyed('frontier:Machine_Start_PB');
    expect(
      find.descendant(of: row, matching: find.text('Start_Alias')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.text('Machine_Start_PB')),
      findsOneWidget,
    );
    // a program-scoped tag keeps its full spelling in the header
    expect(find.text('Program:MainProgram.Local_Seal'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('no program on the device: the message and the upload hint', (
    tester,
  ) async {
    phone(tester);
    await tester.pumpWidget(screen(fetch: answering('unavailable')));
    await tester.pump();

    expect(
      find.textContaining('No PLC program on this device'),
      findsOneWidget,
    );
    expect(
      find.text(
        "Upload the controller's L5X export on the device: Diagnose → Ladder",
      ),
      findsOneWidget,
    );
    expect(find.text('WHAT HOLDS IT'), findsNothing);
    await unmount(tester);
  });

  group('errors', () {
    testWidgets('a network error shows the message and Retry', (tester) async {
      phone(tester);
      var calls = 0;
      await tester.pumpWidget(
        screen(
          fetch: (h, p, t, tag, {int depth = 6}) async {
            calls++;
            if (calls == 1) throw GatewayException('Cannot reach the device.');
            return LogicExplanation.fromJson(fixture('off'));
          },
          refresh: const Duration(hours: 1),
        ),
      );
      await tester.pump();
      expect(find.text('Could not load the explanation.'), findsOneWidget);
      expect(find.text('Cannot reach the device.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('WHAT HOLDS IT'), findsNothing);

      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump();
      expect(calls, 2);
      expect(find.text('Retry'), findsNothing);
      expect(find.text('WHAT HOLDS IT'), findsOneWidget);
      await unmount(tester);
    });

    testWidgets('401: the sign-in expired, offer to sign in again', (
      tester,
    ) async {
      phone(tester);
      await tester.runAsync(
        () => GatewaySessionStore().write(_target.serviceKey, _session),
      );
      await tester.pumpWidget(
        screen(
          fetch: (h, p, t, tag, {int depth = 6}) async =>
              throw GatewayAuthException(
                'The device rejected the sign-in.',
                status: 401,
              ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('Your sign-in to the device expired.'), findsOneWidget);
      expect(find.text('Sign in again'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      // the dead token is dropped like in the other gateway flows
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(await GatewaySessionStore().read(_target.serviceKey), isNull);
      });
      await unmount(tester);
    });

    testWidgets('401 stops the auto-refresh instead of hammering the device', (
      tester,
    ) async {
      phone(tester);
      var calls = 0;
      await tester.pumpWidget(
        screen(
          fetch: (h, p, t, tag, {int depth = 6}) async {
            calls++;
            throw GatewayAuthException('x', status: 401);
          },
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 10));
      expect(calls, 1);
      await unmount(tester);
    });

    testWidgets('a failed refresh keeps the last values and says so', (
      tester,
    ) async {
      phone(tester);
      var calls = 0;
      await tester.pumpWidget(
        screen(
          fetch: (h, p, t, tag, {int depth = 6}) async {
            calls++;
            if (calls == 2) throw GatewayException('Cannot reach the device.');
            return LogicExplanation.fromJson(fixture('off'));
          },
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(calls, 2);
      expect(find.textContaining('Could not refresh'), findsOneWidget);
      expect(find.text('WHAT HOLDS IT'), findsOneWidget);

      await tester.pump(const Duration(seconds: 2)); // recovers on its own
      expect(calls, 3);
      expect(find.textContaining('Could not refresh'), findsNothing);
      await unmount(tester);
    });
  });

  group('refresh', () {
    testWidgets('refreshes every two seconds', (tester) async {
      phone(tester);
      final asked = <String>[];
      await tester.pumpWidget(screen(fetch: answering('off', asked)));
      await tester.pump();
      expect(asked, hasLength(1));
      await tester.pump(const Duration(seconds: 2));
      expect(asked, hasLength(2));
      await tester.pump(const Duration(seconds: 2));
      expect(asked, hasLength(3));
      await unmount(tester);
    });

    testWidgets('one request in flight at most', (tester) async {
      phone(tester);
      var calls = 0;
      final first = Completer<LogicExplanation>();
      await tester.pumpWidget(
        screen(
          fetch: (h, p, t, tag, {int depth = 6}) {
            calls++;
            return calls == 1
                ? first.future
                : Future.value(LogicExplanation.fromJson(fixture('off')));
          },
        ),
      );
      await tester.pump(const Duration(seconds: 7)); // three ticks, one pending
      expect(calls, 1);
      first.complete(LogicExplanation.fromJson(fixture('off')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(calls, 2);
      await unmount(tester);
    });

    testWidgets('stops when the app is backgrounded, resumes with a refresh', (
      tester,
    ) async {
      phone(tester);
      final asked = <String>[];
      await tester.pumpWidget(screen(fetch: answering('off', asked)));
      await tester.pump();
      expect(asked, hasLength(1));

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 10));
      expect(asked, hasLength(1));

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(asked, hasLength(2));
      await tester.pump(const Duration(seconds: 2));
      expect(asked, hasLength(3));
      await unmount(tester);
    });

    testWidgets('stops on dispose', (tester) async {
      phone(tester);
      final asked = <String>[];
      await tester.pumpWidget(screen(fetch: answering('off', asked)));
      await tester.pump();
      await unmount(tester);
      await tester.pump(const Duration(seconds: 10));
      expect(asked, hasLength(1));
    });

    testWidgets('a screen opened on top pauses the one below', (tester) async {
      phone(tester);
      final asked = <String>[];
      await tester.pumpWidget(screen(fetch: answering('off', asked)));
      await tester.pump();
      await tester.tap(
        find.descendant(
          of: gateLeaf(0),
          matching: find.text('Conveyor_Running'),
        ),
      );
      await tester.pumpAndSettle();
      asked.clear();
      await tester.pump(const Duration(seconds: 6));
      expect(asked, isNotEmpty);
      expect(asked.every((t) => t == 'Conveyor_Running'), isTrue);
      await unmount(tester);
    });

    testWidgets('pull to refresh asks again at once', (tester) async {
      // the pull distance that arms the indicator scales with the height
      phone(tester);
      tester.view.physicalSize = const Size(420, 800);
      final asked = <String>[];
      await tester.pumpWidget(
        screen(
          fetch: answering('off', asked),
          refresh: const Duration(hours: 1),
        ),
      );
      await tester.pump();
      expect(asked, hasLength(1));
      await tester.fling(find.byType(ListView), const Offset(0, 300), 1000);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(asked, hasLength(2));
      await unmount(tester);
    });

    testWidgets('what was opened stays open across a refresh', (tester) async {
      phone(tester);
      final asked = <String>[];
      await tester.pumpWidget(screen(fetch: answering('off', asked)));
      await tester.pump();
      await tapRow(tester, gateLeaf(0));
      await tester.pump();
      expect(find.text('MainProgram / MainRoutine · rung 1'), findsOneWidget);

      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(asked, hasLength(2));
      expect(find.text('MainProgram / MainRoutine · rung 1'), findsOneWidget);
      await unmount(tester);
    });
  });
}
