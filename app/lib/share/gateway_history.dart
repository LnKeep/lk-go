import 'gateway_access.dart';
import 'gateway_alarms.dart' show parseDeviceTime;
import 'gateway_errors.dart';

/// The history a LineKeeper device recorded for one tag (`POST
/// /api/data/batch`, `type: "history"`; contract §7 "History chart").
/// Numeric tags need the device's recorder database, BOOL and I/O bits
/// come from its event ring — so a tag can legitimately have no history.
/// Platform-neutral (no dart:io).

/// Ranges the device accepts, in the order the chips show them.
const List<String> deviceHistoryRanges = [
  '15m',
  '1h',
  '8h',
  '24h',
  '7d',
  '30d',
];

/// The range a chart opens with.
const String deviceHistoryDefaultRange = '1h';

/// Points one request asks for (the device sends at most 200).
const int deviceHistoryMaxPoints = 200;

class DeviceHistoryPoint {
  const DeviceHistoryPoint(this.time, this.value);

  /// UTC; show it with `toLocal()`.
  final DateTime time;
  final double value;
}

/// What the device answered for one tag.
class DeviceHistory {
  const DeviceHistory({this.points = const [], this.error});

  /// Oldest first. Empty when the device has nothing for the tag in the
  /// range (not an error).
  final List<DeviceHistoryPoint> points;

  /// The device's own text when it answered `{"error": …}` for the tag
  /// (an unknown tag, a recorder that is not running); null otherwise.
  final String? error;

  /// Reads one item of the batch answer: a list of `{time, value}`
  /// (tolerant: a point without a readable time or number is skipped), or
  /// `{"error": "<text>"}`. Throws [FormatException] for anything else.
  factory DeviceHistory.fromJson(Object? item) {
    if (item is List) {
      final points = <DeviceHistoryPoint>[];
      for (final p in item) {
        if (p is! Map) continue;
        final time = parseDeviceTime(p['time']);
        final value = switch (p['value']) {
          final num n when n.isFinite => n.toDouble(),
          final bool b => b ? 1.0 : 0.0,
          _ => null,
        };
        if (time != null && value != null) {
          points.add(DeviceHistoryPoint(time, value));
        }
      }
      points.sort((a, b) => a.time.compareTo(b.time));
      return DeviceHistory(points: points);
    }
    if (item is Map && item['error'] != null) {
      final text = item['error'];
      return DeviceHistory(
        error: text is String && text.trim().isNotEmpty
            ? text
            : 'The device could not read the history of this tag.',
      );
    }
    throw const FormatException('The history item is neither list nor error.');
  }
}

/// The body to send for one tag over [range].
Map<String, Object?> deviceHistoryBody(String tag, String range) => {
  'items': [
    {
      'tag': tag,
      'type': 'history',
      'range': range,
      'max_points': deviceHistoryMaxPoints,
    },
  ],
};

/// Asks the device for the history of [tag] over [range] (one of
/// [deviceHistoryRanges]). [request] is the authorised door
/// ([GatewayAccess.authorizedRequest]). Network and sign-in failures are
/// thrown; the device's own `{"error"}` for the tag comes back in
/// [DeviceHistory.error].
Future<DeviceHistory> fetchDeviceHistory(
  GatewayRequester request,
  String tag,
  String range,
) async {
  try {
    final reply = await request(
      'POST',
      '/api/data/batch',
      body: deviceHistoryBody(tag, range),
    );
    final results = reply is Map ? reply['results'] : null;
    if (results is! List || results.isEmpty) {
      throw const FormatException('No results in the history answer.');
    }
    return DeviceHistory.fromJson(results.first);
  } on FormatException {
    throw GatewayException('The device sent a reply the app cannot read.');
  }
}
