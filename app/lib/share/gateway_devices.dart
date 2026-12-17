import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// Session-store key of a device by the `device_id` its `/api/health`
/// reports. Unlike the mDNS name or the address it names the device
/// itself, so every way of reaching it finds the same sign-in.
String gatewayDeviceKey(String deviceId) => 'device:$deviceId';

/// Inverse of [gatewayDeviceKey]; null for any other kind of key.
String? gatewayDeviceIdOfKey(String? key) =>
    key != null && key.startsWith('device:') && key.length > 7
    ? key.substring(7)
    : null;

/// A reachable LineKeeper gateway: discovered over mDNS or typed in by
/// address. Manual targets exist because industrial WiFi routinely
/// blocks multicast (and the Android emulator NATs it away) — mDNS is
/// the happy path, not the only path.
class GatewayTarget {
  GatewayTarget({
    required this.label,
    required this.host,
    required this.port,
    required this.serviceKey,
    this.isScreen = false,
    this.manual = false,
    this.deviceId,
  });

  GatewayTarget.manual({required this.host, required this.port, this.deviceId})
    : label = 'LineKeeper device',
      serviceKey = 'manual:$host:$port',
      isScreen = false,
      manual = true;

  /// Model label for discovered devices ("LineKeeper Box"/"… Screen").
  final String label;
  final String host;
  final int port;

  /// Session-store key. For discovered devices the mDNS service name —
  /// stable across DHCP address changes; manual devices key by address.
  final String serviceKey;
  final bool isScreen;
  final bool manual;

  /// The `device_id` the device reported in `/api/health`, when known.
  /// The sign-in is then also kept under [gatewayDeviceKey] so the same
  /// device is found by its id, whichever address or name reached it.
  final String? deviceId;

  /// Every session-store key of this device: the service key, plus the
  /// device-id key when the id is known. Sign-in writes and sign-out
  /// clears all of them.
  List<String> get sessionKeys => [
    serviceKey,
    if (deviceId != null) gatewayDeviceKey(deviceId!),
  ];

  GatewayTarget withDeviceId(String? id) => GatewayTarget(
    label: label,
    host: host,
    port: port,
    serviceKey: serviceKey,
    isScreen: isScreen,
    manual: manual,
    deviceId: id == null || id.isEmpty ? null : id,
  );

  Uri get appUrl => Uri.parse('http://$host:$port/');

  String get address => '$host:$port';
}

/// Parses user input like "lk.local", "192.168.1.38:5000" or a pasted
/// "http://lk.local:5000/" into (host, port). Returns null when it is
/// not usable as an address.
(String, int)? parseGatewayAddress(String input) {
  var text = input.trim();
  if (text.isEmpty) return null;
  text = text.replaceFirst(RegExp('^https?://'), '').split('/').first.trim();
  if (text.isEmpty) return null;
  var host = text;
  var port = 5000;
  final colon = text.lastIndexOf(':');
  // A lone colon separates the port; more of them means IPv6, which the
  // gateways never advertise — reject instead of guessing.
  if (colon >= 0) {
    if (text.indexOf(':') != colon) return null;
    host = text.substring(0, colon).trim();
    final parsed = int.tryParse(text.substring(colon + 1).trim());
    if (host.isEmpty || parsed == null || parsed < 1 || parsed > 65535) {
      return null;
    }
    port = parsed;
  }
  if (host.contains(' ')) return null;
  return (host, port);
}

/// Manually added devices, persisted so a plant network where multicast
/// is blocked only asks for the address once.
class ManualDeviceStore {
  static const _key = 'lk.manual.devices.v1';

  Future<List<GatewayTarget>> all() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return [
        for (final entry in decoded)
          if (entry is Map && entry['host'] is String && entry['port'] is int)
            GatewayTarget.manual(
              host: entry['host'] as String,
              port: entry['port'] as int,
            ),
      ];
    } catch (_) {
      return [];
    }
  }

  Future<GatewayTarget> add(String host, int port) async {
    final target = GatewayTarget.manual(host: host, port: port);
    final existing = await all();
    if (!existing.any((t) => t.serviceKey == target.serviceKey)) {
      existing.add(target);
      await _persist(existing);
    }
    return target;
  }

  Future<void> remove(GatewayTarget target) async {
    final existing = await all();
    existing.removeWhere((t) => t.serviceKey == target.serviceKey);
    await _persist(existing);
  }

  Future<void> _persist(List<GatewayTarget> targets) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode([
        for (final t in targets) {'host': t.host, 'port': t.port},
      ]),
    );
  }
}

/// One /api/health probe; null when the device does not answer in time.
Future<Map<String, dynamic>?> fetchGatewayHealth(String host, int port) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
  try {
    final req = await client.getUrl(Uri.parse('http://$host:$port/api/health'));
    final res = await req.close().timeout(const Duration(seconds: 3));
    final body = await res
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 3));
    final parsed = json.decode(body);
    return parsed is Map<String, dynamic> ? parsed : null;
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

/// The `device_id` of the device at [host]:[port] (null when it does not
/// answer or is too old to report one).
Future<String?> fetchGatewayDeviceId(String host, int port) async {
  final id = (await fetchGatewayHealth(host, port))?['device_id'];
  return id is String && id.isNotEmpty ? id : null;
}
