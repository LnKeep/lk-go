import 'dart:convert';

import 'history_models.dart';

export 'history_models.dart';

/// Web build: no filesystem — history lives in memory for the session,
/// so the hosted demo shows the History tab working (change log fills
/// live, manual snapshot works). Nothing persists across reloads.
class HistoryStore {
  HistoryStore({Future<String> Function()? rootPathProvider});

  /// Key under which [readAll] returns whole-PLC markers.
  static const markerKey = '';

  final _logs = <String, List<HistoryRecord>>{};
  final _logSizes = <String, int>{};
  final _snapshots = <String, SnapshotDoc>{};

  static String _key(String profileId, String plcId) => '$profileId/$plcId';

  /// Mirrors the disk store: returns the log's approximate size in bytes
  /// afterwards so the caller can decide to [compact].
  Future<int> append(
    String profileId,
    String plcId,
    List<HistoryRecord> records,
  ) async {
    if (records.isEmpty) return 0;
    final key = _key(profileId, plcId);
    _logs.putIfAbsent(key, () => []).addAll(records);
    var size = _logSizes[key] ?? 0;
    for (final record in records) {
      size += jsonEncode(record.toJson()).length + 1;
    }
    return _logSizes[key] = size;
  }

  Future<Map<String, List<HistoryRecord>>> readAll(
    String profileId,
    String plcId,
  ) async {
    final out = <String, List<HistoryRecord>>{};
    for (final record in _logs[_key(profileId, plcId)] ?? const []) {
      out.putIfAbsent(record.tag ?? markerKey, () => []).add(record);
    }
    return out;
  }

  Future<void> compact(
    String profileId,
    String plcId, {
    int perTagCap = 500,
    int markerCap = 50,
  }) async {
    final grouped = await readAll(profileId, plcId);
    if (grouped.isEmpty) return;
    final kept = <HistoryRecord>[];
    for (final entry in grouped.entries) {
      final cap = entry.key == markerKey ? markerCap : perTagCap;
      final records = entry.value;
      kept.addAll(
        records.length > cap ? records.sublist(records.length - cap) : records,
      );
    }
    kept.sort((a, b) => a.time.compareTo(b.time));
    final key = _key(profileId, plcId);
    _logs[key] = kept;
    _logSizes[key] = kept.length * 64;
  }

  Future<bool> snapshotExists(String profileId, String plcId) async =>
      _snapshots.containsKey(_key(profileId, plcId));

  Future<SnapshotDoc?> readSnapshot(String profileId, String plcId) async =>
      _snapshots[_key(profileId, plcId)];

  Future<void> writeSnapshot(
    String profileId,
    String plcId,
    SnapshotDoc doc,
  ) async {
    _snapshots[_key(profileId, plcId)] = doc;
  }

  Future<void> deleteSnapshot(String profileId, String plcId) async {
    _snapshots.remove(_key(profileId, plcId));
  }

  Future<void> delete(String profileId, String plcId) async {
    final key = _key(profileId, plcId);
    _logs.remove(key);
    _logSizes.remove(key);
    _snapshots.remove(key);
  }

  Future<void> deleteProfile(String profileId) async {
    _logs.removeWhere((key, _) => key.startsWith('$profileId/'));
    _logSizes.removeWhere((key, _) => key.startsWith('$profileId/'));
    _snapshots.removeWhere((key, _) => key.startsWith('$profileId/'));
  }
}
