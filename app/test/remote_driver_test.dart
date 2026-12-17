// GatewayDriver as a remote control client — against the fake device with
// its remote routes and its /ws/command socket (test/support/
// fake_remote_device.dart). Contract: lk-on/docs/REMOTE_CONTROL_CONTRACT.md
// §7 (the commands), §10 (the API), §14 (this app).
//
// Plain tests on the real clock: the timing that matters here (a heartbeat
// every 200 ms, a link that is lost after a second) is the driver's own,
// measured on the frames the fake device records with timestamps. Every
// wait returns as soon as its condition holds (`realUntil`); the
// "nothing more arrives" checks count beats of a real timer (`realTicks`)
// instead of sleeping a guessed time.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/driver/gateway_driver.dart';
import 'package:plc_dashboard/share/gateway_remote.dart';
import 'package:plc_dashboard/share/gateway_sync.dart';

import 'support/fake_lkon_device.dart';
import 'support/fake_remote_device.dart';
import 'support/lkon_rig.dart' show realTicks, realUntil;

void main() {
  late FakeLkOnDevice dev;
  late FakeRemoteDevice remote;
  late GatewayDriver driver;

  setUp(() async {
    HttpOverrides.global = null;
    dev = await FakeLkOnDevice.start();
    remote = FakeRemoteDevice(dev);
    driver = GatewayDriver(
      '127.0.0.1',
      port: dev.port,
      gatewayKey: 'device:${dev.deviceId}',
      sessionLookup: (_) async =>
          GatewaySession(token: dev.validToken, role: 'operator'),
    );
  });

  tearDown(() async {
    await driver.disconnect();
    await dev.close();
  });

  /// Connects and reads the state the fake is in.
  Future<RemoteState?> ready(String stateKey) async {
    remote.stateKey = stateKey;
    await driver.connect();
    return driver.remoteState();
  }

  List<FakeRequest> posts() =>
      dev.requests.where((r) => r.method == 'POST').toList();

  group('the state, and what it unlocks', () {
    test(
      'view only until the device has answered with configured: true',
      () async {
        remote.stateKey = 'remote_state_controlled_you';
        await driver.connect();
        // Connected, but the device was not asked yet.
        expect(driver.isReadOnly, true);
        expect(driver.remoteSupported, isNull);
        await expectLater(
          driver.write('RC_Setpoint', 1200),
          throwsA(isA<UnsupportedError>()),
        );
        expect(posts(), isEmpty);

        final state = await driver.remoteState();
        expect(state?.state, 'controlled');
        expect(driver.remoteSupported, true);
        expect(driver.isReadOnly, false);
        expect(driver.lastRemoteState?.isHolder, true);
      },
    );

    test('remote control that is not set up stays view only', () async {
      final state = await ready('remote_state_not_configured');
      expect(state?.configured, false);
      expect(driver.remoteSupported, true);
      expect(driver.isReadOnly, true);
      // Nothing is sent: take, pulse, set all refuse before the wire.
      await expectLater(driver.take('Alex'), throwsA(isA<UnsupportedError>()));
      await expectLater(
        driver.pulse('RC_Pulse'),
        throwsA(isA<UnsupportedError>()),
      );
      await expectLater(
        driver.setValue('RC_Setpoint', 1),
        throwsA(isA<UnsupportedError>()),
      );
      expect(
        () => driver.holdStart('RC_Jog'),
        throwsA(isA<UnsupportedError>()),
      );
      expect(posts(), isEmpty);
    });

    test('a 404 is release 1: view only, with the update caption', () async {
      dev.routes.remove('GET /api/remote/state');
      await driver.connect();
      expect(await driver.remoteState(), isNull);
      expect(driver.remoteSupported, false);
      expect(driver.isReadOnly, true);
      expect(driver.lastRemoteState, isNull);
      await expectLater(
        driver.pulse('RC_Pulse'),
        throwsA(
          isA<UnsupportedError>().having(
            (e) => e.message,
            'message',
            'Update LK On to control this machine from the phone.',
          ),
        ),
      );
      expect(posts(), isEmpty);
    });

    test('a new connection asks again before anything is commanded', () async {
      await ready('remote_state_controlled_you');
      expect(driver.isReadOnly, false);
      await driver.connect();
      expect(driver.isReadOnly, true);
      await driver.remoteState();
      expect(driver.isReadOnly, false);
    });

    test('every state the device sends reaches the stream, newest first '
        'wins', () async {
      await ready('remote_state_remote');
      final seen = <String>[];
      final sub = driver.remoteStates.listen((s) => seen.add(s.state));
      remote.stateKey = 'remote_state_local';
      await driver.remoteState();
      // Refused: the state it carries is the news.
      await expectLater(driver.take('Alex'), throwsA(isA<RemoteRefusal>()));
      expect(seen, ['local', 'local']);
      expect(driver.lastRemoteState?.state, 'local');
      await sub.cancel();
    });

    test('a state that is not valid JSON of a state is an error, not a '
        'crash', () async {
      await driver.connect();
      dev.routes['GET /api/remote/state'] = dev.authed(
        (_) => FakeReply(200, {'nope': true}),
      );
      await expectLater(driver.remoteState(), throwsA(isA<GatewayException>()));
    });
  });

  group('the commands', () {
    test('take: the name and the client, with the sign-in', () async {
      await ready('remote_state_remote');
      final state = await driver.take('  Alex  ');
      expect(state.isHolder, true);
      final request = posts().single;
      expect(request.path, '/api/remote/take');
      expect(request.body, {'name': 'Alex', 'client': 'lkgo'});
      expect(request.token, dev.validToken);
      expect(driver.lastRemoteState?.isHolder, true);
    });

    test('a name is cut at 40 characters', () async {
      await ready('remote_state_remote');
      await driver.take('x' * 60);
      expect(((posts().single.body as Map)['name'] as String).length, 40);
    });

    test('release: an empty body; never an error for a phone that was not '
        'the holder', () async {
      await ready('remote_state_controlled_you');
      final state = await driver.release();
      expect(posts().single.path, '/api/remote/release');
      expect(posts().single.body, <String, Object?>{});
      expect(state?.state, isNotNull);
      // Again: the device says released: false, the call is still fine.
      remote.stateKey = 'remote_state_remote';
      await driver.release();
      expect(dev.count('POST', '/api/remote/release'), 2);
    });

    test('release goes out even when the device is not set up for remote '
        'control (the fail-safe direction)', () async {
      await ready('remote_state_not_configured');
      await driver.release();
      expect(dev.count('POST', '/api/remote/release'), 1);
    });

    test('pulse is exactly one POST and nothing else on the wire', () async {
      await ready('remote_state_controlled_you');
      final before = dev.requests.length;
      final result = await driver.pulse('RC_Pulse');
      final answer = remoteBody('remote_pulse_ok');
      expect(result.pulseMs, answer['pulse_ms']);
      expect(result.pulseMs, isNonZero);
      expect(result.warnedMs, answer['warned_ms']);
      expect(result.endedEarly, isNull);
      final sent = dev.requests.skip(before).toList();
      expect(
        [for (final r in sent) '${r.method} ${r.path}'],
        ['POST /api/remote/pulse'],
      );
      expect(sent.single.body, {'tag': 'RC_Pulse'});
      expect(dev.count('POST', '/api/write'), 0);
      expect(remote.sockets, isEmpty);
    });

    test('a pulse that waited out the warning reports it', () async {
      await ready('remote_state_controlled_you');
      remote.pulseExample = 'remote_pulse_warned';
      final result = await driver.pulse('RC_Pulse');
      expect(result.warnedMs, remoteBody('remote_pulse_warned')['warned_ms']);
      expect(result.warnedMs, greaterThan(0));
      expect(result.endedEarly, isNull);
    });

    test('a pulse cut short answers 200 with ended_early: the reason is '
        'kept, it is not a completed pulse', () async {
      await ready('remote_state_controlled_you');
      // Not in the examples file: the answer of a completed pulse with one
      // more key, as the device sends it when the key, the window or the
      // holder ends the pulse.
      for (final reason in ['key_local', 'timeout', 'control_released']) {
        remote.pulseReply = FakeReply(200, {
          ...remoteBody('remote_pulse_ok'),
          'ended_early': reason,
        });
        final result = await driver.pulse('RC_Pulse');
        expect(result.endedEarly, reason);
      }
      expect(dev.count('POST', '/api/remote/pulse'), 3);
    });

    test('set: the value as text, a bool as a bool; write() is the same '
        'call', () async {
      // The examples have no bool setpoint: the device gets one more.
      remote.tweak = (body) => (body['functions'] as List).add({
        'tag': 'RC_Flag',
        'label': 'Washdown mode',
        'mode': 'setpoint',
        'motion': false,
        'kind': 'bool',
      });
      await ready('remote_state_controlled_you');
      await driver.setValue('RC_Setpoint', 1200);
      await driver.write('RC_Setpoint', 12.5);
      await driver.setValue('RC_Flag', true);
      expect(
        [for (final r in posts()) r.path],
        ['/api/remote/set', '/api/remote/set', '/api/remote/set'],
      );
      expect(
        [for (final r in posts()) r.body],
        [
          {'tag': 'RC_Setpoint', 'value': '1200'},
          {'tag': 'RC_Setpoint', 'value': '12.5'},
          {'tag': 'RC_Flag', 'value': true},
        ],
      );
      expect(dev.count('POST', '/api/write'), 0);
    });
  });

  group('refusals keep their code, message and state (10.2)', () {
    test(
      'a 403 with a code is a RemoteRefusal, never an auth failure',
      () async {
        await ready('remote_state_local');
        await expectLater(
          driver.take('Alex'),
          throwsA(
            isA<RemoteRefusal>()
                .having((e) => e.status, 'status', 403)
                .having((e) => e.code, 'code', 'key_local')
                .having(
                  (e) => e.message,
                  'message',
                  remoteDetail('remote_take_key_local')['message'],
                )
                .having((e) => e.state?.state, 'state', 'local')
                .having((e) => e.caption, 'caption', RemoteCaptions.keyLocal),
          ),
        );
        // The session stands: still connected, no new sign-in check.
        expect(driver.isConnected, true);
        expect(dev.count('GET', '/api/auth/check'), 1);
      },
    );

    test('out_of_range carries min and max', () async {
      await ready('remote_state_controlled_you');
      await expectLater(
        driver.setValue(
          'RC_Setpoint',
          remoteFunction('remote_state_controlled_you', 'RC_Setpoint')['max'] +
              1000,
        ),
        throwsA(
          isA<RemoteRefusal>()
              .having((e) => e.code, 'code', 'out_of_range')
              .having(
                (e) => e.status,
                'status',
                remoteStatus('remote_set_out_of_range'),
              )
              .having((e) => [e.min, e.max], 'limits', [
                remoteDetail('remote_set_out_of_range')['min'],
                remoteDetail('remote_set_out_of_range')['max'],
              ]),
        ),
      );
    });

    test('every error status of the examples keeps its code', () async {
      await ready('remote_state_controlled_you');
      for (final key in [
        'remote_pulse_busy',
        'remote_pulse_release_pending',
        'remote_pulse_write_failed',
        'remote_pulse_plc_offline',
        'remote_pulse_safety',
      ]) {
        final entry = (key: key, value: remoteStatus(key));
        remote.pulseExample = entry.key;
        final detail = remoteDetail(entry.key);
        await expectLater(
          driver.pulse('RC_Pulse'),
          throwsA(
            isA<RemoteRefusal>()
                .having((e) => e.status, '${entry.key}: status', entry.value)
                .having((e) => e.code, '${entry.key}: code', detail['code'])
                .having(
                  (e) => e.message,
                  '${entry.key}: message',
                  detail['message'],
                ),
          ),
          reason: entry.key,
        );
        expect(driver.isConnected, true, reason: entry.key);
      }
    });

    test('write_failed is shown as the device says it (I13)', () async {
      await ready('remote_state_controlled_you');
      remote.pulseExample = 'remote_pulse_write_failed';
      await expectLater(
        driver.pulse('RC_Pulse'),
        throwsA(
          isA<RemoteRefusal>()
              .having((e) => e.code, 'code', 'write_failed')
              .having(
                (e) => e.caption,
                'caption',
                remoteDetail('remote_pulse_write_failed')['message'],
              ),
        ),
      );
    });

    test('a refusal that carries the state updates it', () async {
      await ready('remote_state_controlled_you');
      expect(driver.lastRemoteState?.isHolder, true);
      // The device says somebody else holds control now.
      remote.pulseExample = 'remote_pulse_no_holder';
      await expectLater(
        driver.pulse('RC_Pulse'),
        throwsA(isA<RemoteRefusal>()),
      );
      // remote_pulse_no_holder carries the `remote` state: not the holder.
      expect(driver.lastRemoteState?.isHolder, false);
    });

    test(
      'the release-1 codes of a middleware refusal are refusals too',
      () async {
        await ready('remote_state_remote');
        remote.takeExample = 'remote_take_viewer';
        await expectLater(
          driver.take('Alex'),
          throwsA(
            isA<RemoteRefusal>()
                .having((e) => e.code, 'code', 'viewer_read_only')
                .having((e) => e.state, 'state', isNull)
                .having((e) => e.caption, 'caption', RemoteCaptions.viewer),
          ),
        );
        remote.takeExample = 'remote_take_vpn';
        await expectLater(
          driver.take('Alex'),
          throwsA(
            isA<RemoteRefusal>().having(
              (e) => e.caption,
              'caption',
              RemoteCaptions.vpnReadOnly,
            ),
          ),
        );
        expect(driver.isConnected, true);
      },
    );

    test('a 401 is still "sign in again": the connection is dropped', () async {
      await ready('remote_state_controlled_you');
      dev.routes['POST /api/remote/pulse'] = (_) =>
          FakeReply(401, {'detail': 'Unauthorized'});
      await expectLater(
        driver.pulse('RC_Pulse'),
        throwsA(
          isA<GatewayAuthException>().having((e) => e.status, 'status', 401),
        ),
      );
      expect(driver.isConnected, false);
    });

    test(
      'a command route that is gone (404) means update the device',
      () async {
        await ready('remote_state_controlled_you');
        dev.routes.remove('POST /api/remote/pulse');
        await expectLater(
          driver.pulse('RC_Pulse'),
          throwsA(
            isA<RemoteRefusal>().having(
              (e) => e.caption,
              'caption',
              RemoteCaptions.updateDevice,
            ),
          ),
        );
        expect(driver.remoteSupported, false);
        expect(driver.isReadOnly, true);
      },
    );
  });

  group('hold to run over /ws/command', () {
    Future<RemoteHold> press([String tag = 'RC_Jog']) async {
      final hold = driver.holdStart(tag, label: 'Jog conveyor forward');
      await realUntil(
        () => hold.phase == RemoteHoldPhase.on,
        reason: 'hold_on',
      );
      return hold;
    }

    test('the first frame is hold, with the token in the header; heartbeats '
        'about every 200 ms; release on finger up', () async {
      await ready('remote_state_controlled_you');
      final hold = await press();
      final socket = remote.socket;
      await realUntil(
        () => socket.count('heartbeat') >= 6,
        reason: 'six heartbeats',
      );
      hold.end();
      await realUntil(() => hold.isOver, reason: 'hold_off');

      expect(socket.authorization, 'Bearer ${dev.validToken}');
      // Nothing was in the URL.
      expect(
        dev.requests.where((r) => r.path.contains(dev.validToken)),
        isEmpty,
      );
      expect(socket.frames.first.msg, {
        'type': 'hold',
        'id': hold.id,
        'tag': 'RC_Jog',
      });
      expect(socket.types.first, 'hold');
      final gaps = socket.beatGapsMs;
      expect(gaps.length, greaterThanOrEqualTo(6));
      final mean = gaps.reduce((a, b) => a + b) / gaps.length;
      expect(mean, closeTo(200, 50), reason: 'gaps: $gaps');
      // The device's lease is 750 ms: no gap comes anywhere near it.
      expect(
        gaps.reduce((a, b) => a > b ? a : b),
        lessThan(500),
        reason: '$gaps',
      );
      // Finger up is `release`, the last frame; the hold ended as released.
      expect(socket.frames.last.msg, {'type': 'release', 'id': hold.id});
      expect(hold.endReason, 'released');
      expect(hold.zeroWritten, true);
      expect(hold.note, isNull);
      expect(hold.linkLost, false);
      // The device did not let go by itself on the way.
      expect(socket.sent.where((m) => m['type'] == 'hold_off').length, 1);
    });

    test(
      'hold_alive keeps it going; the heartbeats stop with the release',
      () async {
        await ready('remote_state_controlled_you');
        final hold = await press();
        final socket = remote.socket;
        await realUntil(
          () => socket.sent.any((m) => m['type'] == 'hold_alive'),
          reason: 'hold_alive',
        );
        expect(hold.phase, RemoteHoldPhase.on);
        hold.end();
        await realUntil(() => hold.isOver, reason: 'hold_off');
        final count = socket.frames.length;
        await realTicks(const Duration(milliseconds: 200), 3);
        expect(socket.frames.length, count, reason: 'nothing after release');
      },
    );

    test(
      'hold_warning: keep holding, heartbeats go on through the warning',
      () async {
        remote.script = FakeHoldScript.warning;
        remote.warningFor = const Duration(milliseconds: 900);
        await ready('remote_state_controlled_you');
        final hold = driver.holdStart('RC_Jog', label: 'Jog conveyor forward');
        await realUntil(
          () => hold.phase == RemoteHoldPhase.warning,
          reason: 'hold_warning',
        );
        expect(hold.warningMs, 900);
        expect(hold.note, 'Keep holding — warning the people at the machine');
        expect(hold.isPressed, true);
        final socket = remote.socket;
        await realUntil(
          () => hold.phase == RemoteHoldPhase.on,
          reason: 'hold_on',
        );
        // Heartbeats were sent during the warning (the device would have let
        // go after 750 ms without them — it did not).
        expect(socket.count('heartbeat'), greaterThanOrEqualTo(3));
        expect(socket.sent.where((m) => m['type'] == 'hold_off'), isEmpty);
        expect(hold.note, isNull);
        hold.end();
        await realUntil(() => hold.isOver, reason: 'hold_off');
      },
    );

    test('finger up during the warning ends it; nothing was ever switched '
        'on', () async {
      remote.script = FakeHoldScript.warning;
      remote.warningFor = const Duration(seconds: 5);
      await ready('remote_state_controlled_you');
      final hold = driver.holdStart('RC_Jog');
      await realUntil(
        () => hold.phase == RemoteHoldPhase.warning,
        reason: 'hold_warning',
      );
      hold.end();
      await realUntil(() => hold.isOver, reason: 'hold_off');
      expect(hold.zeroWritten, isNull);
      expect(remote.socket.sent.any((m) => m['type'] == 'hold_on'), false);
    });

    test('leaving the foreground: release, the socket closes, control is '
        'kept', () async {
      await ready('remote_state_controlled_you');
      final hold = await press();
      final socket = remote.socket;
      await driver.releaseHolds();
      await realUntil(() => socket.closed, reason: 'the socket to close');
      expect(socket.frames.last.msg, {'type': 'release', 'id': hold.id});
      expect(hold.isOver, true);
      expect(hold.endReason, 'app_left');
      // Control itself is kept: no release request, the state says holder.
      expect(dev.count('POST', '/api/remote/release'), 0);
      expect(driver.lastRemoteState?.isHolder, true);
      // The next press opens a fresh socket.
      final again = await press();
      expect(remote.sockets, hasLength(2));
      expect(remote.socket.frames.first.type, 'hold');
      again.end();
      await realUntil(() => again.isOver, reason: 'hold_off');
    });

    test(
      'Release control ends the holds first, then asks the device',
      () async {
        await ready('remote_state_controlled_you');
        final hold = await press();
        final socket = remote.socket;
        await driver.release();
        expect(socket.frames.last.type, 'release');
        expect(hold.isOver, true);
        expect(dev.count('POST', '/api/remote/release'), 1);
        await realUntil(() => socket.closed, reason: 'the socket to close');
      },
    );

    test('a dropped socket releases the control, and says so', () async {
      await ready('remote_state_controlled_you');
      final hold = await press();
      final socket = remote.socket;
      final beats = socket.count('heartbeat');
      await remote.dropSocket();
      await realUntil(() => hold.isOver, reason: 'the hold to end');
      expect(hold.linkLost, true);
      expect(hold.isPressed, false);
      expect(hold.note, 'Link lost — released');
      // No more frames to a socket that is gone.
      await realTicks(const Duration(milliseconds: 200), 2);
      expect(socket.count('heartbeat'), lessThanOrEqualTo(beats + 1));
      // And a new press starts over on a new socket.
      final again = await press();
      expect(remote.sockets, hasLength(2));
      again.end();
      await realUntil(() => again.isOver, reason: 'hold_off');
    });

    test('no hold_alive for more than a second: link lost, released, the '
        'socket closed', () async {
      remote.script = FakeHoldScript.silent;
      await ready('remote_state_controlled_you');
      final hold = await press();
      final socket = remote.socket;
      final clock = Stopwatch()..start();
      await realUntil(() => hold.isOver, reason: 'the link to be given up');
      final waited = clock.elapsedMilliseconds;
      expect(waited, greaterThanOrEqualTo(900), reason: 'not before a second');
      expect(waited, lessThan(5000));
      expect(hold.linkLost, true);
      expect(hold.isPressed, false);
      expect(hold.note, 'Link lost — released');
      // It said release, and closed the socket.
      expect(socket.types.contains('release'), true);
      await realUntil(() => socket.closed, reason: 'the socket to close');
      // It kept sending heartbeats while it waited, so the device never
      // let go by itself (no lease_expired): its only hold_off answers the
      // phone's own release.
      expect(socket.count('heartbeat'), greaterThanOrEqualTo(4));
      expect(
        [
          for (final m in socket.sent)
            if (m['type'] == 'hold_off') m['reason'],
        ],
        ['released'],
      );
    });

    test('the key turned to LOCAL: the device lets go, the control goes up '
        'and the state follows', () async {
      remote.script = FakeHoldScript.keyLocal;
      await ready('remote_state_controlled_you');
      final hold = await press();
      await realUntil(() => hold.isOver, reason: 'hold_off key_local');
      expect(hold.endReason, 'key_local');
      expect(hold.zeroWritten, true);
      expect(hold.note, 'The key was turned to LOCAL — released.');
      // The device's own state frame reached the driver.
      await realUntil(
        () => driver.lastRemoteState?.state == 'local',
        reason: 'the state frame',
      );
      expect(driver.lastRemoteState?.isHolder, false);
    });

    test('a hold refused by the device is a refusal with its state', () async {
      remote.script = FakeHoldScript.refusedNotHolder;
      await ready('remote_state_controlled_you');
      final hold = driver.holdStart('RC_Jog');
      await realUntil(() => hold.isOver, reason: 'the refusal');
      final holder =
          (remote.frame('ws_hold_refused_not_holder', 'error')['state']
                  as Map)['holder']
              as Map;
      expect(hold.refusal?.code, 'not_holder');
      expect(hold.note, '${holder['name']} is controlling this machine.');
      expect(hold.isPressed, false);
      expect(driver.lastRemoteState?.holder?.name, holder['name']);
    });

    test('over a remote connection the socket says why and closes', () async {
      remote.socketMode = FakeSocketMode.vpn;
      await ready('remote_state_controlled_you');
      final hold = driver.holdStart('RC_Jog');
      await realUntil(() => hold.isOver, reason: 'vpn_read_only');
      expect(hold.refusal?.code, 'vpn_read_only');
      expect(hold.note, RemoteCaptions.vpnReadOnly);
      expect(hold.isPressed, false);
    });

    test('a viewer\'s socket is refused before it is accepted', () async {
      remote.socketMode = FakeSocketMode.viewer;
      await ready('remote_state_controlled_you');
      final hold = driver.holdStart('RC_Jog');
      await realUntil(() => hold.isOver, reason: 'the refused upgrade');
      expect(hold.linkLost, true);
      expect(remote.sockets, isEmpty);
    });

    test('finger up before the socket is open: no hold is ever sent', () async {
      await ready('remote_state_controlled_you');
      final hold = driver.holdStart('RC_Jog');
      hold.end();
      expect(hold.isOver, true);
      await realUntil(() => remote.sockets.isNotEmpty, reason: 'the socket');
      await realTicks(const Duration(milliseconds: 200), 3);
      expect(remote.socket.count('hold'), 0);
      expect(remote.socket.count('heartbeat'), 0);
      expect(hold.zeroWritten, isNull);
    });

    test(
      'one hold at a time: a second finger is refused here, nothing sent',
      () async {
        await ready('remote_state_controlled_you');
        final first = await press();
        final second = driver.holdStart('RC_Pulse');
        expect(second.isOver, true);
        expect(second.refusal?.code, 'busy');
        expect(second.note, 'Another command is still running.');
        expect(remote.socket.count('hold'), 1);
        first.end();
        await realUntil(() => first.isOver, reason: 'hold_off');
        // Now the next one may go.
        final third = await press('RC_Jog');
        expect(remote.socket.count('hold'), 2);
        third.end();
        await realUntil(() => third.isOver, reason: 'hold_off');
      },
    );

    test(
      'the device could not switch the bit off: hold_off write_failed, '
      'the state says release_pending, the control says check the machine',
      () async {
        remote.script = FakeHoldScript.zeroFailed;
        await ready('remote_state_controlled_you');
        final hold = driver.holdStart('RC_Jog', label: 'Jog conveyor forward');
        await realUntil(() => hold.isOver, reason: 'hold_off write_failed');
        expect(hold.endReason, 'write_failed');
        expect(hold.zeroWritten, false);
        expect(hold.isPressed, false);
        expect(
          hold.note,
          'Jog conveyor forward may still be ON in the PLC. Check the machine.',
        );
        // The state frame that came with it carries the pending release,
        // and the caption of that comes before every other.
        await realUntil(
          () => driver.lastRemoteState?.releasePending.isNotEmpty ?? false,
          reason: 'the state with release_pending',
        );
        final pending = driver.lastRemoteState!.releasePending.single;
        expect(
          remoteBlockCaption(driver.lastRemoteState!),
          RemoteCaptions.releasePending(pending.label),
        );
        expect(driver.lastRemoteState?.isHolder, false);
      },
    );

    test(
      'the lease journal cannot be written: an error frame, then hold_off '
      'write_failed with zero_written null — nothing was switched on',
      () async {
        remote.script = FakeHoldScript.journalFailed;
        await ready('remote_state_controlled_you');
        final hold = driver.holdStart('RC_Jog', label: 'Jog conveyor forward');
        await realUntil(() => hold.isOver, reason: 'the error frame');
        // The refusal is the device's own message; the hold_off that follows
        // changes nothing (the hold is over).
        expect(hold.refusal?.code, 'write_failed');
        expect(hold.note, remoteDetail('remote_pulse_write_failed')['message']);
        expect(hold.isPressed, false);
        await realUntil(
          () => remote.socket.sent.any((m) => m['type'] == 'hold_off'),
          reason: 'hold_off',
        );
        await realTicks(const Duration(milliseconds: 200), 2);
        expect(hold.zeroWritten, isNull);
        expect(hold.note, isNot(contains('may still be ON')));
        expect(remote.socket.sent.any((m) => m['type'] == 'hold_on'), false);
      },
    );

    test('the device letting go on a lease is shown as a lost link', () async {
      await ready('remote_state_controlled_you');
      // A device with a very short lease: the heartbeats of 200 ms are too
      // slow for it, so it ends the hold itself.
      remote.lease = const Duration(milliseconds: 80);
      final hold = driver.holdStart('RC_Jog');
      await realUntil(() => hold.isOver, reason: 'lease_expired');
      expect(hold.endReason, 'lease_expired');
      expect(hold.note, 'Link lost — released');
    });
  });
}
