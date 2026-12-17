// Remote control state, captions and enabling rules — pure logic, no
// device: the parsing of every `remote_state_*` example, a caption for
// every code and case of contract §11.2 (and amendments I4 and I5), and
// the rules of §14 for when a control is active.
//
// The examples are test/fixtures/remote_control_examples.json, a copy of
// lk-on/docs/remote_control_examples.json (`source: "specified"`:
// written from the contract before the device code exists). Every caption
// is compared with the literal text of the contract table, typed out here
// — not with the app's own constants — so a typo in the app shows.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/share/gateway_errors.dart';
import 'package:plc_dashboard/share/gateway_remote.dart';

import 'support/fake_remote_device.dart';

final Map<String, dynamic> examples = loadRemoteExamples();

Map<String, dynamic> bodyOf(String key) =>
    (jsonDecode(jsonEncode((examples[key] as Map)['body']))
        as Map<String, dynamic>);

RemoteState stateOf(String key) => RemoteState.fromJson(bodyOf(key));

/// The refusal an example of an error answer stands for, built the way the
/// HTTP layer builds it.
RemoteRefusal refusalOf(String key, {Map<String, dynamic>? source}) {
  final example = (source ?? examples)[key] as Map;
  final detail = ((example['body'] as Map)['detail'] as Map)
      .cast<String, Object?>();
  return RemoteRefusal.fromException(
    GatewayException(
      detail['message'] as String,
      status: example['status'] as int,
      code: detail['code'] as String,
      detailMap: detail,
    ),
  );
}

/// The state with one more function (the examples have no bool setpoint).
RemoteState withFlag(String key) {
  final body = bodyOf(key);
  (body['functions'] as List).add({
    'tag': 'RC_Flag',
    'label': 'Washdown mode',
    'mode': 'setpoint',
    'motion': false,
    'kind': 'bool',
  });
  return RemoteState.fromJson(body);
}

RemoteControlCheck check(
  RemoteState? state,
  WidgetKind kind,
  String tag, {
  bool? supported = true,
  bool busy = false,
}) => checkRemoteControl(
  supported: supported,
  state: state,
  kind: kind,
  tag: tag,
  busy: busy,
);

void main() {
  group('state parsing: every remote_state_* example', () {
    final keys = [
      for (final key in examples.keys)
        if (key.startsWith('remote_state_')) key,
    ];

    test('the examples file has the thirteen states the contract lists', () {
      expect(keys, hasLength(13));
    });

    for (final key in keys) {
      test('$key parses and agrees with its body', () {
        final body = bodyOf(key);
        final s = RemoteState.fromJson(body);
        expect(s.configured, body['configured']);
        expect(s.state, body['state']);
        expect(s.reason, body['reason']);
        expect(s.key, body['key']);
        expect(s.keyDetail, body['key_detail']);
        expect(s.remainingS, body['remaining_s']);
        expect(s.timerMin, body['timer_min']);
        expect(s.seq, body['seq']);
        expect(s.you.origin, (body['you'] as Map)['origin']);
        expect(s.you.role, (body['you'] as Map)['role']);
        expect(s.you.isHolder, (body['you'] as Map)['is_holder']);
        expect(s.you.mayTake, (body['you'] as Map)['may_take']);
        expect(s.functions, hasLength((body['functions'] as List).length));
        expect(
          s.releasePending,
          hasLength((body['release_pending'] as List).length),
        );
        expect(s.heartbeatMs, 200);
        expect(s.holder?.name, (body['holder'] as Map?)?['name']);
        expect(s.holder?.client, (body['holder'] as Map?)?['client']);
      });
    }

    test('what each state means', () {
      final notConfigured = stateOf('remote_state_not_configured');
      expect(notConfigured.configured, false);
      expect(notConfigured.state, 'not_configured');
      expect(notConfigured.functions, isEmpty);

      final local = stateOf('remote_state_local');
      expect([local.state, local.key], ['local', 'local']);
      expect(local.functions.map((f) => f.tag), [
        'RC_Jog',
        'RC_Pulse',
        'RC_Setpoint',
      ]);

      final unknown = stateOf('remote_state_key_unknown');
      expect([unknown.state, unknown.key], ['local', 'unknown']);
      expect(unknown.keyDetail, 'Panel input IN2 cannot be read.');

      expect(stateOf('remote_state_turn_needed_restart').reason, 'restart');
      expect(stateOf('remote_state_turn_needed_timeout').reason, 'timeout');

      final remote = stateOf('remote_state_remote');
      expect(remote.state, 'remote');
      expect(remote.holder, isNull);
      expect(remote.you.mayTake, true);
      expect(remote.remainingS, bodyOf('remote_state_remote')['remaining_s']);
      expect(remote.remainingS, isNotNull);
      expect(remote.isHolder, false);

      final mine = stateOf('remote_state_controlled_you');
      expect(mine.isHolder, true);
      expect(
        mine.holder?.name,
        remoteHolderName('remote_state_controlled_you'),
      );
      expect(mine.holder?.client, 'lkgo');
      expect(mine.you.mayTake, false);

      final other = stateOf('remote_state_controlled_other');
      expect(other.isHolder, false);
      expect(
        other.holder?.name,
        remoteHolderName('remote_state_controlled_other'),
      );
      expect(other.holder?.client, 'web');

      final holding = stateOf('remote_state_holding');
      expect(holding.holdingTags, [
        for (final h in bodyOf('remote_state_holding')['holds'] as List)
          (h as Map)['tag'],
      ]);
      expect(holding.holdingTags, isNotEmpty);
      expect(holding.warningDue, false);

      final viewer = stateOf('remote_state_viewer_vpn');
      expect([viewer.you.origin, viewer.you.role], ['vpn', 'viewer']);
      expect(viewer.isHolder, false);

      final screen = stateOf('remote_state_screen_unpaired');
      expect(screen.you.origin, 'screen');
    });

    test('the functions keep their mode, limits and unit', () {
      final f = stateOf('remote_state_remote').functions;
      final jog = remoteFunction('remote_state_remote', 'RC_Jog');
      final pulse = remoteFunction('remote_state_remote', 'RC_Pulse');
      final setpoint = remoteFunction('remote_state_remote', 'RC_Setpoint');
      expect(f[0].isHold, true);
      expect(f[0].motion, jog['motion']);
      expect(f[0].label, jog['label']);
      expect(f[1].isPulse, true);
      expect(f[1].pulseMs, pulse['pulse_ms']);
      expect(f[1].pulseMs, isNotNull);
      expect(f[2].isSetpoint, true);
      expect(f[2].isNumberSetpoint, true);
      expect(
        [f[2].min, f[2].max, f[2].unit],
        [setpoint['min'], setpoint['max'], setpoint['unit']],
      );
      expect(f[2].max, isNotNull);
      expect(
        withFlag('remote_state_remote').functions.last.isBoolSetpoint,
        true,
      );
    });

    test('release_pending carries the tag and the label', () {
      final s = stateOf('remote_state_release_pending');
      final pending =
          (bodyOf('remote_state_release_pending')['release_pending'] as List)
                  .single
              as Map;
      expect(s.releasePending.single.tag, pending['tag']);
      expect(s.releasePending.single.label, pending['label']);
      expect(s.releasePending.single.id, pending['id']);
      expect(s.reason, 'release_failed');
    });

    test('the warning countdown is the device\'s own: its end minus its '
        'own clock', () {
      final s = stateOf('remote_state_warning');
      final body = bodyOf('remote_state_warning');
      final active = (body['warning'] as Map)['active'] as Map;
      expect(s.warningActive, true);
      expect(s.warningTag, active['tag']);
      expect(s.warningLabel, active['label']);
      final ends = DateTime.parse(active['ends_at'] as String);
      final now = DateTime.parse(body['server_time'] as String);
      expect(s.warningRemainingMs, ends.difference(now).inMilliseconds);
      expect(s.warningRemainingMs, isNotNull);
      expect(s.warningSeconds, (body['warning'] as Map)['seconds']);
      expect(stateOf('remote_state_remote').warningActive, false);
      expect(stateOf('remote_state_remote').warningRemainingMs, isNull);
    });

    test('a state the app cannot read is a FormatException; extra fields '
        'are ignored', () {
      expect(() => RemoteState.fromJson(null), throwsFormatException);
      expect(() => RemoteState.fromJson({'state': 3}), throwsFormatException);
      expect(() => RemoteState.fromJson([]), throwsFormatException);
      final body = bodyOf('remote_state_remote')..['new_field'] = {'a': 1};
      expect(RemoteState.fromJson(body).state, 'remote');
      final quiet = RemoteState.fromJson({'state': 'local'});
      expect(quiet.configured, false);
      expect(quiet.functions, isEmpty);
      expect(quiet.you.isHolder, false);
    });

    test('the countdown runs on the phone\'s own time from the answer', () {
      final snapshot = RemoteSnapshot(stateOf('remote_state_remote'));
      // remaining_s by the device's clock, a moment ago on ours.
      final left = bodyOf('remote_state_remote')['remaining_s'] as int;
      expect(snapshot.remainingSeconds, anyOf(left, left - 1));
      expect(RemoteSnapshot.unsupported().remainingSeconds, isNull);
      expect(RemoteSnapshot.unsupported().supported, false);
      expect(formatCountdown(760), '12:40');
      expect(formatCountdown(734), '12:14');
      expect(formatCountdown(59), '0:59');
      expect(formatCountdown(0), '0:00');
    });
  });

  // §11.2, word for word.
  group('captions of contract 11.2', () {
    const notConfigured =
        'Remote control is not set up on this device. An administrator '
        'assigns a key switch input in Settings → Hardware → Remote control.';
    const keyLocal =
        'Turn the key switch to REMOTE on the device to control from this '
        'phone.';
    const keyUnknown =
        'The device cannot read its key switch, so remote control is off. '
        'Check the key switch wiring (or the PLC connection, if the key is a '
        'PLC tag).';
    const timeout =
        'Remote control timed out. Turn the key to LOCAL and back to REMOTE.';
    const vpn =
        'Commands are never sent over a remote connection (Tailscale or a '
        'proxy). Use the plant network.';
    const viewer =
        'This phone is signed in as Viewer, which is read-only. Sign in as '
        'Operator or Administrator to control this machine.';

    test('remote_not_configured', () {
      expect(refusalOf('remote_take_not_configured').caption, notConfigured);
      expect(
        remoteBlockCaption(stateOf('remote_state_not_configured')),
        notConfigured,
      );
    });

    test('key_local: key local, and key unknown', () {
      expect(refusalOf('remote_take_key_local').caption, keyLocal);
      expect(remoteBlockCaption(stateOf('remote_state_local')), keyLocal);
      expect(refusalOf('remote_take_key_unknown').caption, keyUnknown);
      expect(
        remoteBlockCaption(stateOf('remote_state_key_unknown')),
        keyUnknown,
      );
      // The same code from a write of a laptop browser, as captured.
      expect(refusalOf('write_lan_key_local').caption, keyLocal);
    });

    test('expired: the device message for its reason', () {
      final timedOut = refusalOf('remote_take_expired');
      expect(timedOut.caption, timeout);
      expect(timedOut.caption, timedOut.message);
      expect(
        remoteBlockCaption(stateOf('remote_state_turn_needed_timeout')),
        timeout,
      );
      final restarted = refusalOf('remote_take_expired_restart');
      expect(restarted.caption, restarted.message);
      expect(restarted.caption, startsWith('The device restarted.'));
      expect(
        remoteBlockCaption(stateOf('remote_state_turn_needed_restart')),
        restarted.message,
      );
      // Every reason ends the way the contract says.
      for (final reason in [
        'restart',
        'timeout',
        'cancelled',
        'config_changed',
        'plc_changed',
        'key_lost',
        'release_failed',
      ]) {
        expect(
          RemoteCaptions.expired(reason),
          endsWith('Turn the key to LOCAL and back to REMOTE.'),
          reason: reason,
        );
      }
    });

    test('not_holder: with a holder, and without', () {
      final maria = remoteHolderName('remote_state_controlled_other');
      expect(
        refusalOf('remote_take_not_holder').caption,
        '$maria is controlling this machine.',
      );
      expect(
        remoteBlockCaption(stateOf('remote_state_controlled_other')),
        '$maria is controlling this machine.',
      );
      expect(
        refusalOf('remote_pulse_no_holder').caption,
        'Take control to send commands.',
      );
      expect(
        remoteBlockCaption(stateOf('remote_state_remote')),
        'Take control to send commands.',
      );
    });

    test('not_allowed: the device message', () {
      for (final key in [
        'remote_pulse_not_allowed',
        'remote_pulse_wrong_mode',
        'remote_take_from_screen',
      ]) {
        final r = refusalOf(key);
        expect(r.caption, r.message, reason: key);
        expect(r.caption, isNotEmpty);
      }
      expect(
        refusalOf('remote_pulse_wrong_mode').caption,
        remoteDetail('remote_pulse_wrong_mode')['message'],
      );
    });

    test('out_of_range, busy, plc_offline', () {
      final range = refusalOf('remote_set_out_of_range');
      final detail = remoteDetail('remote_set_out_of_range');
      expect([range.min, range.max], [detail['min'], detail['max']]);
      expect(range.min, isNotNull);
      expect(
        range.caption,
        'Enter a value from ${detail['min']} to ${detail['max']}.',
      );
      expect(
        refusalOf('remote_pulse_busy').caption,
        'Another command is still running.',
      );
      expect(
        refusalOf('remote_pulse_plc_offline').caption,
        'The device is not connected to a PLC.',
      );
    });

    test('release_pending: by the label, before every other caption', () {
      final label =
          ((bodyOf('remote_state_release_pending')['release_pending'] as List)
                  .single
              as Map)['label'];
      final text =
          'The device could not confirm that $label was switched off. '
          'Remote control is blocked until it is. Check the machine.';
      // The label comes from the state the refusal carries, not from the
      // device's message (which also names the tag).
      final refusal = refusalOf('remote_pulse_release_pending');
      final pending = refusal.state?.releasePending.single;
      expect(
        refusal.caption,
        'The device could not confirm that ${pending?.label} was switched '
        'off. Remote control is blocked until it is. Check the machine.',
      );
      // The state of the other example is turn_needed with a reason: the
      // pending release still comes first.
      final state = stateOf('remote_state_release_pending');
      expect(state.state, 'turn_needed');
      expect(remoteBlockCaption(state), text);
    });

    test('vpn_read_only', () {
      expect(refusalOf('remote_take_vpn').caption, vpn);
      expect(remoteBlockCaption(stateOf('remote_state_viewer_vpn')), vpn);
    });

    test('write_failed is the device\'s own message, as it comes (I13)', () {
      final r = refusalOf('remote_pulse_write_failed');
      expect(r.status, remoteStatus('remote_pulse_write_failed'));
      expect(r.caption, remoteDetail('remote_pulse_write_failed')['message']);
      expect(r.caption, isNot(contains('The device could not write')));
    });

    test('a pulse cut short answers 200 with ended_early: the caption of '
        'its reason', () {
      expect(remoteEndedEarlyCaption('key_local'), keyLocal);
      for (final reason in [
        'timeout',
        'key_lost',
        'cancelled',
        'config_changed',
        'plc_changed',
      ]) {
        expect(
          remoteEndedEarlyCaption(reason),
          RemoteCaptions.expired(reason),
          reason: reason,
        );
      }
      expect(remoteEndedEarlyCaption('timeout'), timeout);
      // Every other reason of hold_off, and any new one.
      for (final reason in [
        'released',
        'lease_expired',
        'max_duration',
        'control_released',
        'write_failed',
        'service_stopping',
        'something_new',
      ]) {
        expect(
          remoteEndedEarlyCaption(reason),
          'The pulse was stopped early.',
          reason: reason,
        );
      }
    });

    test('a Viewer sees the I4 caption instead of "Take control"', () {
      expect(refusalOf('remote_take_viewer').caption, viewer);
      final body = bodyOf('remote_state_remote');
      (body['you'] as Map)
        ..['role'] = 'viewer'
        ..['may_take'] = false;
      expect(remoteBlockCaption(RemoteState.fromJson(body)), viewer);
    });

    test('I5: the device\'s own message for refusals without a caption', () {
      final safety = refusalOf('remote_pulse_safety');
      expect(safety.code, 'safety_blocked');
      expect(
        safety.caption,
        'Writes to safety tags are blocked in code and cannot be enabled.',
      );
      // A release-1 refusal of a viewer (lkgo_source_examples.json).
      final lkgo =
          jsonDecode(
                File(
                  'test/fixtures/lkgo_source_examples.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      final viewerRefusal = refusalOf('viewer_get_not_allowed', source: lkgo);
      expect(viewerRefusal.code, 'viewer_not_allowed');
      expect(viewerRefusal.caption, 'Viewer access does not include this.');
      expect(viewerRefusal.caption, isNot(contains('Administrator role')));
      // An unknown code is still the device's message.
      final unknown = RemoteRefusal(
        code: 'new_code',
        message: 'Something new.',
      );
      expect(unknown.caption, 'Something new.');
    });

    test('a refusal keeps its code, message and state (10.2)', () {
      final r = refusalOf('remote_take_key_local');
      expect(r.status, 403);
      expect(r.code, 'key_local');
      expect(
        r.message,
        'Turn the key switch to REMOTE on the device to control from here.',
      );
      expect(r.state?.state, 'local');
      expect(r.state?.key, 'local');
      expect(r.detailMap?['code'], 'key_local');
      // The middleware's refusals have no state.
      expect(refusalOf('remote_take_vpn').state, isNull);
      expect(refusalOf('remote_take_viewer').state, isNull);
    });

    test('the other texts of 11.2 and 11.5', () {
      expect(
        RemoteCaptions.updateDevice,
        'Update LK On to control this machine from the phone.',
      );
      expect(
        RemoteCaptions.notListed,
        "This tag is not on the device's remote control list.",
      );
      expect(
        RemoteCaptions.wrongMode('Jog', 'hold'),
        'On this device Jog is a hold function.',
      );
      expect(RemoteCaptions.notAnEmergencyStop, 'Not an emergency stop.');
      expect(
        RemoteCaptions.holdWarning,
        'Keep holding — warning the people at the machine',
      );
      expect(RemoteCaptions.linkLost, 'Link lost — released');
      expect(RemoteCaptions.disclaimers, [
        "LineKeeper is not a safety function. People are protected by the "
            "machine's emergency stop, guards and interlocks.",
        'The phone is not an emergency stop. Keep a real emergency stop '
            'within reach at the machine.',
        'The key on this device does not see a phone that writes to the PLC '
            'directly (LineKeeper Go connected straight to the PLC). Only a '
            'key wired into the PLC program stops that.',
        'A machine-safety specialist must review this setup before any '
            'function that moves the machine is enabled.',
      ]);
    });
  });

  group('enabling rules (§14)', () {
    // kind -> the function it runs: Jog (hold), Pulse (pulse), Setpoint
    // (number setpoint), Flag (bool setpoint).
    const fits = {
      WidgetKind.button: {'RC_Jog': true, 'RC_Pulse': true},
      WidgetKind.pulse: {'RC_Pulse': true},
      WidgetKind.toggle: {'RC_Flag': true},
      WidgetKind.latch: {'RC_Flag': true},
      WidgetKind.input: {'RC_Setpoint': true},
    };
    const modeOf = {
      'RC_Jog': 'hold',
      'RC_Pulse': 'pulse',
      'RC_Setpoint': 'setpoint',
      'RC_Flag': 'setpoint',
    };

    for (final kind in fits.keys) {
      for (final tag in modeOf.keys) {
        final ok = fits[kind]![tag] ?? false;
        test('${kind.name} against $tag (${modeOf[tag]}): '
            '${ok ? 'active' : 'disabled with the mode caption'}', () {
          final state = withFlag('remote_state_controlled_you');
          final c = check(state, kind, tag);
          expect(c.enabled, ok);
          if (ok) {
            expect(c.caption, isNull);
            expect(c.function?.tag, tag);
          } else {
            expect(
              c.caption,
              RemoteCaptions.wrongMode(
                state.functionFor(tag)!.label,
                modeOf[tag]!,
              ),
            );
            expect(c.function, isNull);
          }
        });
      }
    }

    test('a hold function runs on a hold-to-run button; a pulse function '
        'on either a pulse button or a hold button (one pulse per press)', () {
      final state = stateOf('remote_state_controlled_you');
      expect(check(state, WidgetKind.button, 'RC_Jog').function?.isHold, true);
      expect(
        check(state, WidgetKind.button, 'RC_Pulse').function?.isPulse,
        true,
      );
      expect(check(state, WidgetKind.pulse, 'RC_Jog').enabled, false);
    });

    test('a tag the device does not list is disabled with its caption', () {
      final c = check(
        stateOf('remote_state_controlled_you'),
        WidgetKind.pulse,
        'Machine_Start_PB',
      );
      expect(c.enabled, false);
      expect(c.caption, "This tag is not on the device's remote control list.");
    });

    test('not the holder: Take control to send commands', () {
      final c = check(
        stateOf('remote_state_remote'),
        WidgetKind.pulse,
        'RC_Pulse',
      );
      expect(c.enabled, false);
      expect(c.caption, 'Take control to send commands.');
    });

    test('somebody else holds control', () {
      final c = check(
        stateOf('remote_state_controlled_other'),
        WidgetKind.pulse,
        'RC_Pulse',
      );
      expect(c.enabled, false);
      expect(
        c.caption,
        '${remoteHolderName('remote_state_controlled_other')} is '
        'controlling this machine.',
      );
    });

    test('the key is at LOCAL, or unreadable', () {
      expect(
        check(
          stateOf('remote_state_local'),
          WidgetKind.pulse,
          'RC_Pulse',
        ).caption,
        RemoteCaptions.keyLocal,
      );
      expect(
        check(
          stateOf('remote_state_key_unknown'),
          WidgetKind.pulse,
          'RC_Pulse',
        ).caption,
        RemoteCaptions.keyUnknown,
      );
      for (final key in [
        'remote_state_local',
        'remote_state_key_unknown',
        'remote_state_turn_needed_restart',
      ]) {
        expect(
          check(stateOf(key), WidgetKind.pulse, 'RC_Pulse').enabled,
          false,
          reason: key,
        );
      }
    });

    test('the window is over: the device\'s wording for the reason', () {
      expect(
        check(
          stateOf('remote_state_turn_needed_timeout'),
          WidgetKind.pulse,
          'RC_Pulse',
        ).caption,
        RemoteCaptions.expired('timeout'),
      );
    });

    test('remote control is not set up', () {
      final c = check(
        stateOf('remote_state_not_configured'),
        WidgetKind.pulse,
        'RC_Pulse',
      );
      expect(c.enabled, false);
      expect(c.caption, RemoteCaptions.notConfigured);
    });

    test('a device without /api/remote/state (404) is view only', () {
      final c = check(null, WidgetKind.pulse, 'RC_Pulse', supported: false);
      expect(c.enabled, false);
      expect(c.caption, 'Update LK On to control this machine from the phone.');
      // Whatever a stale state might say.
      expect(
        check(
          stateOf('remote_state_controlled_you'),
          WidgetKind.pulse,
          'RC_Pulse',
          supported: false,
        ).enabled,
        false,
      );
    });

    test('before the first answer nothing is active', () {
      final c = check(null, WidgetKind.pulse, 'RC_Pulse', supported: null);
      expect(c.enabled, false);
      expect(c.caption, RemoteCaptions.checking);
    });

    test('a command of this phone still running disables the others', () {
      final c = check(
        stateOf('remote_state_controlled_you'),
        WidgetKind.pulse,
        'RC_Pulse',
        busy: true,
      );
      expect(c.enabled, false);
      expect(c.caption, 'Another command is still running.');
    });

    test('a release that could not be confirmed blocks everything, over the '
        'state\'s own caption', () {
      final c = check(
        stateOf('remote_state_release_pending'),
        WidgetKind.pulse,
        'RC_Pulse',
      );
      expect(c.enabled, false);
      expect(c.caption, contains('could not confirm'));
    });

    test('over a remote connection, and for a Viewer: never', () {
      expect(
        check(
          stateOf('remote_state_viewer_vpn'),
          WidgetKind.pulse,
          'RC_Pulse',
        ).caption,
        RemoteCaptions.vpnReadOnly,
      );
      final body = bodyOf('remote_state_controlled_you');
      (body['you'] as Map)
        ..['role'] = 'viewer'
        ..['is_holder'] = false;
      (body['holder'] as Map)['name'] = 'Maria';
      final c = check(RemoteState.fromJson(body), WidgetKind.pulse, 'RC_Pulse');
      expect(c.enabled, false);
    });

    test('only a holder of a controlled window may send', () {
      // is_holder alone is not enough: the window must be open.
      final body = bodyOf('remote_state_local');
      (body['you'] as Map)['is_holder'] = true;
      final s = RemoteState.fromJson(body);
      expect(s.isHolder, false);
      expect(check(s, WidgetKind.pulse, 'RC_Pulse').enabled, false);
    });

    test('kinds that never write are not controls', () {
      for (final kind in [
        WidgetKind.number,
        WidgetKind.gauge,
        WidgetKind.led,
        WidgetKind.trend,
        WidgetKind.bits,
        WidgetKind.alarms,
        WidgetKind.status,
      ]) {
        expect(kind.writes, false);
        expect(
          remoteKindFits(kind, stateOf('remote_state_remote').functions[0]),
          false,
        );
      }
    });
  });
}
