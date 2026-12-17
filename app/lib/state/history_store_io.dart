import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'history_models.dart';

export 'history_models.dart';

/// Disk store for machine history: an append-only JSONL change log and a
/// gzipped parameter snapshot per (profile, PLC). Best-effort by design:
/// every method swallows its own errors — broken history must never
/// break a connect or a poll cycle.
///
/// One JSONL file per PLC, not per tag: tag names carry `[`, `]` and `:`
/// which collide after path sanitizing, so tags live inside records.
class HistoryStore {
  /// [rootPathProvider] overrides the platform directory in tests.
  HistoryStore({this.rootPathProvider});

  final Future<String> Function()? rootPathProvider;

  static const _historyType = 'linekeeper-history';
  static const _snapshotType = 'linekeeper-snapshot';
  static const _version = 1;

  /// Key under which [readAll] returns whole-PLC markers.
  static const markerKey = '';

  Future<Directory> _dir(String profileId) async {
    final override = rootPathProvider;
    final root = override != null
        ? await override()
        : (await getApplicationSupportDirectory()).path;
    return Directory('$root/history/${_sanitize(profileId)}');
  }

  Future<File> _logFile(String profileId, String plcId) async =>
      File('${(await _dir(profileId)).path}/${_sanitize(plcId)}.jsonl');

  Future<File> _snapshotFile(String profileId, String plcId) async =>
      File('${(await _dir(profileId)).path}/${_sanitize(plcId)}.snap.json.gz');

  /// File names come from ids the app generated, but imported profiles
  /// carry foreign ids — never trust them as path segments.
  static String _sanitize(String id) =>
      id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

  static String _header() =>
      jsonEncode({'type': _historyType, 'version': _version});

  // ---- change log ----

  /// Appends records to the PLC's log; creates the file (with a header
  /// line) when missing. Returns the file size in bytes afterwards so
  /// the caller can decide to [compact] — 0 when the write failed.
  Future<int> append(
    String profileId,
    String plcId,
    List<HistoryRecord> records,
  ) async {
    if (records.isEmpty) return 0;
    try {
      final file = await _logFile(profileId, plcId);
      await file.parent.create(recursive: true);
      final lines = StringBuffer();
      if (!await file.exists()) lines.writeln(_header());
      for (final record in records) {
        lines.writeln(jsonEncode(record.toJson()));
      }
      await file.writeAsString(
        lines.toString(),
        mode: FileMode.append,
        flush: true,
      );
      return await file.length();
    } catch (_) {
      return 0;
    }
  }

  /// Reads the whole log grouped by tag, in append order; whole-PLC
  /// markers land under [markerKey]. Unparsable lines (a crash-truncated
  /// tail, foreign headers) are skipped, never fatal.
  Future<Map<String, List<HistoryRecord>>> readAll(
    String profileId,
    String plcId,
  ) async {
    final out = <String, List<HistoryRecord>>{};
    try {
      final file = await _logFile(profileId, plcId);
      if (!await file.exists()) return out;
      for (final line in await file.readAsLines()) {
        final record = _parseLine(line);
        if (record == null) continue;
        out.putIfAbsent(record.tag ?? markerKey, () => []).add(record);
      }
    } catch (_) {}
    return out;
  }

  static HistoryRecord? _parseLine(String line) {
    if (line.isEmpty) return null;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map) return null;
      return HistoryRecord.fromJson(decoded.cast<String, Object?>());
    } catch (_) {
      return null;
    }
  }

  /// Rewrites the log keeping only the newest [perTagCap] records per
  /// tag and the newest [markerCap] markers, in time order. tmp + rename
  /// so a crash mid-rewrite cannot lose the log.
  Future<void> compact(
    String profileId,
    String plcId, {
    int perTagCap = 500,
    int markerCap = 50,
  }) async {
    try {
      final grouped = await readAll(profileId, plcId);
      if (grouped.isEmpty) return;
      final kept = <HistoryRecord>[];
      for (final entry in grouped.entries) {
        final cap = entry.key == markerKey ? markerCap : perTagCap;
        final records = entry.value;
        kept.addAll(
          records.length > cap
              ? records.sublist(records.length - cap)
              : records,
        );
      }
      kept.sort((a, b) => a.time.compareTo(b.time));
      final file = await _logFile(profileId, plcId);
      final lines = StringBuffer()..writeln(_header());
      for (final record in kept) {
        lines.writeln(jsonEncode(record.toJson()));
      }
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(lines.toString(), flush: true);
      await tmp.rename(file.path);
    } catch (_) {}
  }

  // ---- parameter snapshot ----

  Future<bool> snapshotExists(String profileId, String plcId) async {
    try {
      return await (await _snapshotFile(profileId, plcId)).exists();
    } catch (_) {
      return false;
    }
  }

  Future<SnapshotDoc?> readSnapshot(String profileId, String plcId) async {
    File? file;
    try {
      file = await _snapshotFile(profileId, plcId);
      if (!await file.exists()) return null;
    } catch (_) {
      return null;
    }
    try {
      final decoded = jsonDecode(
        utf8.decode(gzip.decode(await file.readAsBytes())),
      );
      final map = (decoded as Map).cast<String, Object?>();
      if (map['type'] != _snapshotType) return null;
      final version = map['version'];
      if (version is! int || version > _version) return null;
      final saved = DateTime.tryParse(map['saved'] as String? ?? '');
      return SnapshotDoc(
        savedAt: saved?.toLocal() ?? DateTime.now(),
        plcName: map['plcName'] as String? ?? '',
        protocol: map['protocol'] as String? ?? '',
        truncated: map['truncated'] == true,
        entries: [
          for (final entry in map['entries'] as List)
            SnapshotEntry.fromJson((entry as Map).cast<String, Object?>()),
        ],
      );
    } catch (_) {
      // Unreadable file: self-heal by deleting; a re-take rebuilds it.
      try {
        await file.delete();
      } catch (_) {}
      return null;
    }
  }

  Future<void> writeSnapshot(
    String profileId,
    String plcId,
    SnapshotDoc doc,
  ) async {
    try {
      final file = await _snapshotFile(profileId, plcId);
      await file.parent.create(recursive: true);
      final bytes = gzip.encode(
        utf8.encode(
          jsonEncode({
            'type': _snapshotType,
            'version': _version,
            'saved': doc.savedAt.toUtc().toIso8601String(),
            'plcName': doc.plcName,
            'protocol': doc.protocol,
            'truncated': doc.truncated,
            'entries': [for (final entry in doc.entries) entry.toJson()],
          }),
        ),
      );
      // tmp + rename: a crash mid-write must not leave half a snapshot.
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
    } catch (_) {}
  }

  Future<void> deleteSnapshot(String profileId, String plcId) async {
    try {
      await (await _snapshotFile(profileId, plcId)).delete();
    } catch (_) {}
  }

  // ---- cleanup ----

  /// Removes both the log and the snapshot of one PLC.
  Future<void> delete(String profileId, String plcId) async {
    try {
      await (await _logFile(profileId, plcId)).delete();
    } catch (_) {}
    await deleteSnapshot(profileId, plcId);
  }

  Future<void> deleteProfile(String profileId) async {
    try {
      await (await _dir(profileId)).delete(recursive: true);
    } catch (_) {}
  }
}
