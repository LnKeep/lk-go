import 'package:eip_client/core.dart';

/// Saved browse result of one PLC: the tag tree and when it was fetched.
class CachedTagList {
  const CachedTagList({required this.tags, required this.savedAt});

  final List<TagInfo> tags;
  final DateTime savedAt;
}

/// Web build: no filesystem — the cache quietly does nothing, and the
/// app behaves exactly as before caching existed.
class TagCacheStore {
  TagCacheStore({Future<String> Function()? rootPathProvider});

  Future<bool> exists(String profileId, String plcId) async => false;

  Future<CachedTagList?> read(
    String profileId,
    String plcId, {
    String protocol = 'eip',
  }) async => null;

  Future<void> write(
    String profileId,
    String plcId,
    List<TagInfo> tags, {
    String protocol = 'eip',
  }) async {}

  Future<void> delete(String profileId, String plcId) async {}

  Future<void> deleteProfile(String profileId) async {}
}
