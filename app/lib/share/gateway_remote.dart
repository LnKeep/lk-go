/// Remote control through a LineKeeper device ("LK On"), behind the key
/// switch on the device. Platform-neutral on purpose (no dart:io), so app
/// state can hold all of it on every build target; the socket itself is
/// opened by `gateway_remote_socket.dart`.
///
/// Contract: lk-on/docs/REMOTE_CONTROL_CONTRACT.md — §2.2 and §10.1
/// (the state), §10.2 (refusals), §7.3 (the hold socket), §11.2 (captions),
/// §11.5 (disclaimers), §14 (this app) and §19 I4/I5.
///
/// LineKeeper is not a safety function and the phone is not an emergency
/// stop: nothing here tries to make a machine safe, it only makes a remote
/// command expected, visible and stoppable by the people at the machine.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../model/models.dart' show WidgetKind;
import 'gateway_errors.dart';

// ---------------------------------------------------------------------------
// Captions (§11.2, I4)
// ---------------------------------------------------------------------------

/// Every text the user reads about remote control, word for word as the
/// contract has it. The device's own message is shown only where §11.2
/// says "the device message".
abstract final class RemoteCaptions {
  /// A device without `/api/remote/state` (release 1): view only.
  static const String updateDevice =
      'Update LK On to control this machine from the phone.';

  /// Between connecting and the device's first answer.
  static const String checking = 'Checking remote control on the device…';

  static const String notConfigured =
      'Remote control is not set up on this device. An administrator '
      'assigns a key switch input in Settings → Hardware → Remote control.';

  static const String keyLocal =
      'Turn the key switch to REMOTE on the device to control from this '
      'phone.';

  static const String keyUnknown =
      'The device cannot read its key switch, so remote control is off. '
      'Check the key switch wiring (or the PLC connection, if the key is a '
      'PLC tag).';

  static const String takeControl = 'Take control to send commands.';

  static const String busy = 'Another command is still running.';

  static const String vpnReadOnly =
      'Commands are never sent over a remote connection (Tailscale or a '
      'proxy). Use the plant network.';

  static const String plcOffline = 'The device is not connected to a PLC.';

  static const String notListed =
      "This tag is not on the device's remote control list.";

  /// Amendment I4: shown instead of "Take control" for a Viewer.
  static const String viewer =
      'This phone is signed in as Viewer, which is read-only. Sign in as '
      'Operator or Administrator to control this machine.';

  /// The device screen writes directly (`not_allowed` from `take`).
  static const String screenOrigin =
      'The device screen writes directly; remote control is taken from a '
      'phone or a computer on the plant network.';

  /// Always visible while this phone holds control.
  static const String notAnEmergencyStop = 'Not an emergency stop.';

  static const String holdWarning =
      'Keep holding — warning the people at the machine';

  static const String linkLost = 'Link lost — released';

  static const String openDeviceSettings = 'Open device settings';
  static const String takeControlButton = 'Take control';
  static const String releaseControlButton = 'Release control';

  static String controlledBy(String name) =>
      '$name is controlling this '
      'machine.';

  static String outOfRange(num min, num max) =>
      'Enter a value from ${_num(min)} to ${_num(max)}.';

  static String releasePending(String label) =>
      'The device could not confirm that $label was switched off. Remote '
      'control is blocked until it is. Check the machine.';

  /// A pulse the device stopped before it was done, for a reason without
  /// a caption of its own.
  static const String pulseStopped = 'The pulse was stopped early.';

  /// A widget whose kind does not fit what the device made of the tag.
  static String wrongMode(String label, String mode) =>
      'On this device $label is a $mode function.';

  static String mayStillBeOn(String label) =>
      '$label may still be ON in the PLC. Check the machine.';

  /// The device's wording for a window that is over, by `reason` (§10.2).
  static String expired(String? reason) {
    const turn = 'Turn the key to LOCAL and back to REMOTE.';
    return switch (reason) {
      'restart' => 'The device restarted. $turn',
      'cancelled' => 'Remote control was cancelled at the device. $turn',
      'config_changed' => 'The remote control settings changed. $turn',
      'plc_changed' => 'The device changed its PLC connection. $turn',
      'key_lost' => 'The key switch could not be read for a moment. $turn',
      'release_failed' => 'A command could not be switched off. $turn',
      _ => 'Remote control timed out. $turn',
    };
  }

  /// §11.5 — shown in the remote sheet, always, word for word.
  static const List<String> disclaimers = [
    "LineKeeper is not a safety function. People are protected by the "
        "machine's emergency stop, guards and interlocks.",
    'The phone is not an emergency stop. Keep a real emergency stop within '
        'reach at the machine.',
    'The key on this device does not see a phone that writes to the PLC '
        'directly (LineKeeper Go connected straight to the PLC). Only a key '
        'wired into the PLC program stops that.',
    'A machine-safety specialist must review this setup before any '
        'function that moves the machine is enabled.',
  ];

  static String _num(num v) =>
      v == v.roundToDouble() ? v.round().toString() : v.toString();
}

// ---------------------------------------------------------------------------
// The state (§10.1)
// ---------------------------------------------------------------------------

String? _str(Object? v) => v is String ? v : null;
int? _int(Object? v) => v is num ? v.toInt() : null;
bool _bool(Object? v) => v == true;

class RemoteHolder {
  const RemoteHolder({
    required this.name,
    required this.role,
    required this.client,
  });

  factory RemoteHolder.fromJson(Map json) => RemoteHolder(
    name: _str(json['name']) ?? '',
    role: _str(json['role']) ?? '',
    client: _str(json['client']) ?? '',
  );

  final String name;
  final String role;

  /// `lkgo` (a phone) or `web` (a browser).
  final String client;
}

/// This caller, as the device sees it.
class RemoteYou {
  const RemoteYou({
    this.origin = '',
    this.role = '',
    this.isHolder = false,
    this.mayTake = false,
    this.screenProven = false,
  });

  factory RemoteYou.fromJson(Object? json) => json is Map
      ? RemoteYou(
          origin: _str(json['origin']) ?? '',
          role: _str(json['role']) ?? '',
          isHolder: _bool(json['is_holder']),
          mayTake: _bool(json['may_take']),
          screenProven: _bool(json['screen_proven']),
        )
      : const RemoteYou();

  /// `lan`, `screen` or `vpn`.
  final String origin;

  /// `viewer`, `operator` or `engineer`.
  final String role;
  final bool isHolder;
  final bool mayTake;
  final bool screenProven;
}

/// One thing the device lets a remote caller do (§8.2, without the
/// confirmation fields).
class RemoteFunction {
  const RemoteFunction({
    required this.tag,
    required this.label,
    required this.mode,
    this.motion = true,
    this.pulseMs,
    this.kind,
    this.min,
    this.max,
    this.unit,
  });

  factory RemoteFunction.fromJson(Map json) {
    final tag = _str(json['tag']) ?? '';
    return RemoteFunction(
      tag: tag,
      label: _str(json['label']) ?? tag,
      mode: _str(json['mode']) ?? '',
      // Unknown means it may move the machine.
      motion: json['motion'] != false,
      pulseMs: _int(json['pulse_ms']),
      kind: _str(json['kind']),
      min: json['min'] is num ? json['min'] as num : null,
      max: json['max'] is num ? json['max'] as num : null,
      unit: _str(json['unit']),
    );
  }

  final String tag;
  final String label;

  /// `pulse`, `hold` or `setpoint`.
  final String mode;
  final bool motion;
  final int? pulseMs;

  /// Setpoints only: `number` or `bool`.
  final String? kind;
  final num? min;
  final num? max;
  final String? unit;

  bool get isHold => mode == 'hold';
  bool get isPulse => mode == 'pulse';
  bool get isSetpoint => mode == 'setpoint';
  bool get isBoolSetpoint => isSetpoint && kind == 'bool';
  bool get isNumberSetpoint => isSetpoint && kind == 'number';
}

/// A bit the device could not confirm it switched off (§7.5).
class RemoteReleasePending {
  const RemoteReleasePending({
    required this.id,
    required this.tag,
    required this.label,
  });

  factory RemoteReleasePending.fromJson(Map json) {
    final tag = _str(json['tag']) ?? '';
    return RemoteReleasePending(
      id: _str(json['id']) ?? '',
      tag: tag,
      label: _str(json['label']) ?? tag,
    );
  }

  final String id;
  final String tag;
  final String label;
}

/// `GET /api/remote/state` (also the body of every refusal's `state`, of
/// `take` and `release`, and of the hold socket's `state` frames).
class RemoteState {
  const RemoteState({
    required this.configured,
    required this.state,
    this.reason,
    this.key = 'unknown',
    this.keyDetail,
    this.remainingS,
    this.timerMin = 0,
    this.holder,
    this.you = const RemoteYou(),
    this.holdingTags = const [],
    this.warningSeconds = 0,
    this.warningDue = false,
    this.warningTag,
    this.warningLabel,
    this.warningRemainingMs,
    this.functions = const [],
    this.releasePending = const [],
    this.heartbeatMs = 200,
    this.seq = 0,
  });

  /// Tolerant: unknown fields are ignored, missing ones take quiet
  /// defaults. A body that is not an object, or has no `state`, is a
  /// [FormatException].
  factory RemoteState.fromJson(Object? json) {
    if (json is! Map || json['state'] is! String) {
      throw const FormatException('Not a remote control state.');
    }
    final warning = json['warning'] is Map ? json['warning'] as Map : const {};
    final active = warning['active'] is Map ? warning['active'] as Map : null;
    final limits = json['limits'] is Map ? json['limits'] as Map : const {};
    // The countdown of the warning is the device's own: its end minus its
    // own clock at the time of the answer — never the phone's clock.
    final endsAt = DateTime.tryParse(_str(active?['ends_at']) ?? '');
    final now = DateTime.tryParse(_str(json['server_time']) ?? '');
    return RemoteState(
      configured: _bool(json['configured']),
      state: json['state'] as String,
      reason: _str(json['reason']),
      key: _str(json['key']) ?? 'unknown',
      keyDetail: _str(json['key_detail']),
      remainingS: _int(json['remaining_s']),
      timerMin: _int(json['timer_min']) ?? 0,
      holder: json['holder'] is Map
          ? RemoteHolder.fromJson(json['holder'] as Map)
          : null,
      you: RemoteYou.fromJson(json['you']),
      holdingTags: [
        for (final h in (json['holds'] as List? ?? const []))
          if (h is Map && _str(h['tag']) != null) _str(h['tag'])!,
      ],
      warningSeconds: _int(warning['seconds']) ?? 0,
      warningDue: _bool(warning['due']),
      warningTag: _str(active?['tag']),
      warningLabel: _str(active?['label']),
      warningRemainingMs: active == null
          ? null
          : (endsAt != null && now != null
                ? endsAt.difference(now).inMilliseconds
                : null),
      functions: [
        for (final f in (json['functions'] as List? ?? const []))
          if (f is Map) RemoteFunction.fromJson(f),
      ],
      releasePending: [
        for (final p in (json['release_pending'] as List? ?? const []))
          if (p is Map) RemoteReleasePending.fromJson(p),
      ],
      heartbeatMs: _int(limits['heartbeat_ms']) ?? 200,
      seq: _int(json['seq']) ?? 0,
    );
  }

  final bool configured;

  /// `not_configured`, `local`, `turn_needed`, `remote` or `controlled`.
  final String state;

  /// Why `turn_needed`: `restart`, `timeout`, `cancelled`, `config_changed`,
  /// `plc_changed`, `key_lost` or `release_failed`.
  final String? reason;

  /// The key reading: `local`, `remote` or `unknown`.
  final String key;
  final String? keyDetail;

  /// Seconds left of the window by the device's clock.
  final int? remainingS;
  final int timerMin;
  final RemoteHolder? holder;
  final RemoteYou you;
  final List<String> holdingTags;
  final int warningSeconds;

  /// A motion command would be preceded by the warning now.
  final bool warningDue;

  /// The motion warning that is running: what it is for and the device's
  /// own countdown (milliseconds left when the answer was made).
  final String? warningTag;
  final String? warningLabel;
  final int? warningRemainingMs;
  final List<RemoteFunction> functions;
  final List<RemoteReleasePending> releasePending;
  final int heartbeatMs;
  final int seq;

  bool get warningActive => warningTag != null;

  /// This phone holds control right now (§14: `controlled` and
  /// `you.is_holder`).
  bool get isHolder => state == 'controlled' && you.isHolder;

  RemoteFunction? functionFor(String tag) {
    for (final f in functions) {
      if (f.tag == tag) return f;
    }
    return null;
  }
}

/// What the app knows about a device's remote control: its last state,
/// when it was received (so the countdown runs on the phone's monotonic
/// clock from there, never against the device's `expires_at`), or that the
/// device has none.
class RemoteSnapshot {
  RemoteSnapshot(RemoteState this.state) : supported = true;

  /// The device answered 404: release 1, view only.
  RemoteSnapshot.unsupported() : state = null, supported = false;

  final RemoteState? state;
  final bool supported;
  final Stopwatch _age = Stopwatch()..start();

  /// Seconds left of the window: the device's `remaining_s` minus what
  /// passed on this phone since the answer, rounded up.
  int? get remainingSeconds {
    final left = state?.remainingS;
    if (left == null) return null;
    final ms = left * 1000 - _age.elapsedMilliseconds;
    return ms <= 0 ? 0 : (ms / 1000).ceil();
  }

  /// Milliseconds left of the running motion warning, the same way.
  int? get warningMsLeft {
    final left = state?.warningRemainingMs;
    if (left == null) return null;
    final ms = left - _age.elapsedMilliseconds;
    return ms <= 0 ? 0 : ms;
  }
}

/// "12:40" for 760 seconds.
String formatCountdown(int seconds) {
  final m = seconds ~/ 60;
  final s = seconds % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

// ---------------------------------------------------------------------------
// Refusals (§10.2) and their captions
// ---------------------------------------------------------------------------

/// The device refusing a remote command it understood: `code`, its own
/// `message` and the caller's `state` at that moment. Never an auth
/// failure and never a reason to sign out; a 401 stays a
/// [GatewayAuthException].
class RemoteRefusal extends GatewayException {
  RemoteRefusal({
    required String code,
    required String message,
    int? status,
    this.state,
    this.min,
    this.max,
    Map<String, Object?>? detailMap,
  }) : super(message, status: status, code: code, detailMap: detailMap);

  /// From a [GatewayException] the HTTP layer raised for a 4xx / 5xx that
  /// carried `detail.code`.
  factory RemoteRefusal.fromException(GatewayException e) {
    final detail = e.detailMap ?? const {};
    RemoteState? state;
    try {
      state = detail['state'] == null
          ? null
          : RemoteState.fromJson(detail['state']);
    } on FormatException {
      state = null;
    }
    return RemoteRefusal(
      code: e.code ?? 'error',
      message: e.message,
      status: e.status,
      state: state,
      min: detail['min'] is num ? detail['min'] as num : null,
      max: detail['max'] is num ? detail['max'] as num : null,
      detailMap: e.detailMap,
    );
  }

  final RemoteState? state;

  /// `out_of_range` only.
  final num? min;
  final num? max;

  /// What the user reads: the §11.2 caption where the contract has one,
  /// else the device's own message (amendment I5).
  String get caption => remoteRefusalCaption(this);
}

/// The text for a refusal. §11.2 where one is defined; the device's
/// `message` for `not_allowed`, `expired` and every code without a
/// caption (`viewer_not_allowed`, `safety_blocked`, …).
String remoteRefusalCaption(RemoteRefusal r) {
  final state = r.state;
  switch (r.code) {
    case 'remote_not_configured':
      return RemoteCaptions.notConfigured;
    case 'key_local':
      return state?.key == 'unknown'
          ? RemoteCaptions.keyUnknown
          : RemoteCaptions.keyLocal;
    case 'not_holder':
      final holder = state?.holder;
      return holder == null
          ? RemoteCaptions.takeControl
          : RemoteCaptions.controlledBy(holder.name);
    case 'out_of_range':
      final min = r.min;
      final max = r.max;
      return min != null && max != null
          ? RemoteCaptions.outOfRange(min, max)
          : r.message;
    case 'busy':
      return RemoteCaptions.busy;
    case 'release_pending':
      final pending = state?.releasePending;
      return pending == null || pending.isEmpty
          ? r.message
          : RemoteCaptions.releasePending(pending.first.label);
    case 'vpn_read_only':
      return RemoteCaptions.vpnReadOnly;
    case 'viewer_read_only':
      return RemoteCaptions.viewer;
    case 'plc_offline':
      return RemoteCaptions.plcOffline;
    case 'remote_unavailable':
      return RemoteCaptions.updateDevice;
    default:
      // write_failed (the device's message already says what the PLC
      // refused — contract §19 I13), expired, not_allowed,
      // screen_not_paired, safety_blocked, release-1
      // codes, anything new: the device knows best.
      return r.message;
  }
}

// ---------------------------------------------------------------------------
// Enabling rules (§14)
// ---------------------------------------------------------------------------

/// Whether a control may send now, and if not, why — the caption that
/// goes under it.
class RemoteControlCheck {
  const RemoteControlCheck.enabled(this.function)
    : enabled = true,
      caption = null;
  const RemoteControlCheck.disabled(this.caption)
    : enabled = false,
      function = null;

  final bool enabled;
  final String? caption;

  /// The function the control runs when [enabled].
  final RemoteFunction? function;
}

/// Why nothing can be sent to this device right now, whatever the control:
/// the first applicable caption, or null when this phone holds control and
/// nothing blocks it. `release_pending` goes before every other caption
/// (§10.1).
String? remoteBlockCaption(RemoteState s) {
  if (s.releasePending.isNotEmpty) {
    return RemoteCaptions.releasePending(s.releasePending.first.label);
  }
  if (!s.configured || s.state == 'not_configured') {
    return RemoteCaptions.notConfigured;
  }
  // Over a remote connection nothing is possible, whatever the key says.
  if (s.you.origin == 'vpn') return RemoteCaptions.vpnReadOnly;
  if (s.you.origin == 'screen') return RemoteCaptions.screenOrigin;
  switch (s.state) {
    case 'local':
      return s.key == 'unknown'
          ? RemoteCaptions.keyUnknown
          : RemoteCaptions.keyLocal;
    case 'turn_needed':
      return RemoteCaptions.expired(s.reason);
    case 'remote':
      return s.you.role == 'viewer'
          ? RemoteCaptions.viewer
          : RemoteCaptions.takeControl;
    case 'controlled':
      if (s.you.isHolder) return null;
      final holder = s.holder;
      return holder == null
          ? RemoteCaptions.takeControl
          : RemoteCaptions.controlledBy(holder.name);
    default:
      return RemoteCaptions.checking;
  }
}

/// True when a widget of [kind] can run [function]: `button` (hold to run)
/// a hold or a pulse; `pulse` a pulse; `toggle` and `latch` a bool
/// setpoint; `input` a number setpoint.
bool remoteKindFits(WidgetKind kind, RemoteFunction function) => switch (kind) {
  WidgetKind.button => function.isHold || function.isPulse,
  WidgetKind.pulse => function.isPulse,
  WidgetKind.toggle || WidgetKind.latch => function.isBoolSetpoint,
  WidgetKind.input => function.isNumberSetpoint,
  _ => false,
};

/// The enabling rules of §14 for one control. [supported] is whether the
/// device has answered `/api/remote/state` at all (false = 404, null = not
/// yet); [state] is its last answer; [busy] a command of this phone that
/// is still running.
RemoteControlCheck checkRemoteControl({
  required bool? supported,
  required RemoteState? state,
  required WidgetKind kind,
  required String tag,
  bool busy = false,
}) {
  if (supported == false) {
    return const RemoteControlCheck.disabled(RemoteCaptions.updateDevice);
  }
  if (supported == null || state == null) {
    return const RemoteControlCheck.disabled(RemoteCaptions.checking);
  }
  final blocked = remoteBlockCaption(state);
  if (blocked != null) return RemoteControlCheck.disabled(blocked);
  final function = state.functionFor(tag);
  if (function == null) {
    return const RemoteControlCheck.disabled(RemoteCaptions.notListed);
  }
  if (!remoteKindFits(kind, function)) {
    return RemoteControlCheck.disabled(
      RemoteCaptions.wrongMode(function.label, function.mode),
    );
  }
  if (busy) return const RemoteControlCheck.disabled(RemoteCaptions.busy);
  return RemoteControlCheck.enabled(function);
}

// ---------------------------------------------------------------------------
// Commands
// ---------------------------------------------------------------------------

/// `POST /api/remote/pulse` answered.
class RemotePulseResult {
  const RemotePulseResult({
    required this.pulseMs,
    required this.warnedMs,
    this.endedEarly,
  });
  final int pulseMs;

  /// How long the device warned the people at the machine first.
  final int warnedMs;

  /// Set when the key, the window or the holder cut the pulse short: the
  /// device still answers 200, with `ended_early` and the reason (those
  /// of `hold_off.reason`). Never a completed pulse.
  final String? endedEarly;
}

/// What the user reads when the device cut a pulse short ([reason] as in
/// `hold_off.reason`): the caption of the key or of the finished window
/// where there is one, else "The pulse was stopped early."
String remoteEndedEarlyCaption(String reason) => switch (reason) {
  'key_local' => RemoteCaptions.keyLocal,
  'timeout' ||
  'key_lost' ||
  'cancelled' ||
  'config_changed' ||
  'plc_changed' => RemoteCaptions.expired(reason),
  _ => RemoteCaptions.pulseStopped,
};

/// `POST /api/remote/set` answered.
class RemoteSetResult {
  const RemoteSetResult({required this.value, required this.warnedMs});
  final Object? value;
  final int warnedMs;
}

/// A pulse on its way: the device warns the people at the machine first
/// (a few seconds, while the call waits), then pulses.
class RemotePulseProgress {
  RemotePulseProgress({required this.label, required this.warnSeconds});

  final String label;

  /// How long the device will warn first; 0 when no warning is due.
  final int warnSeconds;
  final Stopwatch _since = Stopwatch()..start();

  /// Whole seconds of the warning that are left, counted on this phone
  /// from the moment the pulse was sent; 0 when there is none (any more).
  int get warnSecondsLeft {
    final ms = warnSeconds * 1000 - _since.elapsedMilliseconds;
    return ms <= 0 ? 0 : (ms / 1000).ceil();
  }
}

/// What the app needs of a device that may offer remote control. The
/// driver implements it; app state holds only this.
abstract interface class RemoteAccess {
  /// null: the device has not answered `/api/remote/state` yet; false: it
  /// answered 404 (software from before remote control); true: it knows
  /// remote control (configured or not — see [lastRemoteState]).
  bool? get remoteSupported;

  RemoteState? get lastRemoteState;

  /// Every state the device sent, from whatever call or socket frame.
  Stream<RemoteState> get remoteStates;

  /// `GET /api/remote/state`; null when the device has no such route.
  Future<RemoteState?> remoteState();

  /// Becomes the holder. [name] is shown on the machine's screen.
  Future<RemoteState> take(String name);

  /// Ends this phone's control (and every hold). Never an error for a phone
  /// that was not the holder.
  Future<RemoteState?> release();

  /// Exactly one request; returns when the device is done, which includes
  /// the warning before motion.
  Future<RemotePulseResult> pulse(String tag);

  Future<RemoteSetResult> setValue(String tag, Object value);

  /// Starts a hold over the command socket: finger down. The returned hold
  /// reports how it goes; [RemoteHold.end] is finger up.
  RemoteHold holdStart(String tag, {String? label});

  /// Releases every hold and closes the command socket (the app leaves the
  /// foreground, control ends, the equipment closes). Control itself is
  /// kept.
  Future<void> releaseHolds();
}

// ---------------------------------------------------------------------------
// Hold to run over /ws/command (§7.3)
// ---------------------------------------------------------------------------

enum RemoteHoldPhase { starting, warning, on, ended }

/// One finger-down on a hold function.
class RemoteHold extends ChangeNotifier {
  RemoteHold._(this.id, this.tag, this.label, this._socket);

  /// A hold the app refused before it started (nothing was sent).
  RemoteHold._refused(RemoteRefusal this.refusal)
    : id = '',
      tag = '',
      label = '',
      _socket = null,
      phase = RemoteHoldPhase.ended,
      endReason = 'refused';

  final String id;
  final String tag;

  /// What the device calls the function (the tag when unknown).
  final String label;
  final RemoteCommandSocket? _socket;

  RemoteHoldPhase phase = RemoteHoldPhase.starting;

  /// Milliseconds of motion warning the device announced.
  int? warningMs;

  /// The device's `hold_off` reason, or a local one (`app_left`,
  /// `refused`, `link_lost`).
  String? endReason;

  /// `true`: the 0 is confirmed. `false`: it failed — the bit may still be
  /// on. null: it was never written, or the phone does not know.
  bool? zeroWritten;
  RemoteRefusal? refusal;

  /// No `hold_alive` for too long, or the socket went: the device releases
  /// by itself; the phone says so.
  bool linkLost = false;

  /// Finger up (or the app left): release was asked.
  bool fingerUp = false;

  bool _sent = false;
  final Stopwatch _since = Stopwatch();
  final Stopwatch _alive = Stopwatch();
  final Stopwatch _releaseSent = Stopwatch();

  bool get isOver => phase == RemoteHoldPhase.ended;

  /// The control looks pressed: the finger is down and the hold lives.
  bool get isPressed => !isOver && !fingerUp;

  /// Finger up. Idempotent.
  void end() => _socket?.release(this);

  /// What to say next to the control, or null.
  String? get note {
    if (phase == RemoteHoldPhase.warning) return RemoteCaptions.holdWarning;
    if (!isOver) return null;
    final failed = refusal;
    if (failed != null) return failed.caption;
    if (zeroWritten == false) return RemoteCaptions.mayStillBeOn(label);
    if (linkLost) return RemoteCaptions.linkLost;
    return switch (endReason) {
      'lease_expired' => RemoteCaptions.linkLost,
      'max_duration' => 'Held for the longest time allowed — released.',
      'key_local' => 'The key was turned to LOCAL — released.',
      'key_lost' => 'The key switch could not be read — released.',
      'timeout' => 'Remote control timed out — released.',
      'cancelled' => 'Remote control was cancelled at the device — released.',
      'control_released' => 'Control ended — released.',
      'config_changed' => 'The device settings changed — released.',
      'plc_changed' => 'The device changed its PLC connection — released.',
      'write_failed' => 'The PLC refused the write.',
      'service_stopping' => 'The device is stopping — released.',
      _ => null,
    };
  }

  void _changed() => notifyListeners();

  void _finish({
    String? reason,
    bool? zero,
    bool lost = false,
    RemoteRefusal? refused,
  }) {
    if (isOver) return;
    phase = RemoteHoldPhase.ended;
    endReason = reason ?? endReason;
    zeroWritten = zero;
    linkLost = lost;
    refusal = refused ?? refusal;
    _changed();
  }
}

/// One open connection to the device's command socket.
abstract interface class RemoteSocketLink {
  /// Starts listening: every text frame, then the close ([closeCode] is
  /// the code the device closed with, when it said).
  void listen({
    required void Function(String frame) onFrame,
    required void Function(int? closeCode) onClosed,
  });

  void send(String frame);

  /// Flushes what was sent, then closes.
  Future<void> close();
}

typedef RemoteLinkOpener = Future<RemoteSocketLink> Function();

/// The hold session: frames of §7.3 over one socket, one hold at a time.
/// Finger down → `hold`; `heartbeat` every 200 ms; finger up → `release`;
/// no `hold_alive` for more than a second, or a closed socket → released
/// ("Link lost"). Leaving the foreground → [releaseAll].
///
/// The phone never relies on being able to switch a bit off: the device
/// writes 0 when the heartbeats stop or the socket closes. What the phone
/// does is stop sending, say so, and close the socket.
class RemoteCommandSocket {
  RemoteCommandSocket({
    required this.open,
    required this.onState,
    this.onAuthLost,
    this.heartbeat = const Duration(milliseconds: 200),
    this.keepalive = const Duration(seconds: 5),
    this.silence = const Duration(seconds: 1),
    this.answerWait = const Duration(seconds: 5),
    this.releaseWait = const Duration(seconds: 2),
    this.watchEvery = const Duration(milliseconds: 100),
  });

  final RemoteLinkOpener open;

  /// A `state` frame arrived (the holder's socket is also its state feed).
  final void Function(RemoteState state) onState;

  /// The device closed the socket with 4001: the token is not accepted.
  final void Function()? onAuthLost;

  final Duration heartbeat;
  final Duration keepalive;

  /// No `hold_alive` for longer than this ends the hold ("Link lost").
  final Duration silence;

  /// How long the device may take to answer `hold`, and, after
  /// `hold_warning`, to finish the warning (added to its length).
  final Duration answerWait;

  /// How long `hold_off` may take after `release`.
  final Duration releaseWait;
  final Duration watchEvery;

  RemoteSocketLink? _link;
  Future<RemoteSocketLink>? _opening;
  RemoteHold? _hold;
  int _counter = 0;
  Timer? _beat;
  Timer? _watch;
  Timer? _keep;

  /// The socket is open (or opening).
  bool get isOpen => _link != null || _opening != null;

  /// The hold that is running or was last, if any.
  RemoteHold? get current => _hold;

  /// Finger down. Never throws; a refused or failed hold is reported
  /// through the returned hold.
  RemoteHold start(String tag, {String? label}) {
    final running = _hold;
    if (running != null && !running.isOver) {
      return RemoteHold._refused(
        RemoteRefusal(code: 'busy', message: RemoteCaptions.busy),
      );
    }
    final hold = RemoteHold._('h${++_counter}', tag, label ?? tag, this);
    hold._since.start();
    _hold = hold;
    unawaited(_begin(hold));
    return hold;
  }

  Future<void> _begin(RemoteHold hold) async {
    final RemoteSocketLink link;
    try {
      link = await _ready();
    } catch (_) {
      if (identical(_hold, hold)) {
        hold._finish(reason: 'link_lost', lost: true);
      }
      return;
    }
    // Lifted, or the app left, before the link was up: nothing was sent.
    if (hold.isOver || !identical(_hold, hold)) return;
    if (hold.fingerUp) {
      hold._finish(reason: 'released');
      return;
    }
    hold._sent = true;
    hold._since
      ..reset()
      ..start();
    link.send(jsonEncode({'type': 'hold', 'id': hold.id, 'tag': hold.tag}));
    _beat ??= Timer.periodic(heartbeat, (_) => _heartbeat());
    _watch ??= Timer.periodic(watchEvery, (_) => _watchdog());
  }

  Future<RemoteSocketLink> _ready() {
    final link = _link;
    if (link != null) return Future.value(link);
    return _opening ??= _openLink().whenComplete(() => _opening = null);
  }

  Future<RemoteSocketLink> _openLink() async {
    final link = await open();
    _link = link;
    link.listen(onFrame: _onFrame, onClosed: (code) => _onClosed(link, code));
    _keep = Timer.periodic(keepalive, (_) => _send({'type': 'ping'}));
    return link;
  }

  void _send(Map<String, Object?> frame) => _link?.send(jsonEncode(frame));

  void _heartbeat() {
    final hold = _hold;
    if (hold == null || hold.isOver || hold.fingerUp || !hold._sent) return;
    _send({'type': 'heartbeat', 'id': hold.id});
  }

  void _watchdog() {
    final hold = _hold;
    if (hold == null || hold.isOver || !hold._sent) return;
    final bool stalled;
    if (hold.fingerUp) {
      stalled = hold._releaseSent.elapsed > releaseWait;
    } else {
      stalled = switch (hold.phase) {
        RemoteHoldPhase.starting => hold._since.elapsed > answerWait,
        RemoteHoldPhase.warning =>
          hold._since.elapsed >
              Duration(milliseconds: hold.warningMs ?? 0) + answerWait,
        RemoteHoldPhase.on => hold._alive.elapsed > silence,
        RemoteHoldPhase.ended => false,
      };
    }
    if (stalled) unawaited(_lose(hold));
  }

  /// The link is not telling: release, close, say so.
  Future<void> _lose(RemoteHold hold) async {
    if (!hold.fingerUp) _send({'type': 'release', 'id': hold.id});
    hold.fingerUp = true;
    hold._finish(reason: 'link_lost', lost: true);
    _afterEnd();
    await _closeLink();
  }

  RemoteHold? _forHold(Map msg) {
    final hold = _hold;
    if (hold == null || hold.isOver) return null;
    final id = msg['id'];
    return id == null || id == hold.id ? hold : null;
  }

  void _onFrame(String text) {
    final Object? msg;
    try {
      msg = jsonDecode(text);
    } catch (_) {
      return;
    }
    if (msg is! Map) return;
    switch (msg['type']) {
      case 'state':
        try {
          onState(RemoteState.fromJson(msg['state']));
        } on FormatException {
          // A state the app cannot read changes nothing.
        }
      case 'hold_warning':
        final hold = _forHold(msg);
        if (hold != null && hold.phase == RemoteHoldPhase.starting) {
          hold.warningMs = _int(msg['warning_ms']) ?? 0;
          hold.phase = RemoteHoldPhase.warning;
          hold._since
            ..reset()
            ..start();
          hold._changed();
        }
      case 'hold_on':
        final hold = _forHold(msg);
        if (hold != null && hold.phase != RemoteHoldPhase.on) {
          hold.phase = RemoteHoldPhase.on;
          hold._alive
            ..reset()
            ..start();
          hold._changed();
        }
      case 'hold_alive':
        final hold = _forHold(msg);
        if (hold != null) {
          hold._alive
            ..reset()
            ..start();
        }
      case 'hold_off':
        final hold = _forHold(msg);
        if (hold != null) {
          final zero = msg['zero_written'];
          hold._finish(
            reason: _str(msg['reason']),
            zero: zero is bool ? zero : null,
          );
          _afterEnd();
        }
      case 'error':
        RemoteRefusal refusal;
        try {
          refusal = RemoteRefusal.fromException(
            GatewayException(
              _str(msg['message']) ?? 'The device refused the command.',
              code: _str(msg['code']) ?? 'error',
              detailMap: msg.cast<String, Object?>(),
            ),
          );
        } catch (_) {
          return;
        }
        // The hold ends with the refusal first: the state it carries may
        // say this phone is not the holder, which releases whatever is
        // still held.
        final hold = _forHold(msg);
        if (hold != null) {
          hold._finish(reason: 'refused', refused: refusal);
          _afterEnd();
        }
        final state = refusal.state;
        if (state != null) onState(state);
      default: // pong and anything new
    }
  }

  void _onClosed(RemoteSocketLink link, int? code) {
    if (!identical(_link, link)) return;
    _link = null;
    _keep?.cancel();
    _keep = null;
    final hold = _hold;
    if (hold != null && !hold.isOver) {
      hold.fingerUp = true;
      hold._finish(
        reason: 'link_lost',
        lost: true,
        refused: code == 4003
            ? RemoteRefusal(
                code: 'viewer_read_only',
                message: RemoteCaptions.viewer,
              )
            : null,
      );
    }
    _afterEnd();
    if (code == 4001) onAuthLost?.call();
  }

  /// Finger up. A hold whose `hold` was never sent ends quietly; otherwise
  /// `release` goes out and the hold waits for the device's `hold_off`.
  void release(RemoteHold hold) {
    if (hold.isOver || hold.fingerUp) return;
    hold.fingerUp = true;
    if (!hold._sent) {
      // Not on the wire yet (the socket is still opening): never will be.
      hold._finish(reason: 'released');
      return;
    }
    _send({'type': 'release', 'id': hold.id});
    hold._releaseSent.start();
    hold._changed();
  }

  /// The app left the foreground, control ended or the equipment closed:
  /// `release` for a hold that is running, then the socket closes (which
  /// the device treats as a release too).
  Future<void> releaseAll() async {
    final hold = _hold;
    if (hold != null && !hold.isOver) {
      if (hold._sent && !hold.fingerUp) {
        _send({'type': 'release', 'id': hold.id});
      }
      hold.fingerUp = true;
      hold._finish(reason: 'app_left');
    }
    _afterEnd();
    await _closeLink();
  }

  Future<void> _closeLink() async {
    final link = _link;
    _link = null;
    _keep?.cancel();
    _keep = null;
    try {
      await link?.close();
    } catch (_) {}
  }

  /// Stops the heartbeat and the watchdog when no hold is left.
  void _afterEnd() {
    final hold = _hold;
    if (hold != null && !hold.isOver) return;
    _beat?.cancel();
    _beat = null;
    _watch?.cancel();
    _watch = null;
  }
}
