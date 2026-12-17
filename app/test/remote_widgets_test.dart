// Remote control in the UI: the bar (state line, countdown, Take control,
// Release control, "Not an emergency stop."), the controls of the panel and
// what they send, the Pro gate, the screen that stays awake, and the hold
// over the command socket from a finger on the glass. Contract:
// lk-on/docs/REMOTE_CONTROL_CONTRACT.md §11, §14, §19.
//
// The device is the fake of test/support/fake_remote_device.dart: the
// remote_state_* examples, the commands answering from the examples, and a
// /ws/command that records every frame. See test/support/lkon_rig.dart for
// how the waits work: none of them is a guess at how long something takes.
//
// The heartbeat period itself is measured in remote_driver_test.dart, on
// the real clock; the timers of a widget test run on the widget tester's
// fake clock, so here the fake device's lease is switched off and the
// tests check what is sent and in what order.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/share/gateway_remote.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/util/product_links.dart';
import 'package:plc_dashboard/widgets/gateway_flows.dart';
import 'package:plc_dashboard/widgets/remote_control_bar.dart';
import 'package:plc_dashboard/widgets/tiles.dart';
import 'package:url_launcher/url_launcher.dart';

import 'support/fake_lkon_device.dart';
import 'support/fake_remote_device.dart';
import 'support/lkon_rig.dart';

const _alex = 'Alex';

/// A snapshot that answers every asked name: BOOLs false, numbers 0.
void _readEverything(FakeLkOnDevice dev) {
  dev.routes['POST /api/read'] = dev.authed((req) {
    final tags = ((req.body as Map)['tags'] as List).cast<String>();
    return FakeReply(200, {
      'status': 'online',
      'age_ms': 5,
      'values': [
        for (final tag in tags)
          if (tag == 'RC_Setpoint')
            {'tag': tag, 'type': 'DINT', 'value': 300}
          else
            {'tag': tag, 'type': 'BOOL', 'value': false},
      ],
    });
  });
}

List<DashboardWidgetConfig> _controls(LkOnRig rig) => [
  DashboardWidgetConfig(
    id: 'c-pulse',
    plcId: rig.plcId,
    tag: 'RC_Pulse',
    kind: WidgetKind.pulse,
    label: 'Index',
  ),
  DashboardWidgetConfig(
    id: 'c-jog',
    plcId: rig.plcId,
    tag: 'RC_Jog',
    kind: WidgetKind.button,
    label: 'Jog',
  ),
  DashboardWidgetConfig(
    id: 'c-set',
    plcId: rig.plcId,
    tag: 'RC_Setpoint',
    kind: WidgetKind.input,
    label: 'Fill time',
  ),
];

// Every value the tests below compare with the examples (seconds, labels,
// names, limits) is read from the example they use, never typed in: a
// re-capture of the examples file cannot break them. What stays literal is
// the contract's (captions, the tags of 10.8).

/// The function [tag] of the state the rig starts in (`controlled_you`).
Map<String, dynamic> _fn(String tag) =>
    remoteFunction('remote_state_controlled_you', tag);

/// "Starting <label> in N s — people at the machine are being warned." with
/// N at most [seconds].
RegExp _warningLine(String label, int seconds) => RegExp(
  '^Starting ${RegExp.escape(label)} in [0-$seconds] s — people at the '
  r'machine are being warned\.$',
);

/// The warning seconds the device announces in the state [key].
int _warningSeconds(String key) =>
    ((remoteBody(key)['warning'] as Map)['seconds'] as num).toInt();

/// Waits for the device's first answer about remote control.
Future<void> _answered(WidgetTester tester, LkOnRig rig) => tester.runAsync(
  () => realUntil(
    () => rig.state.remoteSnapshot(rig.plcId) != null,
    reason: 'the remote control state',
  ),
);

/// Puts the device in a `remote_state_*` example and reads it.
Future<void> _showState(WidgetTester tester, LkOnRig rig, String key) async {
  rig.remote!.setState(key);
  await tester.runAsync(() => rig.state.debugRemote!.refresh());
  await tester.pump();
}

/// The bar (and nothing else) over the rig's state.
Widget _bar(LkOnRig rig) => rig.screen(
  const Scaffold(body: SingleChildScrollView(child: RemoteControlBars())),
);

/// MainShell on the Panel tab.
Future<void> _openPanel(WidgetTester tester, LkOnRig rig) async {
  await tester.pumpWidget(rig.shell());
  await tester.pump();
  await tester.tap(find.text('Panel'));
  await tester.pump();
}

Finder _key(String name) => find.byKey(ValueKey(name));

Finder _inBar(String text) => find.descendant(
  of: find.byType(RemoteControlBar),
  matching: find.text(text),
);

int _posts(LkOnRig rig, String path) => rig.dev.count('POST', path);

/// Every POST the phone sent except the poller's `/api/read`.
List<FakeRequest> _sent(LkOnRig rig) => [
  for (final r in rig.dev.requests)
    if (r.method == 'POST' && r.path != '/api/read') r,
];

void main() {
  setUp(() => HttpOverrides.global = null);

  group('the bar', () {
    testWidgets('one state after another, as the device says it', (
      tester,
    ) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_local',
        panel: _controls,
      );
      await _answered(tester, rig);
      await tester.pumpWidget(_bar(rig));
      await tester.pump();

      // The key is at LOCAL.
      expect(_inBar('Key switch at LOCAL'), findsOneWidget);
      expect(_inBar(RemoteCaptions.keyLocal), findsOneWidget);
      expect(_key('remote-take'), findsNothing);
      expect(_key('remote-release'), findsNothing);
      expect(find.text(RemoteCaptions.notAnEmergencyStop), findsNothing);
      expect(_key('remote-notes'), findsOneWidget);

      await _showState(tester, rig, 'remote_state_key_unknown');
      expect(_inBar(RemoteCaptions.keyUnknown), findsOneWidget);

      await _showState(tester, rig, 'remote_state_turn_needed_timeout');
      expect(_inBar(RemoteCaptions.expired('timeout')), findsOneWidget);
      expect(_key('remote-take'), findsNothing);

      // The window is open: Take control, and the countdown from the
      // device's remaining_s, never from its clock (a second may have
      // passed on the phone since the answer).
      await _showState(tester, rig, 'remote_state_remote');
      expect(_inBar('Remote control is enabled'), findsOneWidget);
      expect(_key('remote-take'), findsOneWidget);
      final left = remoteBody('remote_state_remote')['remaining_s'] as int;
      expect(
        tester.widget<Text>(_key('remote-countdown')).data,
        anyOf(
          'Ends in ${formatCountdown(left)}',
          'Ends in ${formatCountdown(left - 1)}',
        ),
      );
      expect(_key('remote-release'), findsNothing);

      // This phone holds control: always "Not an emergency stop.", the big
      // Release control, and no Take control.
      await _showState(tester, rig, 'remote_state_controlled_you');
      expect(_inBar('You are controlling this machine'), findsOneWidget);
      expect(find.text(RemoteCaptions.notAnEmergencyStop), findsOneWidget);
      expect(_key('remote-release'), findsOneWidget);
      expect(
        tester.getSize(_key('remote-release')).height,
        greaterThanOrEqualTo(56),
      );
      expect(_key('remote-take'), findsNothing);
      expect(_key('remote-countdown'), findsOneWidget);

      // Somebody else does.
      await _showState(tester, rig, 'remote_state_controlled_other');
      expect(
        _inBar(
          '${remoteHolderName('remote_state_controlled_other')} is '
          'controlling this machine.',
        ),
        findsOneWidget,
      );
      expect(_key('remote-take'), findsNothing);
      expect(_key('remote-release'), findsNothing);
      expect(find.text(RemoteCaptions.notAnEmergencyStop), findsNothing);

      // The device warns the people at the machine.
      await _showState(tester, rig, 'remote_state_warning');
      final warned =
          (remoteBody('remote_state_warning')['warning'] as Map)['active']
              as Map;
      expect(
        find.textContaining(
          _warningLine(
            warned['label'] as String,
            _warningSeconds('remote_state_warning'),
          ),
        ),
        findsOneWidget,
      );

      // A bit that may still be on blocks everything.
      await _showState(tester, rig, 'remote_state_release_pending');
      expect(_inBar('Remote control is blocked'), findsOneWidget);
      final pending =
          (remoteBody('remote_state_release_pending')['release_pending']
                      as List)
                  .single
              as Map;
      expect(
        find.textContaining('could not confirm that ${pending['label']}'),
        findsOneWidget,
      );

      // Over a remote connection: never.
      await _showState(tester, rig, 'remote_state_viewer_vpn');
      expect(_inBar(RemoteCaptions.vpnReadOnly), findsOneWidget);
      expect(_key('remote-take'), findsNothing);
      expect(_key('remote-signin'), findsNothing);

      await rig.close(tester);
    });

    testWidgets('a Viewer is told to sign in as Operator or Administrator, '
        'with the Sign in action', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_remote',
        configure: (dev) {},
      );
      rig.remote!.tweak = (body) => (body['you'] as Map)
        ..['role'] = 'viewer'
        ..['may_take'] = false;
      await _answered(tester, rig);
      await tester.pumpWidget(_bar(rig));
      await _showState(tester, rig, 'remote_state_remote');

      expect(_inBar(RemoteCaptions.viewer), findsOneWidget);
      expect(_key('remote-take'), findsNothing);
      expect(_key('remote-signin'), findsOneWidget);
      await tester.tap(_key('remote-signin'));
      await frames(tester);
      // The same sign-in sheet as the offline strip's.
      expect(find.byType(GatewaySignInSheet), findsOneWidget);
      expect(find.text('Operator'), findsOneWidget);
      expect(_posts(rig, '/api/remote/take'), 0);

      await tester.tapAt(const Offset(10, 10));
      await frames(tester);
      await rig.close(tester);
    });

    testWidgets('not set up: the caption and "Open device settings"', (
      tester,
    ) async {
      tallScreen(tester);
      final opened = <Uri>[];
      productLinkLauncher = (url, {mode = LaunchMode.platformDefault}) async {
        opened.add(url);
        return true;
      };
      addTearDown(() => productLinkLauncher = launchUrl);
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_not_configured',
        panel: _controls,
      );
      await _answered(tester, rig);
      await tester.pumpWidget(_bar(rig));
      await tester.pump();

      expect(_inBar('Remote control is off'), findsOneWidget);
      expect(_inBar(RemoteCaptions.notConfigured), findsOneWidget);
      expect(_key('remote-take'), findsNothing);
      await tester.tap(_key('remote-settings'));
      await tester.pump();
      expect(opened, [
        Uri.parse('http://127.0.0.1:${rig.dev.port}/?open=remote-control'),
      ]);
      expect(opened.single.toString(), endsWith('/?open=remote-control'));

      await rig.close(tester);
    });

    testWidgets('equipment that has no control on the source and a device '
        'not set up: no bar at all', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_not_configured',
      );
      await _answered(tester, rig);
      await tester.pumpWidget(_bar(rig));
      await tester.pump();
      expect(find.byType(RemoteControlBar), findsNothing);
      await rig.close(tester);
    });

    testWidgets('a device of release 1 (404): no bar, no polling after the '
        'answer', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(tester, panel: _controls);
      await tester.runAsync(
        () => realUntil(
          () => rig.state.remoteSnapshot(rig.plcId)?.supported == false,
          reason: 'the 404',
        ),
      );
      await tester.pumpWidget(_bar(rig));
      await tester.pump();
      expect(find.byType(RemoteControlBar), findsNothing);
      // Asked once; a device that does not know it is not asked again.
      await tester.runAsync(() async {
        await rig.state.debugRemote!.refresh();
        await rig.state.debugRemote!.refresh();
      });
      expect(rig.dev.count('GET', '/api/remote/state'), 1);
      expect(rig.remote, isNull);
      await rig.close(tester);
    });

    testWidgets('the Safety notes sheet has the four disclaimers of 11.5', (
      tester,
    ) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_remote',
      );
      await _answered(tester, rig);
      await tester.pumpWidget(_bar(rig));
      await tester.pump();
      await tester.tap(_key('remote-notes'));
      await frames(tester);
      for (final text in RemoteCaptions.disclaimers) {
        expect(find.text(text), findsOneWidget);
      }
      expect(find.text('Close'), findsOneWidget);
      expect(find.text('Take control'), findsOneWidget); // the bar's own
      await tester.tap(find.text('Close'));
      await frames(tester);
      await rig.close(tester);
    });
  });

  group('Take control and Release control', () {
    testWidgets('behind Pro: without it the paywall opens and nothing is '
        'sent', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        pro: false,
        remoteState: 'remote_state_remote',
      );
      await _answered(tester, rig);
      await tester.pumpWidget(_bar(rig));
      await tester.pump();
      await tester.tap(_key('remote-take'));
      await frames(tester);

      expect(find.text('Unlock LineKeeper Pro'), findsOneWidget);
      // Not the safety sheet, not the name: the paywall came first.
      expect(find.text('Remote control'), findsNothing);
      expect(_posts(rig, '/api/remote/take'), 0);
      expect(_sent(rig), isEmpty);
      expect(rig.remote!.sockets, isEmpty);

      // The same at the level of the app's state: no Pro, no request.
      await expectLater(
        rig.state.takeRemoteControl(rig.plcId),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('needs LineKeeper Pro'),
          ),
        ),
      );
      expect(_sent(rig), isEmpty);

      await tester.tapAt(const Offset(10, 10));
      await frames(tester);
      await rig.close(tester);
    });

    testWidgets('the sheet with the disclaimers asks for a name once; take, '
        'then release', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_remote',
      );
      await _answered(tester, rig);
      await tester.pumpWidget(_bar(rig));
      await tester.pump();
      expect(rig.wakelock, isEmpty);

      await tester.tap(_key('remote-take'));
      await frames(tester);
      // Every disclaimer of 11.5, word for word, in the sheet.
      for (final text in RemoteCaptions.disclaimers) {
        expect(find.text(text), findsOneWidget);
      }
      expect(
        find.text("Your name, shown on the machine's screen"),
        findsOneWidget,
      );
      // No name, no Take control.
      expect(
        tester.widget<FilledButton>(_key('remote-sheet-take')).onPressed,
        isNull,
      );
      await tester.enterText(_key('remote-name'), _alex);
      await tester.pump();
      await tester.tap(_key('remote-sheet-take'));
      await networkUntil(
        tester,
        () => _posts(rig, '/api/remote/take') == 1,
        reason: 'the take request',
      );
      await settle(tester);
      await frames(tester);

      expect(_sent(rig).single.body, {'name': _alex, 'client': 'lkgo'});
      expect(_sent(rig).single.path, '/api/remote/take');
      expect(rig.state.remoteControlName, _alex);
      expect(_inBar('You are controlling this machine'), findsOneWidget);
      expect(find.text(RemoteCaptions.notAnEmergencyStop), findsOneWidget);
      // The screen stays awake while this phone holds control.
      expect(rig.wakelock, [true]);

      // Release control: one tap, no question asked.
      await tester.tap(_key('remote-release'));
      await networkUntil(
        tester,
        () => _posts(rig, '/api/remote/release') == 1,
        reason: 'the release request',
      );
      await settle(tester);
      await frames(tester);
      expect(_inBar('Remote control is enabled'), findsOneWidget);
      expect(find.text(RemoteCaptions.notAnEmergencyStop), findsNothing);
      expect(rig.wakelock, [true, false]);

      // The name is kept: the second take does not ask again.
      await tester.tap(_key('remote-take'));
      await frames(tester);
      expect(find.byKey(const ValueKey('remote-name')), findsNothing);
      expect(
        find.text('You will appear on the machine as $_alex.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await frames(tester);
      expect(_posts(rig, '/api/remote/take'), 1);

      await rig.close(tester);
    });

    testWidgets('the name survives a restart of the app', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_remote',
      );
      await tester.runAsync(
        () => rig.state.setRemoteControlName('  Maria K  '),
      );
      expect(rig.state.remoteControlName, 'Maria K');
      final again = AppState();
      await tester.runAsync(again.load);
      expect(again.remoteControlName, 'Maria K');
      await rig.close(tester);
    });

    testWidgets('a refused take shows the caption of the code', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_remote',
      );
      await _answered(tester, rig);
      await tester.runAsync(() => rig.state.setRemoteControlName(_alex));
      // Somebody else was faster.
      rig.remote!.takeExample = 'remote_take_not_holder';
      rig.remote!.stateKey = 'remote_state_controlled_other';
      await tester.pumpWidget(_bar(rig));
      await tester.tap(_key('remote-take'));
      await frames(tester);
      await tester.tap(_key('remote-sheet-take'));
      final maria = remoteHolderName('remote_state_controlled_other');
      await networkUntilFound(
        tester,
        find.text('$maria is controlling this machine.'),
      );
      await settle(tester);
      expect(_inBar('You are controlling this machine'), findsNothing);
      expect(rig.state.remoteSnapshot(rig.plcId)?.state?.holder?.name, maria);
      await tester.pump(const Duration(seconds: 5));
      await rig.close(tester);
    });

    testWidgets('closing the equipment ends control, and the screen may '
        'sleep', (tester) async {
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_controlled_you',
      );
      await _answered(tester, rig);
      expect(rig.wakelock, [true]);
      await tester.runAsync(rig.state.disconnect);
      expect(_posts(rig, '/api/remote/release'), 1);
      expect(rig.wakelock, [true, false]);
      await rig.close(tester);
    });
  });

  group('the screen stays awake while this phone holds control', () {
    testWidgets('on while holder, off when the window ends', (tester) async {
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_controlled_you',
      );
      await _answered(tester, rig);
      expect(rig.wakelock, [true]);
      expect(rig.state.holdsRemoteControl, true);

      // The window ends (its timer): nobody holds control any more.
      await _showState(tester, rig, 'remote_state_turn_needed_timeout');
      expect(rig.wakelock, [true, false]);
      expect(rig.state.holdsRemoteControl, false);

      // Somebody else's control keeps the phone from staying awake.
      await _showState(tester, rig, 'remote_state_controlled_other');
      expect(rig.wakelock, [true, false]);
      await _showState(tester, rig, 'remote_state_controlled_you');
      expect(rig.wakelock, [true, false, true]);
      await rig.close(tester);
    });

    testWidgets('not at all for a device that is not set up, nor for '
        'release 1', (tester) async {
      final notSetUp = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_not_configured',
      );
      await _answered(tester, notSetUp);
      expect(notSetUp.wakelock, isEmpty);
      await notSetUp.close(tester);

      final release1 = await LkOnRig.open(tester);
      await tester.runAsync(
        () => realUntil(
          () =>
              release1.state.remoteSnapshot(release1.plcId)?.supported == false,
          reason: 'the 404',
        ),
      );
      expect(release1.wakelock, isEmpty);
      await release1.close(tester);
    });
  });

  group('the controls of the panel', () {
    testWidgets('the key at LOCAL: every control says so, nothing is sent', (
      tester,
    ) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_local',
        configure: _readEverything,
        panel: _controls,
      );
      await _answered(tester, rig);
      await _openPanel(tester, rig);

      final tiles = find.byType(DashboardTile);
      expect(
        find.descendant(
          of: tiles,
          matching: find.text(RemoteCaptions.keyLocal),
        ),
        findsNWidgets(3),
      );
      for (final label in ['INDEX', 'JOG', 'FILL TIME']) {
        await tester.tap(find.text(label));
        await tester.pump();
        expect(
          find.descendant(
            of: find.byType(SnackBar),
            matching: find.text(RemoteCaptions.keyLocal),
          ),
          findsOneWidget,
          reason: label,
        );
      }
      expect(find.text('Unlock LineKeeper Pro'), findsNothing);
      expect(find.text('Writing to a controller'), findsNothing);
      expect(_sent(rig), isEmpty);
      expect(rig.remote!.sockets, isEmpty);

      await rig.close(tester);
    });

    testWidgets('a control that does not fit what the device made of the tag '
        'says so', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_controlled_you',
        configure: _readEverything,
        panel: (rig) => [
          // A pulse button on a hold function; a latch on a number setpoint;
          // a button on a tag the device does not list.
          DashboardWidgetConfig(
            id: 'm1',
            plcId: rig.plcId,
            tag: 'RC_Jog',
            kind: WidgetKind.pulse,
            label: 'Jog',
          ),
          DashboardWidgetConfig(
            id: 'm2',
            plcId: rig.plcId,
            tag: 'RC_Setpoint',
            kind: WidgetKind.latch,
            label: 'Fill',
          ),
          DashboardWidgetConfig(
            id: 'm3',
            plcId: rig.plcId,
            tag: 'Machine_Start_PB',
            kind: WidgetKind.button,
            label: 'Start',
          ),
        ],
      );
      await _answered(tester, rig);
      await _openPanel(tester, rig);
      expect(
        find.text(
          'On this device ${_fn('RC_Jog')['label']} is a '
          '${_fn('RC_Jog')['mode']} function.',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'On this device ${_fn('RC_Setpoint')['label']} is a '
          '${_fn('RC_Setpoint')['mode']} function.',
        ),
        findsOneWidget,
      );
      expect(find.text(RemoteCaptions.notListed), findsOneWidget);
      await tester.tap(find.text('START'));
      await tester.pump();
      expect(_sent(rig), isEmpty);
      await rig.close(tester);
    });

    testWidgets('a pulse is exactly one POST; the countdown runs while the '
        'device warns; the other controls wait', (tester) async {
      tallScreen(tester);
      late TrackedLkOnDriver tracked;
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_controlled_you',
        configure: _readEverything,
        panel: _controls,
        driver: (dev) => tracked = TrackedLkOnDriver.holding(
          dev,
          holdPrefix: '/api/remote/pulse',
        ),
      );
      await _answered(tester, rig);
      await tester.runAsync(rig.state.acceptWriteDisclaimer);
      await _openPanel(tester, rig);
      // The controls are active: no caption anywhere, "PUSH" and "HOLD".
      expect(find.text('PUSH'), findsOneWidget);
      expect(find.text('HOLD'), findsOneWidget);

      await tester.tap(find.text('INDEX'));
      await tester.pump();
      // The request is held at the door: it has not gone out.
      expect(tracked.held, 1);
      expect(_posts(rig, '/api/remote/pulse'), 0);
      // The device warns first (3 s, from warning.seconds): the phone says
      // so, counting down on its own clock.
      expect(
        find.textContaining(
          _warningLine(
            _fn('RC_Pulse')['label'] as String,
            _warningSeconds('remote_state_controlled_you'),
          ),
        ),
        findsWidgets,
      );
      // And any other control waits: one command in flight at a time.
      expect(find.text(RemoteCaptions.busy), findsWidgets);
      await tester.tap(find.text('INDEX'));
      await tester.pump();
      expect(tracked.maxHeld, 1, reason: 'a second tap sent nothing');

      tracked.gates.single.complete();
      await networkUntil(
        tester,
        () => _posts(rig, '/api/remote/pulse') == 1,
        reason: 'the pulse request',
      );
      await settle(tester);
      await frames(tester);

      // One POST, and nothing else on the wire from the phone: no write,
      // no second request, no socket.
      expect(
        [for (final r in _sent(rig)) '${r.method} ${r.path}'],
        ['POST /api/remote/pulse'],
      );
      expect(
        rig.dev.requests.firstWhere((r) => r.path == '/api/remote/pulse').body,
        {'tag': 'RC_Pulse'},
      );
      expect(rig.dev.count('POST', '/api/write'), 0);
      expect(rig.remote!.sockets, isEmpty);
      // Done: the countdown and the "busy" captions under the controls are
      // gone (the snackbar of the refused second tap is not a tile).
      expect(
        find.textContaining('Starting ${_fn('RC_Pulse')['label']}'),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(DashboardTile),
          matching: find.text(RemoteCaptions.busy),
        ),
        findsNothing,
      );

      await rig.close(tester);
    });

    testWidgets('a refused pulse shows the caption of the code', (
      tester,
    ) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_controlled_you',
        configure: _readEverything,
        panel: _controls,
      );
      await _answered(tester, rig);
      await tester.runAsync(rig.state.acceptWriteDisclaimer);
      rig.remote!.pulseExample = 'remote_pulse_write_failed';
      await _openPanel(tester, rig);
      await tester.tap(find.text('INDEX'));
      // The device's own message, as it comes (I13).
      await networkUntilFound(
        tester,
        find.text(remoteDetail('remote_pulse_write_failed')['message']),
      );
      await settle(tester);
      expect(_posts(rig, '/api/remote/pulse'), 1);
      await tester.pump(const Duration(seconds: 5));
      await rig.close(tester);
    });

    testWidgets('a pulse the key, the window or the holder cut short (200 with '
        'ended_early) is not shown as done: the caption of its reason, the '
        'control idle again', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_controlled_you',
        configure: _readEverything,
        panel: _controls,
      );
      await _answered(tester, rig);
      await tester.runAsync(rig.state.acceptWriteDisclaimer);
      await _openPanel(tester, rig);

      Future<void> pulseEndingEarly(String reason, String caption) async {
        rig.remote!.pulseReply = FakeReply(200, {
          ...remoteBody('remote_pulse_ok'),
          'ended_early': reason,
        });
        final before = _posts(rig, '/api/remote/pulse');
        await tester.tap(find.text('INDEX'));
        await networkUntil(
          tester,
          () => _posts(rig, '/api/remote/pulse') == before + 1,
          reason: 'the pulse request for $reason',
        );
        await settle(tester);
        await frames(tester);
        expect(
          find.descendant(
            of: find.byType(SnackBar),
            matching: find.text(caption),
          ),
          findsOneWidget,
          reason: reason,
        );
        // Idle again: no countdown, not busy, the control is enabled.
        expect(find.textContaining('Starting '), findsNothing);
        expect(rig.state.remoteCaptionFor(_controls(rig).first), isNull);
        // The snackbar goes (its time, then its exit) before the next one.
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(seconds: 1));
      }

      await pulseEndingEarly('key_local', RemoteCaptions.keyLocal);
      await pulseEndingEarly('timeout', RemoteCaptions.expired('timeout'));
      await pulseEndingEarly('control_released', RemoteCaptions.pulseStopped);
      await pulseEndingEarly('something_new', RemoteCaptions.pulseStopped);
      // One request each, never a second write from the phone.
      expect(_posts(rig, '/api/remote/pulse'), 4);
      expect(rig.dev.count('POST', '/api/write'), 0);
      await rig.close(tester);
    });

    testWidgets('without Pro the paywall opens and nothing is sent', (
      tester,
    ) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        pro: false,
        remoteState: 'remote_state_controlled_you',
        configure: _readEverything,
        panel: _controls,
      );
      await _answered(tester, rig);
      await _openPanel(tester, rig);
      await tester.tap(find.text('INDEX'));
      await frames(tester);
      expect(find.text('Unlock LineKeeper Pro'), findsOneWidget);
      expect(_sent(rig), isEmpty);
      // The same for the setpoint and the app-level door.
      await tester.tapAt(const Offset(10, 10));
      await frames(tester);
      await expectLater(
        rig.state.writeTag(rig.plcId, 'RC_Setpoint', 100),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        rig.state.pulseWidget(_controls(rig).first),
        throwsA(isA<Exception>()),
      );
      expect(_sent(rig), isEmpty);
      await rig.close(tester);
    });

    testWidgets('a setpoint: the device\'s limits in the dialog, one POST '
        'to /api/remote/set', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_controlled_you',
        configure: _readEverything,
        panel: _controls,
      );
      await _answered(tester, rig);
      await tester.runAsync(rig.state.acceptWriteDisclaimer);
      await _openPanel(tester, rig);
      await networkUntilFound(tester, find.text('300'));

      await tester.tap(find.text('FILL TIME'));
      await frames(tester);
      // The limits are the function's own, not the gauge scale.
      final min = (_fn('RC_Setpoint')['min'] as num).toDouble();
      final max = (_fn('RC_Setpoint')['max'] as num).toDouble();
      expect(find.text('Allowed: $min – $max'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '${max.round() + 1000}');
      await tester.tap(find.text('Write'));
      await tester.pump();
      expect(find.text('Value must be between $min and $max.'), findsOneWidget);
      expect(_posts(rig, '/api/remote/set'), 0);

      final within = ((min + max) / 2).round();
      await tester.enterText(find.byType(TextField), '$within');
      await tester.tap(find.text('Write'));
      await networkUntil(
        tester,
        () => _posts(rig, '/api/remote/set') == 1,
        reason: 'the set request',
      );
      await settle(tester);
      expect(
        rig.dev.requests.firstWhere((r) => r.path == '/api/remote/set').body,
        {'tag': 'RC_Setpoint', 'value': '$within'},
      );
      expect(rig.dev.count('POST', '/api/write'), 0);
      await tester.pump(const Duration(seconds: 5));
      await rig.close(tester);
    });

    testWidgets('a hold-to-run button on a pulse function sends one pulse '
        'per press and opens no socket', (tester) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_controlled_you',
        configure: _readEverything,
        panel: (rig) => [
          DashboardWidgetConfig(
            id: 'b1',
            plcId: rig.plcId,
            tag: 'RC_Pulse',
            kind: WidgetKind.button,
            label: 'Index',
          ),
        ],
      );
      await _answered(tester, rig);
      await tester.runAsync(rig.state.acceptWriteDisclaimer);
      await _openPanel(tester, rig);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('INDEX')),
      );
      await networkUntil(
        tester,
        () => _posts(rig, '/api/remote/pulse') == 1,
        reason: 'the pulse request',
      );
      await gesture.up();
      await settle(tester);
      expect(_posts(rig, '/api/remote/pulse'), 1);
      expect(rig.remote!.sockets, isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await rig.close(tester);
    });
  });

  group('hold to run from a finger on the panel', () {
    /// A rig on the Panel tab with the Jog button, and the device's lease
    /// switched off (see the header of this file).
    Future<LkOnRig> jogRig(
      WidgetTester tester, {
      FakeHoldScript script = FakeHoldScript.ok,
    }) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(
        tester,
        remoteState: 'remote_state_controlled_you',
        configure: _readEverything,
        panel: _controls,
      );
      rig.remote!
        ..lease = const Duration(hours: 1)
        ..script = script
        ..warningFor = const Duration(milliseconds: 500);
      await _answered(tester, rig);
      await tester.runAsync(rig.state.acceptWriteDisclaimer);
      await _openPanel(tester, rig);
      return rig;
    }

    FakeCommandSocket socketOf(LkOnRig rig) => rig.remote!.socket;

    DashboardWidgetConfig jog(LkOnRig rig) => rig.profile.panel[1];

    /// The socket is open and the device has switched the hold on.
    Future<void> holdIsOn(WidgetTester tester, LkOnRig rig) => networkUntil(
      tester,
      () =>
          rig.remote!.sockets.isNotEmpty &&
          socketOf(rig).sent.any((m) => m['type'] == 'hold_on') &&
          rig.state.isHeld(jog(rig)),
      reason: 'hold_on',
    );

    testWidgets('finger down is hold, then heartbeats; finger up is release', (
      tester,
    ) async {
      final rig = await jogRig(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('JOG')),
      );
      await networkUntil(
        tester,
        () =>
            rig.remote!.sockets.isNotEmpty && socketOf(rig).count('hold') == 1,
        reason: 'the hold frame',
      );
      await networkUntil(
        tester,
        () =>
            rig.state.isHeld(jog(rig)) && socketOf(rig).count('heartbeat') >= 2,
        reason: 'hold_on and two heartbeats',
      );
      // The token is in the header, and the first frame is the hold.
      expect(socketOf(rig).authorization, 'Bearer ${rig.dev.validToken}');
      expect(socketOf(rig).frames.first.msg, {
        'type': 'hold',
        'id': 'h1',
        'tag': 'RC_Jog',
      });
      expect(rig.state.isHeld(jog(rig)), true);
      expect(_posts(rig, '/api/remote/pulse'), 0);

      await gesture.up();
      await networkUntil(
        tester,
        () => socketOf(rig).types.contains('release'),
        reason: 'the release frame',
      );
      expect(socketOf(rig).frames.last.msg, {'type': 'release', 'id': 'h1'});
      expect(rig.state.isHeld(jog(rig)), false);
      // The device answers with hold_off; nothing else follows.
      await networkUntil(
        tester,
        () => socketOf(rig).sent.any((m) => m['type'] == 'hold_off'),
        reason: 'hold_off',
      );
      await rig.close(tester);
    });

    testWidgets('the motion warning: "Keep holding" until hold_on', (
      tester,
    ) async {
      final rig = await jogRig(tester, script: FakeHoldScript.warning);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('JOG')),
      );
      await networkUntilFound(
        tester,
        find.text('Keep holding — warning the people at the machine'),
      );
      expect(rig.state.isHeld(jog(rig)), true);
      // The warning is over: the note goes, "HOLD" is back.
      await networkUntilGone(
        tester,
        find.text('Keep holding — warning the people at the machine'),
      );
      expect(find.text('HOLD'), findsOneWidget);
      await gesture.up();
      await networkUntil(
        tester,
        () => socketOf(rig).types.contains('release'),
        reason: 'the release frame',
      );
      await rig.close(tester);
    });

    testWidgets('leaving the foreground releases the hold and closes the '
        'socket; control itself is kept', (tester) async {
      final rig = await jogRig(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('JOG')),
      );
      await holdIsOn(tester, rig);
      final socket = socketOf(rig);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await networkUntil(
        tester,
        () => socket.types.contains('release') && socket.closed,
        reason: 'release and the socket to close',
      );
      expect(socket.frames.last.msg, {'type': 'release', 'id': 'h1'});
      expect(rig.state.isHeld(jog(rig)), false);
      // Control itself is kept: no release request, still the holder.
      expect(_posts(rig, '/api/remote/release'), 0);
      expect(rig.state.remoteSnapshot(rig.plcId)?.state?.isHolder, true);
      expect(rig.wakelock, [true]);

      // A finger that comes up now changes nothing; back in front, the
      // state is read again at once.
      await gesture.up();
      final reads = rig.dev.count('GET', '/api/remote/state');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await networkUntil(
        tester,
        () => rig.dev.count('GET', '/api/remote/state') > reads,
        reason: 'the state read after resume',
      );
      expect(socket.types.where((t) => t == 'hold'), hasLength(1));
      // Out of sight again, so no poll of the app is left running.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await rig.close(tester);
    });

    testWidgets('a dropped socket releases the control: "Link lost — '
        'released"', (tester) async {
      final rig = await jogRig(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('JOG')),
      );
      await holdIsOn(tester, rig);
      await tester.runAsync(rig.remote!.dropSocket);
      await networkUntilFound(tester, find.text('Link lost — released'));
      expect(rig.state.isHeld(jog(rig)), false);
      await gesture.up();
      await rig.close(tester);
    });

    testWidgets('no hold_alive for more than a second: "Link lost — '
        'released", release is sent', (tester) async {
      final rig = await jogRig(tester, script: FakeHoldScript.silent);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('JOG')),
      );
      await networkUntilFound(tester, find.text('Link lost — released'));
      expect(rig.state.isHeld(jog(rig)), false);
      final socket = socketOf(rig);
      await networkUntil(
        tester,
        () => socket.types.contains('release') && socket.closed,
        reason: 'release and the socket to close',
      );
      await gesture.up();
      await rig.close(tester);
    });

    testWidgets('the key turned to LOCAL during the hold: the control goes '
        'up with the key caption', (tester) async {
      final rig = await jogRig(tester, script: FakeHoldScript.keyLocal);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('JOG')),
      );
      await holdIsOn(tester, rig);
      // The device lets go and says the key is at LOCAL: the control is
      // inert, with the key caption under it.
      await networkUntil(
        tester,
        () =>
            rig.state.remoteSnapshot(rig.plcId)?.state?.state == 'local' &&
            rig.state.remoteCaptionFor(jog(rig)) == RemoteCaptions.keyLocal,
        reason: 'the state frame of LOCAL',
      );
      expect(rig.state.isHeld(jog(rig)), false);
      expect(
        find.descendant(
          of: find.byType(DashboardTile),
          matching: find.text(RemoteCaptions.keyLocal),
        ),
        findsWidgets,
      );
      expect(rig.wakelock, [true, false]);
      await gesture.up();
      await rig.close(tester);
    });

    testWidgets('the device could not switch the bit off: the control says '
        'to check the machine, and release_pending blocks every control', (
      tester,
    ) async {
      final rig = await jogRig(tester, script: FakeHoldScript.zeroFailed);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('JOG')),
      );
      await networkUntil(
        tester,
        () =>
            rig.state
                .remoteSnapshot(rig.plcId)
                ?.state
                ?.releasePending
                .isNotEmpty ??
            false,
        reason: 'the state with release_pending',
      );
      final label = rig.state
          .remoteSnapshot(rig.plcId)!
          .state!
          .releasePending
          .single
          .label;
      expect(
        rig.state.remoteHoldNote(jog(rig)),
        RemoteCaptions.mayStillBeOn(_fn('RC_Jog')['label'] as String),
      );
      expect(rig.state.isHeld(jog(rig)), false);
      // Every control of the source is blocked, with the caption that
      // comes before any other.
      expect(
        rig.state.remoteCaptionFor(jog(rig)),
        RemoteCaptions.releasePending(label),
      );
      expect(
        rig.state.remoteCaptionFor(rig.profile.panel[0]),
        RemoteCaptions.releasePending(label),
      );
      expect(rig.wakelock, [true, false]);
      await gesture.up();
      await rig.close(tester);
    });

    testWidgets('a hold refused by the device shows its caption', (
      tester,
    ) async {
      final rig = await jogRig(tester, script: FakeHoldScript.refusedNotHolder);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('JOG')),
      );
      await networkUntil(
        tester,
        () => rig.state.remoteHoldNote(jog(rig)) != null,
        reason: 'the refusal',
      );
      final holder =
          (rig.remote!.frame('ws_hold_refused_not_holder', 'error')['state']
                  as Map)['holder']
              as Map;
      expect(
        rig.state.remoteHoldNote(jog(rig)),
        '${holder['name']} is controlling this machine.',
      );
      expect(rig.state.isHeld(jog(rig)), false);
      await gesture.up();
      await rig.close(tester);
    });
  });

  group('a device of release 1', () {
    testWidgets('writeTag and the controls: "Update LK On…", nothing sent', (
      tester,
    ) async {
      tallScreen(tester);
      final rig = await LkOnRig.open(tester, panel: _controls);
      await tester.runAsync(
        () => realUntil(
          () => rig.state.remoteSnapshot(rig.plcId)?.supported == false,
          reason: 'the 404',
        ),
      );
      await expectLater(
        rig.state.writeTag(rig.plcId, 'RC_Setpoint', 10),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('Update LK On to control this machine from the phone.'),
          ),
        ),
      );
      await expectLater(
        rig.state.startHold(_controls(rig)[1]),
        throwsA(isA<Exception>()),
      );
      expect(rig.state.canWriteTag('RC_Jog', plcId: rig.plcId), false);
      expect(rig.state.isViewOnlyPlc(rig.plcId), true);
      expect(rig.state.holdsRemoteControl, false);
      expect(_sent(rig), isEmpty);
      await rig.close(tester);
    });
  });

  group('what the tag browser offers', () {
    testWidgets('only what the device lists, in the way it lists it', (
      tester,
    ) async {
      final rig = await LkOnRig.open(tester, remoteState: 'remote_state_local');
      await _answered(tester, rig);
      final s = rig.state;
      final id = rig.plcId;
      expect(s.canWriteTag('RC_Jog', plcId: id), true);
      expect(s.canWriteTag('RC_Setpoint', plcId: id), true);
      expect(s.canWriteTag('Line_Speed', plcId: id), false);
      // Hold: a hold-to-run button, or (one pulse per press) not a pulse.
      expect(s.remoteKindAllowed(id, 'RC_Jog', WidgetKind.button), true);
      expect(s.remoteKindAllowed(id, 'RC_Jog', WidgetKind.pulse), false);
      expect(s.remoteKindAllowed(id, 'RC_Pulse', WidgetKind.pulse), true);
      expect(s.remoteKindAllowed(id, 'RC_Pulse', WidgetKind.button), true);
      expect(s.remoteKindAllowed(id, 'RC_Setpoint', WidgetKind.input), true);
      expect(s.remoteKindAllowed(id, 'RC_Setpoint', WidgetKind.toggle), false);
      expect(s.remoteKindAllowed(id, 'Line_Speed', WidgetKind.pulse), false);
      expect(s.remoteWriteHint(id, 'RC_Jog'), isNull);
      expect(s.remoteWriteHint(id, 'Line_Speed'), RemoteCaptions.notListed);

      await _showState(tester, rig, 'remote_state_not_configured');
      expect(s.canWriteTag('RC_Jog', plcId: id), false);
      expect(s.remoteWriteHint(id, 'RC_Jog'), RemoteCaptions.notConfigured);
      await rig.close(tester);
    });
  });
}
