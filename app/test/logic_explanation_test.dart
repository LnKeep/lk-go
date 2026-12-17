// The "Why is it off?" data layer: the tolerant parser against golden
// responses and fetchExplanation against an in-process fake gateway.
//
// The fixtures test/fixtures/logic_*.json are real answers of a LineKeeper
// device's GET /api/diagnose/explain, captured from the device. The device
// software is not part of this repository, so they are kept as fixtures.
//
// off          Gate_Extend_Cmd off; the conveyor behind it is off too, and
//              its start pushbutton is an outside signal (two levels deep,
//              a parallel branch, a seal-in loop, comparisons)
// on           the same gate while it is commanded out
// unknown      the device reads nothing: every condition is unknown
// alias        a tag whose input has an alias the program declares
// unavailable  no PLC program on the device
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/share/gateway_logic.dart';
import 'package:plc_dashboard/share/gateway_sync.dart';

Object? fixture(String name) =>
    jsonDecode(File('test/fixtures/logic_$name.json').readAsStringSync());

LogicExplanation parsed(String name) =>
    LogicExplanation.fromJson(fixture(name));

/// The first expanded node for [tag] anywhere below [node].
LogicNode? findNode(LogicNode node, String tag) {
  if (node.tag == tag && !node.isRef) return node;
  for (final w in node.writers) {
    final found = _inCond(w.cond, tag);
    if (found != null) return found;
  }
  return null;
}

LogicNode? _inCond(LogicCond? c, String tag) {
  switch (c) {
    case null:
    case LogicPass():
      return null;
    case LogicLeaf():
      for (final n in c.explain) {
        final found = findNode(n, tag);
        if (found != null) return found;
      }
      return null;
    case LogicAnd():
      for (final i in c.items) {
        final found = _inCond(i, tag);
        if (found != null) return found;
      }
      return null;
    case LogicOr():
      for (final l in c.legs) {
        final found = _inCond(l, tag);
        if (found != null) return found;
      }
      return null;
  }
}

Iterable<LogicLeaf> leavesOf(LogicCond? c) sync* {
  switch (c) {
    case null:
    case LogicPass():
      break;
    case LogicLeaf():
      yield c;
    case LogicAnd():
      for (final i in c.items) {
        yield* leavesOf(i);
      }
    case LogicOr():
      for (final l in c.legs) {
        yield* leavesOf(l);
      }
  }
}

/// A gateway that answers the explain endpoint with whatever the test
/// sets, and remembers what it was asked.
class _Device {
  _Device(this.server) {
    server.listen(_handle);
  }

  final HttpServer server;
  int get port => server.port;

  int status = 200;
  String body = '{}';
  final List<Uri> requests = [];
  final List<String?> auth = [];

  static Future<_Device> start() async =>
      _Device(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  Future<void> _handle(HttpRequest req) async {
    requests.add(req.uri);
    auth.add(req.headers.value('Authorization'));
    req.response.statusCode = status;
    req.response.headers.contentType = ContentType.json;
    req.response.write(body);
    await req.response.close();
  }

  Future<void> close() => server.close(force: true);
}

void main() {
  group('LogicExplanation.fromJson', () {
    test('OFF output: the tree goes two levels deep', () {
      final x = parsed('off');
      expect(x.available, isTrue);
      expect(x.tag, 'Gate_Extend_Cmd');
      expect(x.isLive, isTrue);
      expect(x.at, isNull);
      expect(x.assumedCurrent, isEmpty);
      expect(x.program!.sourceFile, 'emulator_gate.L5X');
      expect(x.program!.appliedAt, isNotEmpty);

      final root = x.tree!;
      expect(root.tag, 'Gate_Extend_Cmd');
      expect(root.value, 0);
      expect(root.kind, 'internal');
      expect(root.mode, 'off');
      expect(root.type, 'BOOL');
      expect(root.desc, 'Gate 2 extend command');

      final w = root.writers.single;
      expect(w.rung.ref, 'MainProgram/MainRoutine:8');
      expect(w.rung.program, 'MainProgram');
      expect(w.rung.routine, 'MainRoutine');
      expect(w.rung.number, 8);
      expect(w.rung.comment, contains('commanded out'));
      expect(w.op, 'OTE');
      expect(w.action, 'assign');
      expect(w.text, 'OTE(Gate_Extend_Cmd)');
      expect(w.power, isFalse);
      expect(w.active, isTrue);
      expect(w.relevant, isTrue);
      expect(w.blockingCount, 3);
      expect(w.unknownCount, 0);
      expect(w.satisfiedCount, 0);

      // series = AND; the last item is a parallel branch (OR)
      final and = w.cond as LogicAnd;
      expect(and.value, isFalse);
      expect(and.items, hasLength(3));
      final conveyor = and.items[0] as LogicLeaf;
      expect(conveyor.text, 'XIC(Conveyor_Running)');
      expect(conveyor.kind, 'contact');
      expect(conveyor.value, isFalse);
      expect(conveyor.negated, isFalse);
      expect(conveyor.operands.single.tag, 'Conveyor_Running');
      expect(conveyor.operands.single.value, 0);
      expect(conveyor.idx, 0);
      expect((and.items[1] as LogicLeaf).value, isTrue);
      final or = and.items[2] as LogicOr;
      expect(or.value, isFalse);
      final step = or.legs.first as LogicLeaf;
      expect(step.kind, 'compare');
      expect(step.op, 'EQU');
      expect(step.operands[0].kind, 'tag');
      expect(step.operands[0].tag, 'Cycle_Step');
      expect(step.operands[1].kind, 'literal');
      expect(step.operands[1].value, 1);

      // level 2: why is the conveyor off?
      final conveyorNode = conveyor.explain.single;
      expect(conveyorNode.tag, 'Conveyor_Running');
      expect(conveyorNode.mode, 'off');
      final seal = conveyorNode.writers.single;
      expect(seal.rung.number, 1);
      final sealAnd = seal.cond as LogicAnd;
      final branch = sealAnd.items.first as LogicOr;
      // XIC(Machine_Start_PB) | XIC(Conveyor_Running): the second is the
      // seal-in, which refers back to the node above
      final start = branch.legs[0] as LogicLeaf;
      final sealIn = branch.legs[1] as LogicLeaf;
      expect(start.value, isFalse);
      expect(sealIn.explain.single.isRef, isTrue);
      expect(sealIn.explain.single.isLoop, isTrue);
      // negated contacts are met when the tag is off
      final stop = sealAnd.items[1] as LogicLeaf;
      expect(stop.text, 'XIO(Machine_Stop_PB)');
      expect(stop.negated, isTrue);
      expect(stop.value, isTrue);
      expect(stop.operands.single.value, 0);

      // level 3: the start button is set from outside the ladder
      final pb = start.explain.single;
      expect(pb.tag, 'Machine_Start_PB');
      expect(pb.kind, 'external');
      expect(pb.stop, 'external');
      expect(pb.button, 'button');
      expect(pb.writers, isEmpty);

      // an input behind the sequencer step: stops at the wire
      final input = findNode(root, 'Local:1:I.Data.7')!;
      expect(input.kind, 'io_input');
      expect(input.stop, 'io_input');
      expect(input.type, isNull);
    });

    test('OFF output: the frontier lists what to check', () {
      final x = parsed('off');
      expect(x.frontier.map((f) => f.tag), [
        'Local:1:I.Data.7',
        'Machine_Start_PB',
      ]);
      final input = x.frontier[0];
      expect(input.kind, 'io_input');
      expect(input.value, 0);
      expect(input.stop, 'io_input');
      expect(input.unmapped, isFalse);
      expect(input.text, 'XIC(Local:1:I.Data.7)');
      expect(input.rung, 'MainProgram/Inputs:1');
      expect(input.via, ['Cycle_Step', 'Gate_Extended']);
      final button = x.frontier[1];
      expect(button.kind, 'external');
      expect(button.button, 'button');
      expect(button.via, ['Conveyor_Running']);
    });

    test('names: the description and the address, both', () {
      final x = parsed('off');
      expect(x.labels['Gate_Extend_Cmd'], 'Gate 2 extend command');
      final name = x.nameOf('Gate_Extend_Cmd');
      expect(name.address, 'Gate_Extend_Cmd');
      expect(name.label, 'Gate 2 extend command');
      expect(name.aliases, isEmpty);
      // a tag the device has no description for keeps just its address
      final bare = x.nameOf('Local:1:I.Data.7');
      expect(bare.address, 'Local:1:I.Data.7');
      expect(bare.label, isNull);
    });

    test('ON output: powered, nothing blocks, no frontier', () {
      final x = parsed('on');
      final root = x.tree!;
      expect(root.mode, 'on');
      expect(root.value, 1);
      expect(x.frontier, isEmpty);
      final w = root.writers.single;
      expect(w.power, isTrue);
      expect(w.blockingCount, 0);
      expect(w.satisfiedCount, 3);
      expect(w.cond!.value, isTrue);
      // every series item is met; inside the parallel branch one leg holds
      // and the other does not
      final and = w.cond as LogicAnd;
      expect(and.items.every((i) => i.value == true), isTrue);
      final branch = and.items.last as LogicOr;
      expect(branch.legs.map((l) => l.value), [true, false]);
      // the program and the snapshot disagree somewhere below
      final contradicted = findNode(root, 'Gate_Retracted')!;
      expect(contradicted.contradiction, contains('powered'));
      // a writer that does not explain the state is marked so
      final step = findNode(root, 'Cycle_Step')!;
      expect(step.writers.any((w) => !w.relevant), isTrue);
    });

    test('nothing read: every condition is unknown, not false', () {
      final x = parsed('unknown');
      final root = x.tree!;
      expect(root.value, isNull);
      final w = root.writers.single;
      expect(w.power, isNull);
      expect(w.blockingCount, 0);
      expect(w.unknownCount, 4);
      expect(w.cond!.value, isNull);
      final leaves = leavesOf(w.cond).toList();
      expect(leaves, isNotEmpty);
      expect(leaves.every((l) => l.value == null), isTrue);
      expect(leaves.first.operands.single.value, isNull);
      expect(x.frontier, isEmpty);
    });

    test('alias tags the program declares come next to the address', () {
      final x = parsed('alias');
      expect(x.tag, 'Program:MainProgram.Local_Seal');
      expect(x.tree!.value, isNull);
      expect(x.aliases['Machine_Start_PB']!.names, ['Start_Alias']);
      expect(
        x.aliases['Machine_Start_PB']!.desc,
        'Alias kept from the old panel program',
      );
      final name = x.nameOf('Machine_Start_PB');
      expect(name.address, 'Machine_Start_PB');
      expect(name.aliases, ['Start_Alias']);
      // the description of the tag wins over the alias's description
      expect(name.label, 'Start pushbutton on the main pedestal');
      // the node itself knows its aliases too
      final node = findNode(x.tree!, 'Machine_Start_PB')!;
      expect(node.aliases, ['Start_Alias']);
      expect(x.frontier.single.tag, 'Machine_Start_PB');
      expect(x.frontier.single.text, 'XIC(Start_Alias)');
    });

    test('no program on the device', () {
      final x = parsed('unavailable');
      expect(x.available, isFalse);
      expect(x.tag, 'Gate_Extend_Cmd');
      expect(x.message, contains('L5X'));
      expect(x.tree, isNull);
      expect(x.frontier, isEmpty);
      expect(x.labels, isEmpty);
    });

    test('missing keys never throw', () {
      final empty = LogicExplanation.fromJson(<String, Object?>{});
      expect(empty.available, isFalse);
      expect(empty.tag, '');
      expect(empty.message, '');
      expect(empty.tree, isNull);
      expect(empty.isLive, isTrue);

      final bare = LogicExplanation.fromJson({
        'available': true,
        'tree': {'tag': 'X'},
      });
      expect(bare.available, isTrue);
      final node = bare.tree!;
      expect(node.tag, 'X');
      expect(node.value, isNull);
      expect(node.kind, 'unknown');
      expect(node.writers, isEmpty);
      expect(node.isRef, isFalse);

      final writer = LogicNode.fromJson({
        'tag': 'Y',
        'writers': [<String, Object?>{}],
      }).writers.single;
      expect(writer.rung.ref, '');
      expect(writer.power, isNull);
      expect(writer.relevant, isTrue);
      expect(writer.cond, isNull);
    });

    test('unknown keys are ignored, malformed children are skipped', () {
      final x = LogicExplanation.fromJson({
        'available': true,
        'tag': 'Q',
        'a_future_key': {'anything': 1},
        'labels': {'Q': 'Quench', 'bad': 5},
        'aliases': {
          'Q': 'not a map',
          'R': {
            'names': ['R1', 7],
          },
        },
        'frontier': [
          'junk',
          3,
          {'tag': 'F', 'extra': true},
        ],
        'tree': {
          'tag': 'Q',
          'new_field': 1,
          'writers': [
            'junk',
            {
              'op': 'OTE',
              'rung': {'n': 3, 'routine': 'R'},
              'cond': {
                'k': 'and',
                'items': [
                  {'k': 'mystery'},
                  7,
                  {
                    'k': 'leaf',
                    'value': 'maybe',
                    'operands': [
                      'junk',
                      {'text': 'A', 'kind': 'tag'},
                    ],
                    'explain': [
                      4,
                      {'tag': 'A'},
                    ],
                  },
                ],
              },
            },
          ],
        },
      });
      expect(x.labels, {'Q': 'Quench'});
      expect(x.aliases.keys, ['R']);
      expect(x.aliases['R']!.names, ['R1']);
      expect(x.frontier.map((f) => f.tag), ['F']);
      final w = x.tree!.writers.single;
      expect(w.rung.number, 3);
      final and = w.cond as LogicAnd;
      expect(and.items, hasLength(1));
      final leaf = and.items.single as LogicLeaf;
      expect(leaf.value, isNull);
      expect(leaf.operands.single.text, 'A');
      expect(leaf.explain.single.tag, 'A');
    });

    test('a body that is not a JSON object is a format error', () {
      expect(
        () => LogicExplanation.fromJson([1, 2]),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => LogicExplanation.fromJson(null),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('fetchExplanation', () {
    late _Device device;

    setUp(() async => device = await _Device.start());
    tearDown(() => device.close());

    test(
      '200: asks for the tag with the token and parses the answer',
      () async {
        device.body = jsonEncode(fixture('off'));
        final x = await fetchExplanation(
          '127.0.0.1',
          device.port,
          'tok',
          'Program:MainProgram.Local_Seal',
        );
        expect(x.available, isTrue);
        expect(x.tree!.tag, 'Gate_Extend_Cmd');
        final uri = device.requests.single;
        expect(uri.path, '/api/diagnose/explain');
        expect(uri.queryParameters['tag'], 'Program:MainProgram.Local_Seal');
        expect(uri.queryParameters['depth'], '6');
        expect(device.auth.single, 'Bearer tok');
      },
    );

    test('depth is passed on and kept inside 1..6', () async {
      device.body = jsonEncode(fixture('off'));
      await fetchExplanation('127.0.0.1', device.port, 't', 'A', depth: 3);
      await fetchExplanation('127.0.0.1', device.port, 't', 'A', depth: 99);
      await fetchExplanation('127.0.0.1', device.port, 't', 'A', depth: 0);
      expect(device.requests.map((u) => u.queryParameters['depth']), [
        '3',
        '6',
        '1',
      ]);
    });

    test('a tag with spaces and brackets survives the query', () async {
      device.body = jsonEncode(fixture('off'));
      await fetchExplanation(
        '127.0.0.1',
        device.port,
        't',
        'Recipes[2].Fill T',
      );
      expect(
        device.requests.single.queryParameters['tag'],
        'Recipes[2].Fill T',
      );
    });

    test('available:false is an answer, not an error', () async {
      device.body = jsonEncode(fixture('unavailable'));
      final x = await fetchExplanation('127.0.0.1', device.port, 't', 'A');
      expect(x.available, isFalse);
      expect(x.message, contains('L5X'));
    });

    test('401 raises the auth error the other gateway flows know', () async {
      device.status = 401;
      device.body = '{"detail":"Unauthorized"}';
      await expectLater(
        fetchExplanation('127.0.0.1', device.port, 'old', 'A'),
        throwsA(
          isA<GatewayAuthException>().having((e) => e.status, 'status', 401),
        ),
      );
    });

    test('403 is an auth error with its own status', () async {
      device.status = 403;
      await expectLater(
        fetchExplanation('127.0.0.1', device.port, 't', 'A'),
        throwsA(
          isA<GatewayAuthException>().having((e) => e.status, 'status', 403),
        ),
      );
    });

    test('other errors carry the device message', () async {
      device.status = 422;
      device.body = '{"detail":"Bad tag"}';
      await expectLater(
        fetchExplanation('127.0.0.1', device.port, 't', 'A'),
        throwsA(
          isA<GatewayException>().having(
            (e) => e.message,
            'message',
            'Bad tag',
          ),
        ),
      );
    });

    test('an unreadable answer is a gateway error, not a crash', () async {
      device.body = '<html>captive portal</html>';
      await expectLater(
        fetchExplanation('127.0.0.1', device.port, 't', 'A'),
        throwsA(isA<GatewayException>()),
      );
      device.body = '';
      await expectLater(
        fetchExplanation('127.0.0.1', device.port, 't', 'A'),
        throwsA(isA<GatewayException>()),
      );
      device.body = '[1]';
      await expectLater(
        fetchExplanation('127.0.0.1', device.port, 't', 'A'),
        throwsA(isA<GatewayException>()),
      );
    });

    test('a device that is not there', () async {
      final port = device.port;
      await device.close();
      await expectLater(
        fetchExplanation('127.0.0.1', port, 't', 'A'),
        throwsA(
          isA<GatewayException>().having(
            (e) => e.message,
            'message',
            'Cannot reach the device.',
          ),
        ),
      );
      device = await _Device.start(); // for tearDown
    });
  });

  group('fetchGatewayTagNames', () {
    late _Device device;

    setUp(() async => device = await _Device.start());
    tearDown(() => device.close());

    test('names from the device tag list', () async {
      device.body = jsonEncode({
        'tags': [
          {'name': 'Conveyor_Running', 'type': 'BOOL'},
          {'name': 'Cycle_Step', 'type': 'DINT'},
          {'type': 'BOOL'},
          'junk',
        ],
        'count': 4,
      });
      final names = await fetchGatewayTagNames('127.0.0.1', device.port, 'tok');
      expect(names, ['Conveyor_Running', 'Cycle_Step']);
      expect(device.requests.single.path, '/api/tags/list');
      expect(device.auth.single, 'Bearer tok');
    });

    test('no PLC connection means no suggestions, not an error', () async {
      device.status = 400;
      device.body = '{"detail":"No PLC connection"}';
      expect(
        await fetchGatewayTagNames('127.0.0.1', device.port, 't'),
        isEmpty,
      );
    });

    test('a rejected sign-in is still an auth error', () async {
      device.status = 401;
      await expectLater(
        fetchGatewayTagNames('127.0.0.1', device.port, 't'),
        throwsA(isA<GatewayAuthException>()),
      );
    });
  });
}
