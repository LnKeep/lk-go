// The remote control side of the fake LK On device (release 2): the routes
// `GET /api/remote/state` and `POST /api/remote/take|release|pulse|set`,
// answering from test/fixtures/remote_control_examples.json (a copy of
// lk-on/docs/remote_control_examples.json), and a `/ws/command`
// endpoint on the same HttpServer (WebSocketTransformer.upgrade) that
// records every frame the app sends, with its timestamp, and plays the
// device's side of the `ws_hold_*` sequences. The device is reactive, not
// a recording: it answers when the app sends `hold`, `heartbeat` or
// `release`, and ends a hold itself when the heartbeats stop for 750 ms
// (the lease) — so a test that sends them too slowly sees the device let go.
//
// The tests switch the device between the `remote_state_*` examples with
// [FakeRemoteDevice.setState], and drop the socket with
// [FakeRemoteDevice.dropSocket].
//
// The payloads are the contract's `specified` examples: names, codes and
// statuses are the contract's; the texts of the app's captions are NOT
// taken from the device's messages, see lib/share/gateway_remote.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'fake_lkon_device.dart';

/// The examples file, decoded once per call.
Map<String, dynamic> loadRemoteExamples() =>
    jsonDecode(
          File('test/fixtures/remote_control_examples.json').readAsStringSync(),
        )
        as Map<String, dynamic>;

Map<String, dynamic> _copy(Object? json) =>
    jsonDecode(jsonEncode(json)) as Map<String, dynamic>;

Map<String, dynamic>? _examples;

/// The examples file, read once. Tests take every value they compare with
/// (seconds, labels, names, limits, `warned_ms`, …) from the entry they
/// use, so a re-capture of the file cannot break them; what stays literal
/// is the contract's own (captions, tag names of 10.8, code names).
Map<String, dynamic> get remoteExamples => _examples ??= loadRemoteExamples();

/// The body of the example [key], a fresh copy.
Map<String, dynamic> remoteBody(String key) =>
    _copy((remoteExamples[key] as Map)['body']);

/// The `detail` of the error example [key].
Map<String, dynamic> remoteDetail(String key) =>
    (remoteBody(key)['detail'] as Map).cast<String, dynamic>();

/// The HTTP status of the example [key].
int remoteStatus(String key) => (remoteExamples[key] as Map)['status'] as int;

/// The function [tag] of the state example [stateKey] (`remote_state_*`).
Map<String, dynamic> remoteFunction(String stateKey, String tag) {
  for (final f in remoteBody(stateKey)['functions'] as List) {
    if ((f as Map)['tag'] == tag) return f.cast<String, dynamic>();
  }
  throw StateError('$stateKey has no function $tag');
}

/// The name of the holder of the state example [stateKey].
String remoteHolderName(String stateKey) =>
    (remoteBody(stateKey)['holder'] as Map)['name'] as String;

/// What the device does when the app sends `hold`.
enum FakeHoldScript {
  /// `ws_hold_ok`: `hold_on`, `hold_alive` every 500 ms, `hold_off`
  /// `released` on `release`.
  ok,

  /// `ws_hold_warning`: `hold_warning` first, `hold_on` after the warning
  /// (shortened to [FakeRemoteDevice.warningFor]).
  warning,

  /// `hold_on`, then no `hold_alive` ever: the app must notice.
  silent,

  /// `ws_hold_key_local`: `hold_on`, then `hold_off` `key_local` after
  /// [FakeRemoteDevice.keyLocalAfter]. The frames come from that example
  /// whether it is the full sequence (`hold`, `hold_on`, `hold_off`) or an
  /// excerpt of it.
  keyLocal,

  /// `hold_on`, then `hold_off` `write_failed` with `zero_written: false`
  /// (the device could not switch the bit off) after
  /// [FakeRemoteDevice.keyLocalAfter]; the state then carries
  /// `release_pending`.
  zeroFailed,

  /// The lease journal cannot be written: an `error` frame, then `hold_off`
  /// `write_failed` with `zero_written: null` (the 1 was never written).
  journalFailed,

  /// `ws_hold_refused_not_holder`: an `error` frame.
  refusedNotHolder,
}

/// How the socket is accepted.
enum FakeSocketMode {
  normal,

  /// `ws_hold_vpn`: accepted to say why, then closed with 4003.
  vpn,

  /// `ws_hold_viewer`: refused before the upgrade (a viewer never
  /// commands).
  viewer,
}

/// One frame the app sent, with when (microseconds since the socket
/// opened).
class RecordedFrame {
  RecordedFrame(this.micros, this.msg);
  final int micros;
  final Map<String, dynamic> msg;
  String get type => msg['type'] as String;
  int get ms => micros ~/ 1000;
}

class FakeRemoteDevice {
  FakeRemoteDevice(this.dev) : examples = loadRemoteExamples() {
    dev.routes['GET /api/remote/state'] = dev.authed(
      (_) => FakeReply(200, stateBody()),
    );
    dev.routes['POST /api/remote/take'] = dev.authed(_take);
    dev.routes['POST /api/remote/release'] = dev.authed(_release);
    dev.routes['POST /api/remote/pulse'] = dev.authed(_pulse);
    dev.routes['POST /api/remote/set'] = dev.authed(_set);
    dev.upgrade = _upgrade;
    dev.onClose.add(closeSockets);
  }

  final FakeLkOnDevice dev;
  final Map<String, dynamic> examples;

  /// The `remote_state_*` example the device is in now.
  String stateKey = 'remote_state_remote';

  /// Overrides for what `take`, `pulse` and `set` answer (an example key);
  /// null: decided by the state the device is in.
  String? takeExample;
  String? pulseExample;
  String? setExample;

  /// An answer to `pulse` that is not in the examples file (a pulse cut
  /// short answers 200 with `ended_early`); wins over [pulseExample].
  FakeReply? pulseReply;

  FakeHoldScript script = FakeHoldScript.ok;
  FakeSocketMode socketMode = FakeSocketMode.normal;

  /// The motion warning of [FakeHoldScript.warning], and how long after
  /// `hold_on` [FakeHoldScript.keyLocal] turns the key.
  Duration warningFor = const Duration(milliseconds: 600);
  Duration keyLocalAfter = const Duration(milliseconds: 300);

  /// `hold_alive` period (the contract's 500 ms).
  Duration aliveEvery = const Duration(milliseconds: 500);

  /// How long without a heartbeat before the device lets go (the
  /// contract's 750 ms). Widget tests, whose timers run on the widget
  /// tester's fake clock, make it long; the driver tests keep it.
  Duration lease = const Duration(milliseconds: 750);

  /// Edits every state body before it is sent (a viewer session, a
  /// function the examples do not have).
  void Function(Map<String, dynamic> body)? tweak;

  final List<FakeCommandSocket> sockets = [];

  FakeCommandSocket get socket => sockets.last;

  /// A reply taken from the remote control examples file.
  FakeReply _example(String name) => FakeReply.example(examples, name);

  /// A fresh copy of the body of the state example the device is in.
  Map<String, dynamic> stateBody([String? key]) {
    final body = _copy((examples[key ?? stateKey] as Map)['body']);
    tweak?.call(body);
    return body;
  }

  /// Switches the device to another `remote_state_*` example; open sockets
  /// are told (a `state` frame), the way the device broadcasts a change.
  void setState(String key, {bool push = true}) {
    stateKey = key;
    if (push) {
      for (final s in sockets) {
        s.sendState();
      }
    }
  }

  /// The device closes the socket (the link dropped).
  Future<void> dropSocket() => socket.ws.close(WebSocketStatus.goingAway);

  void closeSockets() {
    for (final s in sockets) {
      s.stop();
      unawaited(s.ws.close().catchError((Object _) {}));
    }
  }

  /// The first device frame of [type] in the example [key]'s sequence.
  Map<String, dynamic> frame(String key, String type) => frameFrom([key], type);

  /// The first device frame of [type] in the first of the examples [keys]
  /// that has one — so a sequence that is only an excerpt, or a full one,
  /// serves alike.
  Map<String, dynamic> frameFrom(List<String> keys, String type) {
    for (final key in keys) {
      final sequence = (examples[key] as Map)['sequence'] as List;
      for (final step in sequence) {
        final msg = (step as Map)['msg'] as Map;
        if (step['from'] == 'device' && msg['type'] == type) return _copy(msg);
      }
    }
    throw StateError('${keys.join(', ')} have no device frame of type $type');
  }

  bool get _holding => const {
    'remote_state_controlled_you',
    'remote_state_holding',
    'remote_state_warning',
  }.contains(stateKey);

  List<Map<String, dynamic>> get _functions => [
    for (final f in (stateBody()['functions'] as List))
      (f as Map).cast<String, dynamic>(),
  ];

  FakeReply _take(FakeRequest req) {
    final key =
        takeExample ??
        switch (stateKey) {
          'remote_state_remote' => 'remote_take_ok',
          'remote_state_controlled_you' ||
          'remote_state_holding' ||
          'remote_state_warning' => 'remote_take_ok',
          'remote_state_local' => 'remote_take_key_local',
          'remote_state_key_unknown' => 'remote_take_key_unknown',
          'remote_state_not_configured' => 'remote_take_not_configured',
          'remote_state_turn_needed_timeout' => 'remote_take_expired',
          'remote_state_turn_needed_restart' => 'remote_take_expired_restart',
          'remote_state_controlled_other' => 'remote_take_not_holder',
          'remote_state_viewer_vpn' => 'remote_take_vpn',
          _ => 'remote_take_key_local',
        };
    if (key == 'remote_take_ok' && stateKey == 'remote_state_remote') {
      setState('remote_state_controlled_you');
    }
    return _example(key);
  }

  FakeReply _release(FakeRequest req) {
    if (_holding) {
      setState('remote_state_remote');
      return _example('remote_release_ok');
    }
    return _example('remote_release_not_holder');
  }

  Map<String, dynamic>? _function(Object? tag) {
    for (final f in _functions) {
      if (f['tag'] == tag) return f;
    }
    return null;
  }

  FakeReply _pulse(FakeRequest req) {
    final reply = pulseReply;
    if (reply != null) return reply;
    final override = pulseExample;
    if (override != null) return _example(override);
    if (!_holding) return _example('remote_pulse_no_holder');
    final function = _function((req.body as Map?)?['tag']);
    if (function == null) return _example('remote_pulse_not_allowed');
    if (function['mode'] != 'pulse') {
      return _example('remote_pulse_wrong_mode');
    }
    return _example('remote_pulse_ok');
  }

  FakeReply _set(FakeRequest req) {
    final override = setExample;
    if (override != null) return _example(override);
    if (!_holding) return _example('remote_pulse_no_holder');
    final body = (req.body as Map?) ?? const {};
    final function = _function(body['tag']);
    if (function == null) return _example('remote_pulse_not_allowed');
    if (function['mode'] != 'setpoint') {
      return _example('remote_pulse_wrong_mode');
    }
    final number = num.tryParse('${body['value']}');
    final min = function['min'] as num?;
    final max = function['max'] as num?;
    if (function['kind'] == 'number' &&
        (number == null ||
            (min != null && number < min) ||
            (max != null && number > max))) {
      return _example('remote_set_out_of_range');
    }
    return _example('remote_set_ok');
  }

  Future<bool> _upgrade(HttpRequest req) async {
    if (req.uri.path != '/ws/command' ||
        !WebSocketTransformer.isUpgradeRequest(req)) {
      return false;
    }
    final auth = req.headers.value('authorization');
    if (auth != 'Bearer ${dev.validToken}' ||
        socketMode == FakeSocketMode.viewer) {
      // Closed before it is accepted: a viewer never commands.
      req.response.statusCode = auth == null ? 401 : 403;
      await req.response.close();
      return true;
    }
    final ws = await WebSocketTransformer.upgrade(req);
    sockets.add(FakeCommandSocket(this, ws, authorization: auth!));
    return true;
  }
}

/// One accepted `/ws/command` connection.
class FakeCommandSocket {
  FakeCommandSocket(this.device, this.ws, {required this.authorization}) {
    clock.start();
    ws.listen(_onMessage, onDone: _onDone, onError: (_) {});
    if (device.socketMode == FakeSocketMode.vpn) {
      send(device.frame('ws_hold_vpn', 'error'));
      unawaited(ws.close(4003));
    } else {
      sendState();
    }
  }

  final FakeRemoteDevice device;
  final WebSocket ws;

  /// The Authorization header the app sent.
  final String authorization;
  final Stopwatch clock = Stopwatch();

  /// Everything the app sent.
  final List<RecordedFrame> frames = [];

  /// Everything the device sent.
  final List<Map<String, dynamic>> sent = [];

  /// True once the app (or the device) closed the connection.
  bool closed = false;
  int? closeCode;

  String? _holdId;
  String? _holdTag;
  bool _on = false;
  final Stopwatch _beat = Stopwatch();
  Timer? _lease;
  Timer? _alive;
  Timer? _later;

  List<String> get types => [for (final f in frames) f.type];

  int count(String type) => frames.where((f) => f.type == type).length;

  /// Gaps between consecutive `hold` / `heartbeat` frames, in
  /// milliseconds.
  List<double> get beatGapsMs {
    final beats = [
      for (final f in frames)
        if (f.type == 'hold' || f.type == 'heartbeat') f.micros,
    ];
    return [
      for (var i = 1; i < beats.length; i++) (beats[i] - beats[i - 1]) / 1000,
    ];
  }

  void send(Map<String, dynamic> msg) {
    if (closed) return;
    try {
      ws.add(jsonEncode(msg));
      sent.add(msg);
    } on StateError {
      // The socket is closing (the device just closed it with 4003).
    }
  }

  void sendState() => send({'type': 'state', 'state': device.stateBody()});

  void stop() {
    _lease?.cancel();
    _alive?.cancel();
    _later?.cancel();
    _lease = _alive = _later = null;
  }

  void _onDone() {
    closed = true;
    closeCode = ws.closeCode;
    stop();
  }

  void _onMessage(Object? event) {
    if (event is! String) return;
    final msg = (jsonDecode(event) as Map).cast<String, dynamic>();
    frames.add(RecordedFrame(clock.elapsedMicroseconds, msg));
    // A socket closed for being over a remote connection does nothing.
    if (device.socketMode == FakeSocketMode.vpn) return;
    switch (msg['type']) {
      case 'hold':
        _hold(msg);
      case 'heartbeat':
        _beat
          ..reset()
          ..start();
      case 'release':
        if (_holdId != null) _end('released', zero: _on ? true : null);
      case 'ping':
        send({'type': 'pong'});
    }
  }

  Map<String, dynamic> _patched(Map<String, dynamic> frame) {
    if (frame.containsKey('id')) frame['id'] = _holdId;
    if (frame.containsKey('tag')) frame['tag'] = _holdTag;
    return frame;
  }

  void _hold(Map<String, dynamic> msg) {
    _holdId = msg['id'] as String?;
    _holdTag = msg['tag'] as String?;
    _beat
      ..reset()
      ..start();
    switch (device.script) {
      case FakeHoldScript.refusedNotHolder:
        final error = _patched(
          device.frame('ws_hold_refused_not_holder', 'error'),
        );
        send(error);
        _holdId = null;
        return;
      case FakeHoldScript.warning:
        final warning = _patched(
          device.frame('ws_hold_warning', 'hold_warning'),
        )..['warning_ms'] = device.warningFor.inMilliseconds;
        device.setState('remote_state_warning', push: false);
        send(warning);
        sendState();
        _later = Timer(device.warningFor, _turnOn);
      case FakeHoldScript.journalFailed:
        // The device could not write its lease journal: it says so, then
        // ends the hold without ever having written the 1.
        final detail =
            ((device.examples['remote_pulse_write_failed'] as Map)['body']
                    as Map)['detail']
                as Map;
        send({
          'type': 'error',
          'id': _holdId,
          'code': 'write_failed',
          'message': detail['message'],
          'state': device.stateBody(),
        });
        _end('write_failed', zero: null);
        return;
      case FakeHoldScript.ok ||
          FakeHoldScript.silent ||
          FakeHoldScript.keyLocal ||
          FakeHoldScript.zeroFailed:
        _turnOn();
    }
    // The lease: three missed heartbeats and the device lets go.
    _lease = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (_holdId != null && _beat.elapsed > device.lease) {
        _end('lease_expired', zero: _on ? true : null);
      }
    });
  }

  void _turnOn() {
    if (_holdId == null) return;
    _on = true;
    device.setState('remote_state_holding', push: false);
    send(
      _patched(
        device.frameFrom(['ws_hold_key_local', 'ws_hold_ok'], 'hold_on'),
      ),
    );
    sendState();
    if (device.script != FakeHoldScript.silent) {
      _alive = Timer.periodic(device.aliveEvery, (t) {
        send(
          _patched(device.frame('ws_hold_ok', 'hold_alive'))
            ..['held_ms'] = t.tick * device.aliveEvery.inMilliseconds,
        );
      });
    }
    if (device.script == FakeHoldScript.keyLocal) {
      _later = Timer(device.keyLocalAfter, () => _end('key_local', zero: true));
    }
    if (device.script == FakeHoldScript.zeroFailed) {
      _later = Timer(
        device.keyLocalAfter,
        () => _end('write_failed', zero: false),
      );
    }
  }

  void _end(String reason, {bool? zero}) {
    if (_holdId == null) return;
    final off =
        _patched(
            device.frameFrom(
              reason == 'key_local'
                  ? ['ws_hold_key_local', 'ws_hold_ok']
                  : ['ws_hold_ok'],
              'hold_off',
            ),
          )
          ..['reason'] = reason
          ..['zero_written'] = zero;
    stop();
    _on = false;
    send(off);
    _holdId = null;
    device.setState(switch ((reason, zero)) {
      ('key_local', _) => 'remote_state_local',
      // The 0 could not be written: the device says it may still be on.
      ('write_failed', false) => 'remote_state_release_pending',
      _ => 'remote_state_controlled_you',
    }, push: false);
    sendState();
  }
}
