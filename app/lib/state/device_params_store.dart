import 'dart:convert';

import 'package:eip_client/core.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Per-device manual parameter maps for the generic CIP device card,
/// keyed by serial number (stable across DHCP) with the IP address as
/// the fallback key. Additive JSON in one preferences blob.
class DeviceParamsStore {
  DeviceParamsStore([SharedPreferencesAsync? preferences])
    : _preferences = preferences ?? SharedPreferencesAsync();

  static const String _key = 'lk.device.params.v1';

  final SharedPreferencesAsync _preferences;

  Future<Map<String, List<CipParamSpec>>> _loadAll() async {
    final raw = await _preferences.getString(_key);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final entry in decoded.entries)
          if (entry.value is List)
            entry.key as String: [
              for (final item in entry.value as List)
                if (item is Map) ...?_specOrNull(item.cast<String, Object?>()),
            ],
      };
    } on FormatException {
      return {};
    }
  }

  List<CipParamSpec>? _specOrNull(Map<String, Object?> json) {
    final spec = CipParamSpec.fromJson(json);
    return spec == null ? null : [spec];
  }

  Future<List<CipParamSpec>> load(String deviceKey) async =>
      (await _loadAll())[deviceKey] ?? const [];

  Future<void> save(String deviceKey, List<CipParamSpec> specs) async {
    final all = await _loadAll();
    if (specs.isEmpty) {
      all.remove(deviceKey);
    } else {
      all[deviceKey] = specs;
    }
    await _preferences.setString(
      _key,
      jsonEncode({
        for (final entry in all.entries)
          entry.key: [for (final spec in entry.value) spec.toJson()],
      }),
    );
  }
}
