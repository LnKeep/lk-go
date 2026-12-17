import 'dart:async';

import 'package:flutter/foundation.dart';

/// One line of the session journal.
class DiagEntry {
  DiagEntry(this.time, this.category, this.message);

  final DateTime time;
  final String category;
  final String message;
}

/// In-memory journal of connection events, tag writes and scan summaries,
/// shown on the Diagnostics screen and exported through the system share
/// sheet. Keeps the app's no-telemetry rule: nothing leaves the device
/// unless the user shares the report themselves.
class DiagLog extends ChangeNotifier {
  DiagLog._();

  static final DiagLog instance = DiagLog._();

  /// Enough for a long field session; the oldest lines fall off first.
  static const int capacity = 1500;

  final List<DiagEntry> _entries = [];
  bool _notifyScheduled = false;

  List<DiagEntry> get entries => List.unmodifiable(_entries);

  void add(String category, String message) {
    _entries.add(DiagEntry(DateTime.now(), category, message));
    if (_entries.length > capacity) {
      _entries.removeRange(0, _entries.length - capacity);
    }
    _scheduleNotify();
  }

  void clear() {
    _entries.clear();
    _scheduleNotify();
  }

  /// Entries can be recorded from error handlers that fire mid-build;
  /// notifications are deferred to a microtask so a listening screen
  /// never rebuilds inside another widget's build.
  void _scheduleNotify() {
    if (_notifyScheduled) return;
    _notifyScheduled = true;
    scheduleMicrotask(() {
      _notifyScheduled = false;
      notifyListeners();
    });
  }

  static String formatTime(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    final ms = t.millisecond.toString().padLeft(3, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.$ms';
  }

  /// Plain-text report, oldest first.
  String export({String header = ''}) {
    final buffer = StringBuffer();
    if (header.isNotEmpty) {
      buffer.writeln(header.trimRight());
      buffer.writeln('---');
    }
    for (final e in _entries) {
      buffer.writeln('${formatTime(e.time)} [${e.category}] ${e.message}');
    }
    return buffer.toString();
  }
}
