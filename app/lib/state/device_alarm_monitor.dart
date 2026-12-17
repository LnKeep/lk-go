import 'dart:async';

import '../share/gateway_access.dart';
import '../share/gateway_alarms.dart';

/// Keeps the alarm counts of the connected LK On sources up to date for
/// the app's alarm banner: one `GET /api/alarms/summary` per source every
/// [interval], never more than one request in flight, and nothing at all
/// while a source is not connected, the monitor is paused (app in the
/// background) or it is stopped.
class DeviceAlarmMonitor {
  DeviceAlarmMonitor({
    required this.sources,
    required this.onChanged,
    this.interval = const Duration(seconds: 10),
  });

  /// The LK On sources of the open equipment by PLC id; only those that
  /// are connected at the moment of asking.
  final Map<String, GatewayAccess> Function() sources;

  /// Called when what the banner shows has changed.
  final void Function() onChanged;
  final Duration interval;

  final Map<String, DeviceAlarmSummary> _summaries = {};
  Timer? _timer;
  Future<void>? _pending;
  bool _stopped = true;
  bool _paused = false;

  /// True while the timer runs (started, not paused).
  bool get isPolling => _timer != null;

  /// Completes when no round is running. After [stop] or [pause] no new
  /// round makes a request, so awaiting this leaves nothing in flight.
  Future<void> get idle async {
    while (_pending != null) {
      await _pending;
    }
  }

  /// Alarms that are on across all sources.
  int get activeCount => _summaries.values.fold(0, (sum, s) => sum + s.active);

  /// The newest alarm of the first source that has one, for the banner
  /// text; null when nothing is on.
  DeviceAlarm? get headline {
    for (final summary in _summaries.values) {
      if (summary.active > 0 && summary.latest.isNotEmpty) {
        return summary.latest.first;
      }
    }
    return null;
  }

  void start() {
    _stopped = false;
    _arm();
  }

  /// Stops for good and forgets the counts.
  void stop() {
    _stopped = true;
    _timer?.cancel();
    _timer = null;
    if (_summaries.isNotEmpty) {
      _summaries.clear();
      onChanged();
    }
  }

  /// The app went to the background: no requests until [resume].
  void pause() {
    _paused = true;
    _timer?.cancel();
    _timer = null;
  }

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
    // A source that is not connected any more counts for nothing.
    for (final id in _summaries.keys.toList()) {
      if (!connected.containsKey(id)) {
        _summaries.remove(id);
        changed = true;
      }
    }
    for (final MapEntry(key: id, value: access) in connected.entries) {
      if (_stopped || _paused) break;
      try {
        final summary = await fetchDeviceAlarmSummary(access.authorizedRequest);
        // Stopped or disconnected while the request was out.
        if (_stopped || !sources().containsKey(id)) continue;
        final before = _summaries[id];
        if (before == null || !before.sameAs(summary)) changed = true;
        _summaries[id] = summary;
      } catch (_) {
        // A failed round keeps the last counts; a source that is really
        // gone drops out through the connected check above.
      }
    }
    if (changed && !_stopped) onChanged();
  }
}
