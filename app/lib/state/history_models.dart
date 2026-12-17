/// Plain data types shared by the real and stub history stores — no
/// dart:io here, so both build targets can import them.
library;

/// One saved history line: a value change of a tag, or a whole-PLC
/// marker (currently only 'gap' — the link dropped).
class HistoryRecord {
  const HistoryRecord({
    required this.time,
    this.tag,
    this.value,
    this.sessionFirst = false,
    this.marker,
  });

  final DateTime time;

  /// Tag address; null for markers.
  final String? tag;

  /// bool | num | String — structures are never recorded.
  final Object? value;

  /// First value seen in a session, recorded regardless of change.
  final bool sessionFirst;

  /// 'gap' = connection to the PLC was lost at [time].
  final String? marker;

  bool get isMarker => marker != null;

  Map<String, Object?> toJson() => {
    't': time.toUtc().toIso8601String(),
    if (marker != null) 'm': marker,
    if (tag != null) 'g': tag,
    if (marker == null) 'v': value,
    if (sessionFirst) 'f': 1,
  };

  /// Null for lines that are not records (headers, corrupt tails).
  static HistoryRecord? fromJson(Map<String, Object?> map) {
    final time = DateTime.tryParse(map['t'] as String? ?? '');
    if (time == null) return null;
    final marker = map['m'] as String?;
    final tag = map['g'] as String?;
    if (marker == null && tag == null) return null;
    return HistoryRecord(
      time: time.toLocal(),
      tag: tag,
      value: map['v'],
      sessionFirst: map['f'] == 1,
      marker: marker,
    );
  }
}

/// One line of a parameter snapshot: tag, its type and the value read.
class SnapshotEntry {
  const SnapshotEntry({required this.tag, required this.typeName, this.value});

  final String tag;
  final String typeName;
  final Object? value;

  Map<String, Object?> toJson() => {'g': tag, 'ty': typeName, 'v': value};

  static SnapshotEntry fromJson(Map<String, Object?> map) => SnapshotEntry(
    tag: map['g'] as String? ?? '',
    typeName: map['ty'] as String? ?? '',
    value: map['v'],
  );
}

/// The parameter snapshot of one PLC: every readable tag's value, taken
/// once at the first successful connection (or manually re-taken).
class SnapshotDoc {
  const SnapshotDoc({
    required this.savedAt,
    required this.plcName,
    required this.protocol,
    required this.truncated,
    required this.entries,
  });

  final DateTime savedAt;
  final String plcName;
  final String protocol;

  /// True when the tag list was longer than the snapshot cap.
  final bool truncated;
  final List<SnapshotEntry> entries;
}
