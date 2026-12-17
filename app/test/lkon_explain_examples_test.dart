// "Why is it off?" against what the real device sends: the four explain
// answers captured from the device's own app by its examples test
// (explain_tree, explain_no_program, explain_external_input,
// explain_unknown_tag in test/fixtures/lkgo_source_examples.json), not only
// the hand-made golden answers of test/fixtures/logic_*.json. Three layers:
// the parser on each captured body, the screen drawing each of them from an
// injected fetch, and the screen reading them through the authorised door
// of the LK On driver from a fake device that serves the captured answers.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/screens/logic_screen.dart';
import 'package:plc_dashboard/share/gateway_devices.dart';
import 'package:plc_dashboard/share/gateway_logic.dart';
import 'package:plc_dashboard/share/gateway_sync.dart';
import 'package:plc_dashboard/theme.dart';
import 'package:plc_dashboard/widgets/lkon_device_actions.dart';

import 'support/fake_lkon_device.dart';
import 'support/lkon_device_routes.dart';
import 'support/lkon_rig.dart';

/// The body of a captured answer.
Object? body(String key) =>
    (loadLkgoExamples()[key] as Map<String, dynamic>)['body'];

LogicExplanation parsed(String key) => LogicExplanation.fromJson(body(key));

/// The device's own message of a captured answer.
String messageOf(String key) =>
    (body(key) as Map<String, dynamic>)['message'] as String;

/// The first leaf of [cond] whose instruction text is [text].
LogicLeaf leafOf(LogicCond? cond, String text) {
  LogicLeaf? found;
  void walk(LogicCond? c) {
    switch (c) {
      case null || LogicPass():
        break;
      case LogicLeaf():
        if (c.text == text) found ??= c;
      case LogicAnd():
        c.items.forEach(walk);
      case LogicOr():
        c.legs.forEach(walk);
    }
  }

  walk(cond);
  return found!;
}

void main() {
  setUp(() => HttpOverrides.global = null);

  group('the parser on the captured bodies', () {
    test('explain_tree: the tree, the frontier, the names', () {
      final x = parsed('explain_tree');
      expect(x.available, true);
      expect(x.tag, 'Conveyor_Running');
      expect(x.isLive, true);
      expect(x.at, isNull);
      expect(x.assumedCurrent, isEmpty);
      expect(x.program?.sourceFile, 'emulator_demo.L5X');
      expect(x.program?.appliedAt, startsWith('2026-10-04'));

      final root = x.tree!;
      expect(root.tag, 'Conveyor_Running');
      expect(root.value, false);
      expect(root.kind, 'internal');
      expect(root.mode, 'off');
      expect(root.type, 'BOOL');
      expect(root.desc, 'Main conveyor run command');
      expect(root.writers, hasLength(1));

      final writer = root.writers.single;
      expect(writer.op, 'OTE');
      expect(writer.text, 'OTE(Conveyor_Running)');
      expect(writer.idx, 4);
      expect(writer.power, false);
      expect(writer.active, true);
      expect(writer.relevant, true);
      expect(writer.rung.ref, 'MainProgram/MainRoutine:0');
      expect(writer.rung.number, 0);
      expect(writer.rung.comment, startsWith('Start / seal-in circuit.'));
      expect(writer.blockingCount, 3);

      // Series is AND, the parallel leg is OR, in the rung's own order.
      final cond = writer.cond;
      expect(cond, isA<LogicAnd>());
      final items = (cond as LogicAnd).items;
      expect(items, hasLength(3));
      expect(items[1], isA<LogicOr>());
      expect((items[1] as LogicOr).legs, hasLength(2));

      final start = leafOf(cond, 'XIC(Machine_Start_PB)');
      expect(start.value, false);
      expect(start.negated, false);
      final startNode = start.explain.single;
      expect(startNode.kind, 'external');
      expect(startNode.stop, 'external');
      expect(startNode.button, 'button');
      expect(startNode.aliases, ['Start_Alias']);
      expect(startNode.desc, 'Start pushbutton on the main pedestal');

      final stop = leafOf(cond, 'XIO(Machine_Stop_PB)');
      expect(stop.negated, true);
      expect(stop.value, true);
      expect(stop.explain, isEmpty);

      // The seal-in points back at its own ancestor.
      final seal = leafOf(cond, 'XIC(Conveyor_Running)').explain.single;
      expect(seal.isRef, true);
      expect(seal.isLoop, true);

      // The program scope of a controller tag, cut off by the depth.
      final local = leafOf(cond, 'XIC(Local_Seal)');
      expect(local.operands.single.tag, 'Program:MainProgram.Local_Seal');
      expect(local.operands.single.value, isNull);
      expect(local.explain.single.stop, 'depth');

      // The frontier is what a person can go and check, in the device's
      // order; its values keep "unknown" apart from OFF.
      expect(x.frontier.map((f) => f.tag), [
        'Program:MainProgram.Local_Seal',
        'Machine_Start_PB',
      ]);
      expect(x.frontier[0].kind, 'internal');
      expect(x.frontier[0].value, isNull);
      expect(x.frontier[0].stop, 'depth');
      expect(x.frontier[1].kind, 'external');
      expect(x.frontier[1].value, false);
      expect(x.frontier[1].button, 'button');
      expect(x.frontier[1].rung, 'MainProgram/MainRoutine:0');
      expect(x.frontier[1].unmapped, false);

      final name = x.nameOf('Machine_Start_PB');
      expect(name.address, 'Machine_Start_PB');
      expect(name.label, 'Start pushbutton on the main pedestal');
      expect(name.aliases, ['Start_Alias']);
      expect(
        x.nameOf('Program:MainProgram.Local_Seal').label,
        'Seal-in bit local to MainProgram',
      );
      expect(x.nameOf('Program:MainProgram.Local_Seal').aliases, isEmpty);
    });

    test('explain_no_program: nothing to explain, the device says what', () {
      final x = parsed('explain_no_program');
      expect(x.available, false);
      expect(x.tag, 'Conveyor_Running');
      expect(x.message, messageOf('explain_no_program'));
      expect(x.message, startsWith('No PLC program on this device.'));
      expect(x.tree, isNull);
      expect(x.program, isNull);
      expect(x.frontier, isEmpty);
    });

    test('explain_external_input: one node, the program\'s alias names', () {
      final x = parsed('explain_external_input');
      expect(x.available, true);
      final root = x.tree!;
      expect(root.tag, 'Machine_Start_PB');
      expect(root.kind, 'external');
      expect(root.stop, 'external');
      expect(root.button, 'button');
      expect(root.value, false);
      expect(root.writers, isEmpty);
      expect(root.aliases, ['Start_Alias']);
      expect(x.frontier, isEmpty);
      expect(x.aliases['Machine_Start_PB']?.names, ['Start_Alias']);
      expect(
        x.aliases['Machine_Start_PB']?.desc,
        'Alias kept from the old panel program',
      );
      // The label wins over the alias description, the alias stays.
      final name = x.nameOf('Machine_Start_PB', node: root);
      expect(name.label, 'Start pushbutton on the main pedestal');
      expect(name.aliases, ['Start_Alias']);
    });

    test('explain_unknown_tag: available, one node, no writer', () {
      final x = parsed('explain_unknown_tag');
      expect(x.available, true);
      expect(x.tag, 'Nope_Tag');
      final root = x.tree!;
      expect(root.kind, 'unknown');
      expect(root.value, isNull);
      expect(root.stop, 'no_writer');
      expect(root.writers, isEmpty);
      expect(root.desc, isNull);
      expect(x.frontier, isEmpty);
      expect(x.labels, isEmpty);
      expect(x.aliases, isEmpty);
      final name = x.nameOf('Nope_Tag', node: root);
      expect(name.label, isNull);
      expect(name.aliases, isEmpty);
    });
  });

  group('the screen on the captured answers', () {
    final target = GatewayTarget.manual(host: '127.0.0.1', port: 5000);
    final session = GatewaySession(token: 'tok', role: 'viewer');

    Future<void> show(WidgetTester tester, String key, String tag) async {
      tester.view.physicalSize = const Size(420, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: LogicScreen(
            target: target,
            session: session,
            tag: tag,
            fetch: (host, port, token, tag, {int depth = 6}) async =>
                parsed(key),
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> unmount(WidgetTester tester) =>
        tester.pumpWidget(const SizedBox.shrink());

    Finder row(String tag) => find.byKey(ValueKey('frontier:$tag'));

    String headerState(WidgetTester tester) =>
        tester.widget<Text>(find.byKey(const ValueKey('header-state'))).data!;

    testWidgets('explain_tree: the frontier is on top, with names and values', (
      tester,
    ) async {
      await show(tester, 'explain_tree', 'Conveyor_Running');

      expect(find.text('Why is it off?'), findsOneWidget);
      // Header: the description beside the address, never instead of it
      // (the seal-in row below repeats the description).
      expect(find.text('Main conveyor run command'), findsWidgets);
      expect(find.text('Conveyor_Running'), findsWidgets);
      expect(headerState(tester), 'OFF');
      expect(find.text('LIVE VALUES'), findsOneWidget);
      expect(
        find.text('Program emulator_demo.L5X · stored 2026-10-04'),
        findsOneWidget,
      );

      // What holds it comes before the rungs that write it.
      final holds = tester.getTopLeft(find.text('WHAT HOLDS IT')).dy;
      final rungs = tester.getTopLeft(find.text('RUNGS THAT WRITE IT')).dy;
      expect(holds, lessThan(rungs));
      final seal = row('Program:MainProgram.Local_Seal');
      final start = row('Machine_Start_PB');
      expect(seal, findsOneWidget);
      expect(start, findsOneWidget);
      expect(tester.getTopLeft(seal).dy, lessThan(tester.getTopLeft(start).dy));
      expect(tester.getTopLeft(start).dy, lessThan(rungs));

      // The pushbutton: label, the program's alias, address, kind, value.
      Finder inStart(Finder f) => find.descendant(of: start, matching: f);
      expect(
        inStart(find.text('Start pushbutton on the main pedestal')),
        findsOneWidget,
      );
      expect(inStart(find.text('Start_Alias')), findsOneWidget);
      expect(inStart(find.text('Machine_Start_PB')), findsOneWidget);
      expect(inStart(find.text('SET OUTSIDE THE LADDER')), findsOneWidget);
      expect(
        inStart(find.text('Set outside the ladder (button).')),
        findsOneWidget,
      );
      expect(inStart(find.text('OFF')), findsOneWidget);

      // The local bit: its label, and "unknown", not OFF: the device does
      // not read it.
      Finder inSeal(Finder f) => find.descendant(of: seal, matching: f);
      expect(
        inSeal(find.text('Seal-in bit local to MainProgram')),
        findsOneWidget,
      );
      expect(
        inSeal(find.text('Program:MainProgram.Local_Seal')),
        findsOneWidget,
      );
      expect(inSeal(find.text('unknown')), findsOneWidget);
      expect(inSeal(find.text('OFF')), findsNothing);

      // The rung that writes it, with the program's own comment.
      expect(
        find.byKey(
          const ValueKey('rung:Conveyor_Running|MainProgram/MainRoutine:0#4'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Start / seal-in circuit.'), findsWidgets);
      await unmount(tester);
    });

    testWidgets('explain_no_program: the device\'s text and the hint', (
      tester,
    ) async {
      await show(tester, 'explain_no_program', 'Conveyor_Running');

      expect(find.text(messageOf('explain_no_program')), findsOneWidget);
      expect(find.text('Conveyor_Running'), findsOneWidget);
      expect(
        find.text(
          "Upload the controller's L5X export on the device: Diagnose → Ladder",
        ),
        findsOneWidget,
      );
      expect(find.text('WHAT HOLDS IT'), findsNothing);
      expect(find.text('RUNGS THAT WRITE IT'), findsNothing);
      await unmount(tester);
    });

    testWidgets('explain_external_input: a physical input stops there', (
      tester,
    ) async {
      await show(tester, 'explain_external_input', 'Machine_Start_PB');

      expect(
        find.text('Start pushbutton on the main pedestal'),
        findsOneWidget,
      );
      expect(find.text('Start_Alias'), findsOneWidget);
      expect(find.text('Machine_Start_PB'), findsOneWidget);
      expect(headerState(tester), 'OFF');
      expect(find.text('SET OUTSIDE THE LADDER'), findsOneWidget);
      // No rung writes it: the screen says where it stops, and why.
      expect(row('Machine_Start_PB'), findsNothing);
      expect(find.text('WHERE IT STOPS'), findsOneWidget);
      expect(find.text('RUNGS THAT WRITE IT'), findsNothing);
      expect(
        find.text(
          'Nothing in the ladder writes it: an HMI, a pushbutton or a '
          'message does. (button)',
        ),
        findsOneWidget,
      );
      await unmount(tester);
    });

    testWidgets('explain_unknown_tag: a name the program never mentions', (
      tester,
    ) async {
      await show(tester, 'explain_unknown_tag', 'Nope_Tag');

      expect(find.text('Nope_Tag'), findsOneWidget);
      expect(headerState(tester), 'unknown');
      expect(find.text('NOT IN THE PROGRAM EXPORT'), findsOneWidget);
      expect(find.text('WHERE IT STOPS'), findsOneWidget);
      expect(find.text('Nothing in the program writes it.'), findsOneWidget);
      expect(find.text('RUNGS THAT WRITE IT'), findsNothing);
      await unmount(tester);
    });
  });

  group('through the authorised door', () {
    /// A screen with one button that opens "Why is it off?" for [tag] the
    /// way the app's menus do: through the driver's authorised door.
    Future<LkOnRig> openWhy(
      WidgetTester tester,
      String tag, {
      void Function(FakeLkOnDevice dev)? configure,
    }) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        configure: configure ?? installExplainRoutes,
      );
      await tester.pumpWidget(
        rig.screen(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () =>
                    openWhyIsItOff(context, rig.state, rig.plcId, tag),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await frames(tester);
      return rig;
    }

    Iterable<FakeRequest> asked(LkOnRig rig) =>
        rig.dev.requests.where((r) => r.path == '/api/diagnose/explain');

    testWidgets('the tree is read with the viewer token; a leaf opens its own '
        'explanation', (tester) async {
      final rig = await openWhy(tester, 'Conveyor_Running');
      final screen = tester.widget<LogicScreen>(find.byType(LogicScreen));
      expect(screen.session.token, isEmpty, reason: 'no token reaches it');

      await networkUntilFound(
        tester,
        find.byKey(const ValueKey('frontier:Machine_Start_PB')),
        reason: 'the captured tree',
      );
      expect(find.text('Main conveyor run command'), findsWidgets);
      expect(find.text('Start_Alias'), findsWidgets);
      expect(find.text('WHAT HOLDS IT'), findsOneWidget);
      // What the device was asked: this tag, the screen's own depth, and
      // the viewer's token in the header.
      final first = asked(rig).first;
      expect(first.method, 'GET');
      expect(first.query, {'tag': 'Conveyor_Running', 'depth': '6'});
      expect(first.token, rig.dev.validToken);

      // The pushbutton's own screen asks for it and gets its captured
      // answer: one node, where it stops.
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('frontier:Machine_Start_PB')),
          matching: find.text('Machine_Start_PB'),
        ),
      );
      await frames(tester);
      await networkUntilFound(tester, find.text('WHERE IT STOPS'));
      expect(asked(rig).any((r) => r.query['tag'] == 'Machine_Start_PB'), true);
      expect(asked(rig).every((r) => r.token == rig.dev.validToken), true);
      expect(
        find.text(
          'Nothing in the ladder writes it: an HMI, a pushbutton or a '
          'message does. (button)',
        ),
        findsOneWidget,
      );

      await tester.pageBack();
      await frames(tester);
      await tester.pageBack();
      await frames(tester);
      await rig.close(tester);
    });

    testWidgets('a device with no program says so, in its own words', (
      tester,
    ) async {
      final rig = await openWhy(
        tester,
        'Conveyor_Running',
        configure: (dev) => installExplainRoutes(
          dev,
          byTag: const {},
          otherwise: 'explain_no_program',
        ),
      );
      await networkUntilFound(
        tester,
        find.text(messageOf('explain_no_program')),
        reason: 'the no-program message',
      );
      expect(
        find.text(
          "Upload the controller's L5X export on the device: Diagnose → Ladder",
        ),
        findsOneWidget,
      );
      expect(find.text('WHAT HOLDS IT'), findsNothing);

      await tester.pageBack();
      await frames(tester);
      await rig.close(tester);
    });

    testWidgets('a tag the program does not mention stops at "no writer"', (
      tester,
    ) async {
      final rig = await openWhy(tester, 'Nope_Tag');
      await networkUntilFound(
        tester,
        find.text('Nothing in the program writes it.'),
        reason: 'the unknown-tag answer',
      );
      expect(asked(rig).first.query, {'tag': 'Nope_Tag', 'depth': '6'});
      expect(find.text('NOT IN THE PROGRAM EXPORT'), findsOneWidget);

      await tester.pageBack();
      await frames(tester);
      await rig.close(tester);
    });
  });
}
