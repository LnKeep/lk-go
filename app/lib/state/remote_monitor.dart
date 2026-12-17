import 'dart:async';

import '../share/gateway_remote.dart';

/// Keeps what the app knows about the remote control of the connected LK
/// On sources up to date: one `GET /api/remote/state` per source every
/// [interval] (a second by default), never more than one round in flight,
/// and nothing at all while a source is not connected, the monitor is
/// paused (the app is in the background) or it is stopped.
///
/// A source that answered 404 (software from before remote control) is not
/// asked again until its link has been down and up again. Every state the
/// driver sees — from a command, a refusal or a socket frame — also lands
/// here at once.
class RemoteMonitor {
  RemoteMonitor({
    required this.sources,
    required this.onChanged,
    this.interval = const Duration(seconds: 1),
  });

  /// The LK On sources of the open equipment by PLC id; only those that
  /// are connected at the moment of asking.
  final Map<String, RemoteAccess> Function() sources;

  /// Called when what the screens show has changed.
  final void Function() onChanged;
  final Duration interval;

  final Map<String, RemoteSnapshot> _snapshots = {};
  final Map<String, StreamSubscription<RemoteState>> _listening = {};
  Timer? _timer;
  Future<void>? _pending;
  bool _stopped = true;
  bool _paused = false;

  /// True while the timer runs (started, not paused).
  bool get isPolling => _timer != null;

  /// Completes when no round is running.
  Future<void> get idle async {
    while (_pending != null) {
      await _pending;
    }
  }

  /// The last answer of the source behind [plcId]; null before the first.
  RemoteSnapshot? snapshotOf(String plcId) => _snapshots[plcId];

  /// True while this phone holds control on any source.
  bool get holdsControl =>
      _snapshots.values.any((s) => s.state?.isHolder ?? false);

  void start() {
    _stopped = false;
    _arm();
  }

  /// Stops for good and forgets everything.
  void stop() {
    _stopped = true;
    _timer?.cancel();
    _timer = null;
    for (final sub in _listening.values) {
      unawaited(sub.cancel());
    }
    _listening.clear();
    if (_snapshots.isNotEmpty) {
      _snapshots.clear();
      onChanged();
    }
  }

  /// The app went to the background: no requests until [resume].
  void pause() {
    _paused = true;
    _timer?.cancel();
    _timer = null;
  }

  /// The app is back: ask at once, then every [interval].
  void resume() {
    if (!_paused) return;
    _paused = false;
    if (!_stopped) _arm();
  }

  void _arm() {
    if (_paused || _stopped) return;
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) => unawaited(refresh()));
    unawaited(refresh());
  }

  /// One round over the connected sources. A second call while one is
  /// running waits for that one.
  Future<void> refresh() =>
      _pending ??= _refresh().whenComplete(() => _pending = null);

  Future<void> _refresh() async {
    if (_stopped || _paused) return;
    final connected = sources();
    var changed = false;
    // A source that is not connected any more counts for nothing, and is
    // asked from scratch when it comes back.
    for (final id in _snapshots.keys.toList()) {
      if (!connected.containsKey(id)) {
        _snapshots.remove(id);
        unawaited(_listening.remove(id)?.cancel());
        changed = true;
      }
    }
    for (final MapEntry(key: id, value: access) in connected.entries) {
      if (_stopped || _paused) break;
      _listening[id] ??= access.remoteStates.listen(
        (state) => _apply(id, state),
      );
      if (_snapshots[id]?.supported == false) continue;
      try {
        final state = await access.remoteState();
        // Stopped or disconnected while the request was out.
        if (_stopped || !sources().containsKey(id)) continue;
        if (state == null) {
          if (_snapshots[id]?.supported != false) {
            _snapshots[id] = RemoteSnapshot.unsupported();
            changed = true;
          }
        } else if (_apply(id, state, notify: false)) {
          changed = true;
        }
      } catch (_) {
        // A failed round keeps the last answer; a source that is really
        // gone drops out through the connected check above.
      }
    }
    if (changed && !_stopped) onChanged();
  }

  /// Takes [state] for [id]; true when it changes what the screens show.
  bool _apply(String id, RemoteState state, {bool notify = true}) {
    if (_stopped) return false;
    final before = _snapshots[id]?.state;
    // Replaced every time, so the countdown restarts from the device's
    // latest `remaining_s`.
    _snapshots[id] = RemoteSnapshot(state);
    final changed = before == null || !_same(before, state);
    if (changed && notify) onChanged();
    return changed;
  }

  /// Whether two answers look the same on screen. `remaining_s` is not
  /// compared: it moves every second and the countdown runs by itself.
  static bool _same(RemoteState a, RemoteState b) =>
      a.seq == b.seq &&
      a.state == b.state &&
      a.key == b.key &&
      a.you.isHolder == b.you.isHolder &&
      a.you.role == b.you.role &&
      a.holder?.name == b.holder?.name &&
      a.warningActive == b.warningActive &&
      a.warningDue == b.warningDue &&
      a.releasePending.length == b.releasePending.length &&
      a.functions.length == b.functions.length;
}
