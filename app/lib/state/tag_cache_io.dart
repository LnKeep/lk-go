import 'dart:convert';
import 'dart:io';

import 'package:eip_client/core.dart';
import 'package:path_provider/path_provider.dart';

/// Saved browse result of one PLC: the tag tree and when it was fetched.
class CachedTagList {
  const CachedTagList({required this.tags, required this.savedAt});

  final List<TagInfo> tags;
  final DateTime savedAt;
}

/// Disk store for cached tag lists. Best-effort by design: every method
/// swallows its own errors — a broken cache must never break a connect.
class TagCacheStore {
  /// [rootPathProvider] overrides the platform directory in tests.
  TagCacheStore({this.rootPathProvider});

  final Future<String> Function()? rootPathProvider;

  static const _type = 'plc-dashboard-tagcache';
  static const _version = 1;

  Future<Directory> _dir(String profileId) async {
    final override = rootPathProvider;
    final root = override != null
        ? await override()
        : (await getApplicationSupportDirectory()).path;
    return Directory('$root/tag_cache/${_sanitize(profileId)}');
  }

  Future<File> _file(String profileId, String plcId) async =>
      File('${(await _dir(profileId)).path}/${_sanitize(plcId)}.json.gz');

  /// File names come from ids the app generated, but imported profiles
  /// carry foreign ids — never trust them as path segments.
  static String _sanitize(String id) =>
      id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

  Future<bool> exists(String profileId, String plcId) async {
    try {
      return await (await _file(profileId, plcId)).exists();
    } catch (_) {
      return false;
    }
  }

  Future<CachedTagList?> read(
    String profileId,
    String plcId, {
    String protocol = 'eip',
  }) async {
    File? file;
    try {
      file = await _file(profileId, plcId);
      if (!await file.exists()) return null;
    } catch (_) {
      return null;
    }
    try {
      final decoded = jsonDecode(
        utf8.decode(gzip.decode(await file.readAsBytes())),
      );
      final map = (decoded as Map).cast<String, Object?>();
      if (map['type'] != _type) return null;
      final version = map['version'];
      if (version is! int || version > _version) return null;
      if (map['protocol'] != protocol) return null;
      final saved = DateTime.tryParse(map['saved'] as String? ?? '');
      final tags = [
        for (final tag in map['tags'] as List)
          TagInfo.fromJson((tag as Map).cast<String, Object?>()),
      ];
      return CachedTagList(tags: tags, savedAt: saved ?? DateTime.now());
    } catch (_) {
      // Unreadable file: self-heal by deleting; the next live browse
      // rebuilds it. (Deliberate nulls above — foreign type, newer
      // version, protocol change — keep the file.)
      try {
        await file.delete();
      } catch (_) {}
      return null;
    }
  }

  Future<void> write(
    String profileId,
    String plcId,
    List<TagInfo> tags, {
    String protocol = 'eip',
  }) async {
    try {
      final file = await _file(profileId, plcId);
      await file.parent.create(recursive: true);
      final bytes = gzip.encode(
        utf8.encode(
          jsonEncode({
            'type': _type,
            'version': _version,
            'saved': DateTime.now().toUtc().toIso8601String(),
            'protocol': protocol,
            'tags': [for (final tag in tags) tag.toJson()],
          }),
        ),
      );
      // tmp + rename: a crash mid-write must not leave half a cache.
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
    } catch (_) {}
  }

  Future<void> delete(String profileId, String plcId) async {
    try {
      await (await _file(profileId, plcId)).delete();
    } catch (_) {}
  }

  Future<void> deleteProfile(String profileId) async {
    try {
      await (await _dir(profileId)).delete(recursive: true);
    } catch (_) {}
  }
}
