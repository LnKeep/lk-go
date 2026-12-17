import 'dart:async';

import 'plc_driver.dart';

/// One polling cycle: what was read (or why not) and when.
class PollSample {
  PollSample({
    required this.timestamp,
    required this.connected,
    this.entries = const [],
    this.connectionError,
  });

  final DateTime timestamp;
  final bool connected;
  final List<PlcBatchEntry> entries;

  /// Set when the whole cycle failed (no connection), as opposed to
  /// per-tag errors inside [entries].
  final Object? connectionError;

  Map<String, PlcValue> get values => {
        for (final entry in entries)
          if (entry.value != null) entry.address: entry.value!
      };
}

/// Polls a set of tags on a fixed interval, batching through the driver
/// and reconnecting automatically. Emits one [PollSample] per cycle —
/// including failed cycles, so the UI can show "connection lost" states.
class TagPoller {
  TagPoller(this.driver, {this.interval = const Duration(milliseconds: 500)});

  final PlcDriver driver;
  final Duration interval;

  final Set<String> _tags = <String>{};
  final StreamController<PollSample> _controller = StreamController.broadcast();
  bool _running = false;
  Completer<void>? _wakeup;

  Stream<PollSample> get stream => _controller.stream;
  bool get isRunning => _running;
  List<String> get tags => _tags.toList();

  void addTag(String address) => _tags.add(address);
  void addTags(Iterable<String> addresses) => _tags.addAll(addresses);
  void removeTag(String address) => _tags.remove(address);

  void start() {
    if (_running) return;
    _running = true;
    // Fire the loop; each cycle schedules the next only after finishing,
    // so slow reads never overlap.
    unawaited(_loop());
  }

  Future<void> stop() async {
    _running = false;
  }

  /// Cuts the current between-cycles wait short, so the next cycle (and
  /// its reconnect attempt) starts right away. No-op mid-cycle: cycles
  /// never overlap.
  void kick() {
    final wakeup = _wakeup;
    if (wakeup != null && !wakeup.isCompleted) wakeup.complete();
  }

  Future<void> dispose() async {
    _running = false;
    kick();
    await _controller.close();
  }

  Future<void> _loop() async {
    while (_running) {
      final cycleStart = DateTime.now();
      await _cycle(cycleStart);
      final elapsed = DateTime.now().difference(cycleStart);
      final wait = interval - elapsed;
      if (wait > Duration.zero) {
        final wakeup = _wakeup = Completer<void>();
        await Future.any(
          [Future<void>.delayed(wait), wakeup.future],
        );
        _wakeup = null;
      }
    }
  }

  Future<void> _cycle(DateTime timestamp) async {
    // No tags yet is not "nothing to do": the cycle still probes the
    // connection and emits a connectivity-only sample, so an equipment
    // opened offline learns the PLC came up and can browse it.
    try {
      if (!driver.isConnected) {
        await driver.connect();
      }
      final entries = _tags.isEmpty
          ? const <PlcBatchEntry>[]
          : await driver.readMany(_tags.toList());
      _emit(
          PollSample(timestamp: timestamp, connected: true, entries: entries));
    } catch (error) {
      _emit(PollSample(
          timestamp: timestamp, connected: false, connectionError: error));
    }
  }

  void _emit(PollSample sample) {
    if (!_controller.isClosed) _controller.add(sample);
  }
}
