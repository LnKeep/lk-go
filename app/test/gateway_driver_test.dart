// GatewayDriver — the LK On data source — against a fake device.
//
// The fake answers from test/fixtures/lkgo_source_examples.json, a copy of
// the device's published examples (lkgo_source_examples.json). Contract:
// lk-on/docs/LKGO_SOURCE_CONTRACT.md §3, §4, §5, §7, §14 A1/A5.
// Replies the examples do not cover (a whole number typed REAL, a string,
// the no_value / unsupported_value errors) are built inline and marked so.
import 'dart:io';

import 'package:eip_client/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/driver/gateway_driver.dart';
import 'package:plc_dashboard/share/gateway_errors.dart';
import 'package:plc_dashboard/share/gateway_remote.dart';
import 'package:plc_dashboard/share/gateway_sync.dart';

import 'support/fake_lkon_device.dart';

/// The tree as text, one tag per line, members indented. Bit children of
/// integers collapse into "[bits N]" — they are generated, not listed.
List<String> outline(List<TagInfo> tags, [int depth = 0]) {
  final lines = <String>[];
  for (final tag in tags) {
    final bits =
        tag.members.isNotEmpty &&
        tag.members.every(
          (m) => m.typeName == 'BOOL' && m.name.startsWith('${tag.name}.'),
        ) &&
        TagInfo.integerBitWidths.containsKey(tag.typeName);
    lines.add(
      '${'  ' * depth}${tag.name} : ${tag.typeName}'
      '${tag.dimensions > 0 ? ' dim=${tag.dimensions}' : ''}'
      '${tag.isStructure ? ' struct' : ''}'
      '${bits ? ' [bits ${tag.members.length}]' : ''}',
    );
    if (!bits) lines.addAll(outline(tag.members, depth + 1));
  }
  return lines;
}

void main() {
  late FakeLkOnDevice dev;

  setUp(() async => dev = await FakeLkOnDevice.start());
  tearDown(() => dev.close());

  /// A driver whose session store is a single viewer session.
  GatewayDriver driver({
    String? key,
    GatewaySession? session,
    List<String>? lookups,
    int? port,
    Duration loadingRetry = const Duration(milliseconds: 10),
    // Generous on purpose: the retry tests must not depend on how fast a
    // loaded machine answers. Only the "never clears" test shortens it.
    Duration loadingTimeout = const Duration(seconds: 30),
  }) {
    final stored =
        session ?? GatewaySession(token: dev.validToken, role: 'viewer');
    return GatewayDriver(
      '127.0.0.1',
      port: port ?? dev.port,
      gatewayKey: key ?? 'device:${dev.deviceId}',
      sessionLookup: (k) async {
        lookups?.add(k);
        return k == 'device:${dev.deviceId}' ? stored : null;
      },
      loadingRetry: loadingRetry,
      loadingTimeout: loadingTimeout,
    );
  }

  Future<GatewayDriver> connected({
    Duration loadingTimeout = const Duration(seconds: 30),
  }) async {
    final d = driver(loadingTimeout: loadingTimeout);
    await d.connect();
    return d;
  }

  group('connect', () {
    test(
      'health, then the session check; read-only and never writes',
      () async {
        final d = driver();
        expect(d.isConnected, false);
        await d.connect();

        expect(d.isConnected, true);
        expect(d.isReadOnly, true);
        expect(d.deviceId, dev.deviceId);
        expect(d.plcStatus, 'emulator');
        expect(d.role, 'viewer'); // from auth_check_viewer
        expect(d.sessionKey, 'device:${dev.deviceId}');
        expect(dev.requests.map((r) => '${r.method} ${r.path}').toList(), [
          'GET /api/health',
          'GET /api/auth/check',
        ]);
        // health is public; the check carries the stored token
        expect(dev.requests[0].token, isNull);
        expect(dev.requests[1].token, dev.validToken);

        // A device without /api/remote/state (release 1, a 404 here) is
        // view only: nothing is written, nothing is even sent.
        expect(await d.remoteState(), isNull);
        expect(d.remoteSupported, false);
        await expectLater(
          d.write('Line_Speed', 1),
          throwsA(
            isA<UnsupportedError>().having(
              (e) => e.message,
              'message',
              RemoteCaptions.updateDevice,
            ),
          ),
        );
        expect(d.isReadOnly, true);
        expect(dev.requests.where((r) => r.method == 'POST'), isEmpty);

        await d.disconnect();
        expect(d.isConnected, false);
      },
    );

    test('a connection without a key derives it from device_id', () async {
      final lookups = <String>[];
      final d = GatewayDriver(
        '127.0.0.1',
        port: dev.port,
        sessionLookup: (k) async {
          lookups.add(k);
          return GatewaySession(token: dev.validToken, role: 'viewer');
        },
      );
      await d.connect();
      expect(lookups, ['device:${dev.deviceId}']);
      expect(d.isConnected, true);
    });

    test('health without device_id asks to update LK On', () async {
      dev.removeDeviceId();
      final lookups = <String>[];
      final d = driver(lookups: lookups);
      await expectLater(
        d.connect(),
        throwsA(
          isA<GatewayException>().having(
            (e) => e.message,
            'message',
            'Update LK On to use it as a data source.',
          ),
        ),
      );
      expect(d.isConnected, false);
      expect(lookups, isEmpty, reason: 'no token is looked up or sent');
      expect(dev.count('GET', '/api/auth/check'), 0);
    });

    test('no stored session: 401 asking to sign in, no token sent', () async {
      final d = GatewayDriver(
        '127.0.0.1',
        port: dev.port,
        gatewayKey: 'device:${dev.deviceId}',
        sessionLookup: (_) async => null,
      );
      await expectLater(
        d.connect(),
        throwsA(
          isA<GatewayAuthException>()
              .having((e) => e.status, 'status', 401)
              .having((e) => e.message, 'message', contains('Sign in')),
        ),
      );
      expect(needsGatewaySignIn(GatewayAuthException('x', status: 401)), true);
      expect(needsGatewaySignIn(GatewayAuthException('x', status: 403)), false);
      expect(d.isConnected, false);
      expect(dev.count('GET', '/api/auth/check'), 0);
    });

    test(
      'a refused token is a 401 and leaves the driver disconnected',
      () async {
        final d = driver(
          session: GatewaySession(token: 'stale', role: 'viewer'),
        );
        await expectLater(
          d.connect(),
          throwsA(
            isA<GatewayAuthException>().having((e) => e.status, 'status', 401),
          ),
        );
        expect(d.isConnected, false);
      },
    );

    test('another device at the address never gets the token', () async {
      final lookups = <String>[];
      final d = driver(key: 'device:someone-else', lookups: lookups);
      await expectLater(
        d.connect(),
        throwsA(
          isA<GatewayException>().having(
            (e) => e.message,
            'message',
            contains('different LineKeeper device'),
          ),
        ),
      );
      expect(lookups, isEmpty);
      expect(dev.count('GET', '/api/auth/check'), 0);
    });

    test('an unreachable device is a GatewayException', () async {
      final spare = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final closedPort = spare.port;
      await spare.close();
      final d = driver(port: closedPort);
      await expectLater(d.connect(), throwsA(isA<GatewayException>()));
    });
  });

  group('browse', () {
    test('tree from browse_tags + io_modules (golden)', () async {
      final tree = await (await connected()).browse();

      expect(outline(tree), [
        'EMU_BOOL : BOOL',
        'Machine_Start_PB : BOOL',
        'Machine_Stop_PB : BOOL',
        'Conveyor_Running : BOOL',
        'Drive_Fault : BOOL',
        'Auto_Mode : BOOL',
        'Gate_Extend_Cmd : BOOL',
        'Gate_Extended : BOOL',
        'Gate_Retracted : BOOL',
        'PE_Bottle_Present : BOOL',
        'EMU_DINT : DINT [bits 32]',
        'Drive_Fault_Code : DINT [bits 32]',
        'Cycle_Step : DINT [bits 32]',
        'Prog_No : DINT [bits 32]',
        'Prog_Last : DINT [bits 32]',
        'EMU_REAL : REAL',
        'Line_Speed : REAL',
        'Step_Timers : TIMER dim=1 struct',
        '  Step_Timers[0] : TIMER struct',
        '    Step_Timers[0].PRE : DINT [bits 32]',
        '    Step_Timers[0].ACC : DINT [bits 32]',
        '    Step_Timers[0].EN : BOOL',
        '    Step_Timers[0].TT : BOOL',
        '    Step_Timers[0].DN : BOOL',
        '  Step_Timers[1] : TIMER struct',
        '    Step_Timers[1].PRE : DINT [bits 32]',
        '    Step_Timers[1].ACC : DINT [bits 32]',
        '    Step_Timers[1].EN : BOOL',
        '    Step_Timers[1].TT : BOOL',
        '    Step_Timers[1].DN : BOOL',
        'Recipes : RECIPE dim=1 struct',
        '  Recipes[0] : RECIPE struct',
        '    Recipes[0].Extend_ms : DINT [bits 32]',
        '    Recipes[0].Dwell_ms : DINT [bits 32]',
        '  Recipes[1] : RECIPE struct',
        '    Recipes[1].Extend_ms : DINT [bits 32]',
        '    Recipes[1].Dwell_ms : DINT [bits 32]',
        '  Recipes[2] : RECIPE struct',
        '    Recipes[2].Extend_ms : DINT [bits 32]',
        '    Recipes[2].Dwell_ms : DINT [bits 32]',
        // The IO category is skipped; /api/io gives one node per module.
        'Local:1 : AB:1756_IB16:I:0 struct',
        '  Local:1:I.Data.0 : BOOL',
        '  Local:1:I.Data.1 : BOOL',
        '  Local:1:I.Data.2 : BOOL',
        '  Local:1:I.Data.3 : BOOL',
        'Local:2 : AB:1756_OB16:O:0 struct',
        '  Local:2:O.Data.0 : BOOL',
        '  Local:2:O.Data.1 : BOOL',
        '  Local:2:O.Data.2 : BOOL',
        '  Local:2:O.Data.3 : BOOL',
      ]);
      expect(
        tree.where(
          (t) => t.name.startsWith('Local:1:I:') || t.name == 'Local:1:I',
        ),
        isEmpty,
        reason: 'the raw IO category entries are not listed',
      );
    });

    test('integer bits are addressable as Tag.N', () async {
      final tree = await (await connected()).browse();
      final dint = tree.firstWhere((t) => t.name == 'EMU_DINT');
      expect(dint.members.map((m) => m.name).take(3), [
        'EMU_DINT.0',
        'EMU_DINT.1',
        'EMU_DINT.2',
      ]);
      expect(dint.members.every((m) => m.typeName == 'BOOL'), true);
    });

    test('structure categories without fields stay empty structures', () {
      final tree = GatewayDriver.buildTagTree({
        'tags': {
          'UDT': [
            {'name': 'Big_UDT', 'type': 'FEEDER', 'value': 'N/A'},
          ],
          'TIMER': [
            {'name': 'Cut_Timer', 'type': 'TIMER', 'value': 'N/A'},
          ],
          'MODULE': [
            {'name': 'Local:3', 'type': 'AB:1756_IF8:I:0'},
          ],
          'DINT_ARRAY': [
            {
              'name': 'Counts',
              'type': 'DINT',
              'is_array': true,
              'elements': [
                {'name': 'Counts[0]', 'type': 'DINT', 'value': '3'},
              ],
            },
          ],
        },
      }, const []);
      expect(outline(tree), [
        'Big_UDT : FEEDER struct',
        'Cut_Timer : TIMER struct',
        // a scalar array is not a structure; its elements keep their bits
        'Counts : DINT dim=1',
        '  Counts[0] : DINT [bits 32]',
      ]);
    });

    test('analog channels of a module become REAL members', () {
      final tree = GatewayDriver.buildTagTree(
        const {'tags': {}},
        [
          {
            'name': 'Local:4',
            'input_type': 'AB:1756_IF8:I:0',
            'inputs': [],
            'outputs': [],
            'analog_inputs': [
              {'channel': 0, 'tag': 'Local:4:I.Ch0Data', 'value': 1.5},
            ],
            'analog_outputs': [
              {'channel': 0, 'tag': 'Local:4:O.Ch0Data', 'value': 0},
            ],
          },
        ],
      );
      expect(outline(tree), [
        'Local:4 : AB:1756_IF8:I:0 struct',
        '  Local:4:I.Ch0Data : REAL',
        '  Local:4:O.Ch0Data : REAL',
      ]);
    });

    test('400 says the device has no PLC', () async {
      dev.routes['GET /api/tags'] = (_) => dev.example('browse_tags_no_plc');
      await expectLater(
        (await connected()).browse(),
        throwsA(
          isA<GatewayException>().having(
            (e) => e.message,
            'message',
            'The device is not connected to a PLC.',
          ),
        ),
      );
    });

    test('503 "Loading data…" is retried until the tags arrive', () async {
      var calls = 0;
      dev.routes['GET /api/tags'] = dev.authed(
        (_) => ++calls < 3
            ? dev.example('browse_tags_loading')
            : dev.example('browse_tags'),
      );
      final tree = await (await connected()).browse();
      expect(calls, 3);
      expect(tree, isNotEmpty);
    });

    test('503 that never clears gives up with the device text', () async {
      dev.routes['GET /api/tags'] = dev.authed(
        (_) => dev.example('browse_tags_loading'),
      );
      await expectLater(
        (await connected(
          loadingTimeout: const Duration(milliseconds: 120),
        )).browse(),
        throwsA(
          isA<GatewayException>().having(
            (e) => e.message,
            'message',
            'Loading data…',
          ),
        ),
      );
      // How many tries fit into the short deadline depends on how fast the
      // machine is; the retrying itself is pinned by the test above.
      expect(dev.count('GET', '/api/tags'), greaterThanOrEqualTo(1));
    });

    test('a device without an I/O list still browses its tags', () async {
      dev.routes['GET /api/io'] = dev.authed(
        (_) => FakeReply(503, {'detail': 'Loading data…'}),
      );
      final tree = await (await connected()).browse();
      expect(tree.any((t) => t.name == 'Line_Speed'), true);
      expect(tree.any((t) => t.name.startsWith('Local:')), false);
    });
  });

  group('readMany', () {
    test(
      'types the example read (BOOL, REAL, DINT, derived bit, I/O)',
      () async {
        final d = await connected();
        final asked = (dev.examples['read']['request']['body']['tags'] as List)
            .cast<String>();
        final entries = await d.readMany(asked);

        expect(entries.map((e) => e.address).toList(), asked);
        Object? v(int i) => entries[i].value!.value;
        String t(int i) => entries[i].value!.typeName;

        expect(v(0), 47.5);
        expect(v(0), isA<double>());
        expect(t(0), 'REAL');
        expect(v(1), true);
        expect(t(1), 'BOOL');
        expect(v(2), 500);
        expect(v(2), isA<int>());
        expect(t(2), 'DINT');
        expect(v(3), true); // EMU_DINT.1, a derived bit
        expect(t(3), 'BOOL');
        expect(v(4), true); // Local:1:I.Data.3
        expect(entries[0].value!.address, 'Line_Speed');
        expect(entries[0].value!.raw, isEmpty);

        expect(entries[5].isOk, false);
        expect(entries[5].error, isA<GatewayTagError>());
        expect((entries[5].error! as GatewayTagError).code, 'not_polled');
        expect((entries[6].error! as GatewayTagError).code, 'unknown_tag');

        expect(d.readStatus, 'emulator');
        expect(d.readAgeMs, 63);
        expect(dev.requests.last.token, dev.validToken);
        expect(dev.requests.last.body, {'tags': asked});
      },
    );

    test('whole numbers typed REAL become doubles; strings pass', () async {
      // Inline reply (the examples hold no whole-number REAL or STRING).
      dev.routes['POST /api/read'] = dev.authed(
        (_) => FakeReply(200, {
          'status': 'online',
          'age_ms': 12,
          'values': [
            {'tag': 'a', 'type': 'REAL', 'value': 48},
            {'tag': 'b', 'type': 'REAL', 'value': 47.5},
            {'tag': 'c', 'type': 'DINT', 'value': -7},
            {'tag': 'd', 'type': 'BOOL', 'value': false},
            {'tag': 'e', 'type': 'STRING', 'value': 'RUN'},
            {'tag': 'f', 'type': 'BOOL', 'value': 1},
          ],
        }),
      );
      final entries = await (await connected()).readMany([
        'a',
        'b',
        'c',
        'd',
        'e',
        'f',
      ]);
      final values = [for (final e in entries) e.value!.value];
      expect(values, [48.0, 47.5, -7, false, 'RUN', true]);
      expect(values[0], isA<double>());
      expect(values[2], isA<int>());
      expect(entries[0].value!.typeName, 'REAL');
      expect(entries[4].value!.typeName, 'STRING');
    });

    test('every per-tag error code lands in its entry', () async {
      // Inline reply: no_value and unsupported_value are not in the examples.
      dev.routes['POST /api/read'] = dev.authed(
        (_) => FakeReply(200, {
          'status': 'reconnecting',
          'age_ms': 2500,
          'values': [
            {'tag': 'a', 'type': 'RECIPE', 'error': 'not_polled'},
            {'tag': 'b', 'error': 'unknown_tag'},
            {'tag': 'c', 'type': 'DINT', 'error': 'no_value'},
            {'tag': 'd', 'type': 'REAL', 'error': 'unsupported_value'},
          ],
        }),
      );
      final d = await connected();
      final entries = await d.readMany(['a', 'b', 'c', 'd']);
      expect(entries.every((e) => !e.isOk), true);
      expect(
        [for (final e in entries) (e.error! as GatewayTagError).code],
        ['not_polled', 'unknown_tag', 'no_value', 'unsupported_value'],
      );
      for (final e in entries) {
        expect(e.error.toString(), isNot(contains('Exception')));
        expect(e.error.toString(), isNotEmpty);
      }
      expect(d.readStatus, 'reconnecting'); // stale snapshot, still served
      expect(d.readAgeMs, 2500);
    });

    test('read() returns the value, or throws the tag error', () async {
      final d = await connected();
      expect((await d.read('Line_Speed')).value, 47.5);
      // The fake's canned reply answers the first asked name with
      // Line_Speed; ask for a name it does not echo back.
      dev.routes['POST /api/read'] = dev.authed(
        (_) => FakeReply(200, {
          'status': 'online',
          'age_ms': 1,
          'values': [
            {'tag': 'Nope', 'error': 'unknown_tag'},
          ],
        }),
      );
      await expectLater(
        d.read('Nope'),
        throwsA(
          isA<GatewayTagError>().having((e) => e.code, 'code', 'unknown_tag'),
        ),
      );
    });

    test('1200 names go out in chunks of at most 500, order kept', () async {
      dev.routes['POST /api/read'] = dev.authed((req) {
        final tags = ((req.body as Map)['tags'] as List).cast<String>();
        return FakeReply(200, {
          'status': 'online',
          'age_ms': 1,
          'values': [
            for (final tag in tags)
              {
                'tag': tag,
                'type': 'DINT',
                'value': int.parse(tag.substring(1)),
              },
          ],
        });
      });
      final d = await connected();
      final names = [for (var i = 0; i < 1200; i++) 'T$i'];
      final entries = await d.readMany(names);

      final posts = dev.requests.where((r) => r.path == '/api/read').toList();
      expect(
        [for (final p in posts) ((p.body as Map)['tags'] as List).length],
        [500, 500, 200],
      );
      expect(entries.length, 1200);
      expect([
        for (final e in entries) e.value!.value,
      ], List.generate(1200, (i) => i));
    });

    test('names the device would refuse are not sent', () async {
      final d = await connected();
      final long = 'x' * 257;
      final entries = await d.readMany(['Line_Speed', '', long]);
      expect(entries[0].isOk, true);
      expect((entries[1].error! as GatewayTagError).code, 'unknown_tag');
      expect((entries[2].error! as GatewayTagError).code, 'unknown_tag');
      final body = dev.requests.last.body as Map;
      expect(body['tags'], ['Line_Speed']);
      expect(await d.readMany(const []), isEmpty);
    });

    test('503 plc_offline throws the device message', () async {
      dev.routes['POST /api/read'] = dev.authed(
        (_) => dev.example('read_plc_offline'),
      );
      final d = await connected();
      await expectLater(
        d.readMany(['Line_Speed']),
        throwsA(
          isA<GatewayException>()
              .having((e) => e.status, 'status', 503)
              .having((e) => e.code, 'code', 'plc_offline')
              .having(
                (e) => e.message,
                'message',
                'The device is not connected to a PLC.',
              ),
        ),
      );
      expect(d.isConnected, true, reason: 'the device itself is fine');
    });

    test('503 loading throws the device message', () async {
      // Inline reply, shaped like contract §7's "loading".
      dev.routes['POST /api/read'] = dev.authed(
        (_) => FakeReply(503, {
          'detail': {
            'code': 'loading',
            'message': 'Waiting for the first read.',
          },
        }),
      );
      await expectLater(
        (await connected()).readMany(['Line_Speed']),
        throwsA(
          isA<GatewayException>()
              .having((e) => e.code, 'code', 'loading')
              .having(
                (e) => e.message,
                'message',
                'Waiting for the first read.',
              ),
        ),
      );
    });

    test(
      '401 mid-session is an auth failure and drops the connection',
      () async {
        final d = await connected();
        dev.routes['POST /api/read'] = (_) =>
            FakeReply(401, {'detail': 'Invalid or expired token'});
        await expectLater(
          d.readMany(['Line_Speed']),
          throwsA(
            isA<GatewayAuthException>().having((e) => e.status, 'status', 401),
          ),
        );
        expect(d.isConnected, false);
        // The poller's next cycle reconnects: with the session gone it asks
        // for a sign-in instead of looping on a dead token.
        await expectLater(
          d.readMany(['Line_Speed']),
          throwsA(isA<GatewayAuthException>()),
        );
      },
    );

    test('reading before connect asks to sign in', () async {
      await expectLater(
        driver().readMany(['Line_Speed']),
        throwsA(isA<GatewayAuthException>()),
      );
    });
  });

  group('sign-in to the device', () {
    test('viewer role signs in', () async {
      final session = await gatewayLogin(
        '127.0.0.1',
        dev.port,
        role: 'viewer',
        password: dev.viewerPassword,
      );
      expect(session.role, 'viewer');
      expect(session.token, dev.validToken);
      expect(dev.requests.last.body, {
        'role': 'viewer',
        'password': dev.viewerPassword,
      });
    });

    test('"turned off" 401 keeps the device text', () async {
      dev.viewerEnabled = false;
      await expectLater(
        gatewayLogin('127.0.0.1', dev.port, role: 'viewer', password: 'x'),
        throwsA(
          isA<GatewayAuthException>()
              .having((e) => e.status, 'status', 401)
              .having(
                (e) => e.detail,
                'detail',
                'Viewer access is turned off on this device',
              ),
        ),
      );
    });

    test('a wrong password is a 401 with the plain detail', () async {
      await expectLater(
        gatewayLogin('127.0.0.1', dev.port, role: 'viewer', password: 'nope'),
        throwsA(
          isA<GatewayAuthException>().having(
            (e) => e.detail,
            'detail',
            'Invalid password',
          ),
        ),
      );
    });

    test('429 carries the device text and Retry-After', () async {
      dev.routes['POST /api/auth/login'] = (_) =>
          dev.example('login_rate_limited');
      await expectLater(
        gatewayLogin('127.0.0.1', dev.port, role: 'viewer', password: 'x'),
        throwsA(
          isA<GatewayException>()
              .having((e) => e.status, 'status', 429)
              .having(
                (e) => e.message,
                'message',
                'Too many sign-in attempts. Try again in 42 s.',
              )
              .having((e) => e.retryAfterSeconds, 'retryAfter', 42),
        ),
      );
    });
  });
}
