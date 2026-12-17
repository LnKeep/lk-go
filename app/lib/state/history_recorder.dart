import 'dart:async';

import 'history_store.dart';

/// Turns the raw poll stream into a compact change log: session-first
/// records, change detection with a per-tag deadband for analog values,
/// a throttle so fast counters stay readable, and link-loss markers.
/// One recorder per connected session; buffered records reach the
/// [HistoryStore] on a timer and on flush points (link loss, teardown,
/// app pause).
///
/// Recording is not gated by the Pro purchase — only viewing is — so a
/// user who unlocks later finds their history already kept.
class HistoryRecorder {
  HistoryRecorder(
    this._store,
    this.profileId, {
    this.flushInterval = const Duration(seconds: 30),
    this.throttle = const Duration(seconds: 10),
  }) {
    _timer = Timer.periodic(flushInterval, (_) => flush());
  }

  final HistoryStore _store;
  final String profileId;
  final Duration flushInterval;

  /// Minimum spacing between records of one non-bool tag; during the
  /// window the newest value replaces the pending record.
  final Duration throttle;

  /// Flush immediately once this many records are buffered.
  static const int maxBuffered = 200;

  /// Compact a log once an append reports it larger than this.
  static const int compactThresholdBytes = 2 * 1024 * 1024;

  /// A bool producing more records than this in [_chatterWindow] is
  /// chattering — further changes coalesce like throttled values.
  static const int chatterLimit = 20;
  static const Duration _chatterWindow = Duration(seconds: 60);

  /// Saved strings are clipped — history is a log, not a text store.
  static const int maxStringLength = 64;

  Timer? _timer;
  bool _disposed = false;

  /// Flush work always runs in the zone the recorder was created in.
  /// Without this a flush requested from another zone (widget tests run
  /// UI callbacks in a fake-async zone) inserts a link into the chain
  /// that the creating zone can never complete, deadlocking [dispose].
  final Zone _zone = Zone.current;

  /// "plcId/tag" → deadband for doubles (null = adaptive fallback).
  final Map<String, double?> _deadbands = {};

  final Map<String, List<HistoryRecord>> _buffers = {}; // by plcId
  final Map<String, _KeyState> _keys = {};
  final Map<String, bool> _linkUp = {};
  Future<void> _flushChain = Future.value();

  /// Replaces the tracked set: keys are [AppState.valueKey]-style
  /// "plcId/tag", values the deadband for doubles (null = adaptive).
  /// Per-key state of keys that stay tracked survives the call.
  void setTracked(Map<String, double?> deadbands) {
    _deadbands
      ..clear()
      ..addAll(deadbands);
    _keys.removeWhere((key, _) => !_deadbands.containsKey(key));
  }

  void onLinkUp(String plcId) => _linkUp[plcId] = true;

  /// Edge-triggered: one 'gap' marker per up→down transition, followed
  /// by an immediate flush so the marker (and everything before it)
  /// survives the app being killed while the machine is unreachable.
  void onLinkDown(String plcId, DateTime time) {
    if (_disposed || _linkUp[plcId] != true) return;
    _linkUp[plcId] = false;
    _buffer(plcId, HistoryRecord(time: time, marker: 'gap'));
    flush();
  }

  void onValue(String plcId, String tag, Object? value, DateTime time) {
    if (_disposed) return;
    _linkUp[plcId] = true;
    final key = '$plcId/$tag';
    if (!_deadbands.containsKey(key)) return;
    if (value == null || value is List || value is Map) return;
    if (value is String && value.length > maxStringLength) {
      value = value.substring(0, maxStringLength);
    }

    final state = _keys.putIfAbsent(key, _KeyState.new);
    if (state.lastRecorded == null) {
      _record(plcId, tag, key, state, value, time, sessionFirst: true);
      return;
    }
    if (value == state.lastRecorded) {
      // Back where the log left it — a pending excursion never landed.
      state.pending = null;
      return;
    }
    if (value is double && !_passesDeadband(key, state, value)) return;

    if (value is bool
        ? state.isChattering(time)
        : state.inThrottle(time, throttle)) {
      state.pending = _Pending(value, time);
      return;
    }
    _record(plcId, tag, key, state, value, time);
  }

  bool _passesDeadband(String key, _KeyState state, double value) {
    final last = state.lastRecorded;
    final reference = last is num ? last.toDouble() : null;
    if (reference == null) return true;
    final deadband =
        _deadbands[key] ??
        (0.005 * reference.abs()).clamp(0.01, double.infinity);
    return (value - reference).abs() >= deadband;
  }

  void _record(
    String plcId,
    String tag,
    String key,
    _KeyState state,
    Object value,
    DateTime time, {
    bool sessionFirst = false,
  }) {
    state
      ..lastRecorded = value
      ..lastRecordTime = time
      ..pending = null;
    if (value is bool) state.noteBoolRecord(time);
    _buffer(
      plcId,
      HistoryRecord(
        time: time,
        tag: tag,
        value: value,
        sessionFirst: sessionFirst,
      ),
    );
  }

  void _buffer(String plcId, HistoryRecord record) {
    final buffer = _buffers.putIfAbsent(plcId, () => []);
    buffer.add(record);
    if (buffer.length >= maxBuffered) flush();
  }

  /// Materializes pending (throttled) records and appends everything to
  /// disk. Serialized: concurrent calls queue behind each other.
  Future<void> flush() {
    return _zone.run(() => _flushChain = _flushChain.then((_) => _doFlush()));
  }

  Future<void> _doFlush() async {
    for (final entry in _keys.entries) {
      final pending = entry.value.pending;
      if (pending == null) continue;
      final slash = entry.key.indexOf('/');
      _record(
        entry.key.substring(0, slash),
        entry.key.substring(slash + 1),
        entry.key,
        entry.value,
        pending.value,
        pending.time,
      );
    }
    final batches = <String, List<HistoryRecord>>{
      for (final entry in _buffers.entries)
        if (entry.value.isNotEmpty) entry.key: List.of(entry.value),
    };
    _buffers.clear();
    for (final entry in batches.entries) {
      entry.value.sort((a, b) => a.time.compareTo(b.time));
      final size = await _store.append(profileId, entry.key, entry.value);
      if (size > compactThresholdBytes) {
        await _store.compact(profileId, entry.key);
      }
    }
  }

  /// Final flush; the recorder accepts nothing afterwards.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    await flush();
  }
}

class _Pending {
  const _Pending(this.value, this.time);
  final Object value;
  final DateTime time;
}

class _KeyState {
  Object? lastRecorded;
  DateTime? lastRecordTime;
  _Pending? pending;
  final List<DateTime> _boolRecords = [];

  bool inThrottle(DateTime now, Duration throttle) {
    final last = lastRecordTime;
    return last != null && now.difference(last) < throttle;
  }

  void noteBoolRecord(DateTime time) {
    _boolRecords.add(time);
    _boolRecords.removeWhere(
      (t) => time.difference(t) > HistoryRecorder._chatterWindow,
    );
  }

  bool isChattering(DateTime now) {
    _boolRecords.removeWhere(
      (t) => now.difference(t) > HistoryRecorder._chatterWindow,
    );
    return _boolRecords.length > HistoryRecorder.chatterLimit;
  }
}
