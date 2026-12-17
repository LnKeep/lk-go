import 'dart:async';

import 'gateway_access.dart';
import 'gateway_errors.dart';

/// The LineKeeper device's own alarms ("On the device"): the events its
/// rules raised on the PLC values it reads, and the summary the app's
/// alarm banner counts. Read only.
///
/// Source of truth: `GET /api/alarms/events` and `GET /api/alarms/summary`
/// (lk-on/docs/LKGO_SOURCE_CONTRACT.md §7, "Alarms"). The parser is
/// tolerant on purpose: unknown keys are ignored, a missing optional key
/// never throws, and a malformed item is skipped instead of failing the
/// whole list — the device and the app are released independently.
/// Platform-neutral (no dart:io).

// ---- parsing helpers ----

String? _str(Object? v) => v is String ? v : null;

int _int(Object? v, [int fallback = 0]) => v is num ? v.toInt() : fallback;

/// A value the device sends as a string ("0.0", "1"); numbers and bools
/// are shown the same way instead of being lost.
String? _valueText(Object? v) => switch (v) {
  final String s => s,
  final num n => '$n',
  final bool b => b ? '1' : '0',
  _ => null,
};

/// Matches a time zone designator at the end of an ISO-8601 time: `Z`,
/// `+00:00`, `-0500`, `+01`.
final RegExp _zoneEnd = RegExp(
  r'(Z|[+-]\d{2}(:?\d{2})?)$',
  caseSensitive: false,
);

/// Parses a timestamp of the device. The device writes naive ISO-8601 in
/// UTC with microseconds and no `Z` (`2026-10-04T06:37:06.536814`,
/// `datetime.utcnow`), so a time without a zone is read as UTC; one with a
/// zone (`+00:00`, as the history answers carry) keeps it. The result is
/// always UTC; show it with `toLocal()`. Null for anything unreadable.
DateTime? parseDeviceTime(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  if (text.isEmpty) return null;
  // A date without a time part ("2026-10-04") never has a zone to find.
  final hasTime = text.contains('T') || text.contains(' ');
  final parsed = DateTime.tryParse(
    hasTime && !_zoneEnd.hasMatch(text) ? '${text}Z' : text,
  );
  return parsed?.toUtc();
}

// ---- model ----

/// `severity` of a device alarm.
enum DeviceAlarmSeverity {
  info,
  warning,
  critical;

  /// Unknown words (a newer device) read as a warning, never as nothing.
  static DeviceAlarmSeverity parse(Object? v) => switch (v) {
    'info' => info,
    'critical' => critical,
    _ => warning,
  };
}

/// One event of `GET /api/alarms/events` (also an item of the summary's
/// `latest`).
class DeviceAlarm {
  const DeviceAlarm({
    required this.id,
    required this.tagName,
    required this.ruleName,
    required this.severity,
    required this.active,
    this.ruleId = 0,
    this.message,
    this.tsOn,
    this.tsOff,
    this.valueOn,
    this.peakValue,
    this.ackedBy,
    this.ackedAt,
  });

  /// Null when the item is not a JSON object.
  static DeviceAlarm? fromJson(Object? json) {
    if (json is! Map) return null;
    final tsOff = parseDeviceTime(json['ts_off']);
    return DeviceAlarm(
      id: _int(json['id']),
      ruleId: _int(json['rule_id']),
      tagName: _str(json['tag_name']) ?? '',
      ruleName: _str(json['rule_name']) ?? '',
      severity: DeviceAlarmSeverity.parse(json['severity']),
      message: _str(json['message']),
      tsOn: parseDeviceTime(json['ts_on']),
      tsOff: tsOff,
      valueOn: _valueText(json['value_on']),
      peakValue: _valueText(json['peak_value']),
      ackedBy: _str(json['acked_by']),
      ackedAt: parseDeviceTime(json['acked_at']),
      // The device sends `active`; without it a cleared time says it.
      active: json['active'] is bool ? json['active'] as bool : tsOff == null,
    );
  }

  final int id;
  final int ruleId;

  /// The PLC tag the rule watches; "Why is it off?" opens for it.
  final String tagName;
  final String ruleName;
  final DeviceAlarmSeverity severity;

  /// The rule's own text; null when it has none.
  final String? message;

  /// When it came on / went off, in UTC; [tsOff] is null while active.
  final DateTime? tsOn;
  final DateTime? tsOff;

  /// The value that raised it and the most extreme one since (as the
  /// device wrote them).
  final String? valueOn;
  final String? peakValue;
  final String? ackedBy;
  final DateTime? ackedAt;
  final bool active;

  /// The line to show: the rule's name, else its message, else the tag.
  String get title {
    if (ruleName.isNotEmpty) return ruleName;
    final text = message;
    if (text != null && text.isNotEmpty) return text;
    return tagName.isNotEmpty ? tagName : 'Alarm';
  }

  /// The rule's own text when [title] is the rule's name; null otherwise.
  String? get detail {
    final text = message;
    return ruleName.isNotEmpty && text != null && text.isNotEmpty ? text : null;
  }
}

/// Body of `GET /api/alarms/events`.
class DeviceAlarmList {
  const DeviceAlarmList({this.events = const [], this.next});

  /// Throws [FormatException] only when the body is not a JSON object.
  factory DeviceAlarmList.fromJson(Object? json) {
    if (json is! Map) {
      throw const FormatException('The alarm list is not a JSON object.');
    }
    final events = json['events'];
    return DeviceAlarmList(
      events: [
        if (events is List)
          for (final item in events) ?DeviceAlarm.fromJson(item),
      ],
      next: json['next'] is num ? _int(json['next']) : null,
    );
  }

  /// Newest first, as the device sends them.
  final List<DeviceAlarm> events;

  /// The cursor for "only newer than this" (`since_id`); unused for now.
  final int? next;

  /// Alarms that are on right now.
  List<DeviceAlarm> get active => [
    for (final e in events)
      if (e.active) e,
  ];

  /// Cleared alarms, the most recently cleared first.
  List<DeviceAlarm> get cleared {
    final list = [
      for (final e in events)
        if (!e.active) e,
    ];
    list.sort((a, b) {
      final x = a.tsOff ?? a.tsOn;
      final y = b.tsOff ?? b.tsOn;
      if (x == null || y == null) return 0;
      return y.compareTo(x);
    });
    return list;
  }
}

/// Body of `GET /api/alarms/summary`.
class DeviceAlarmSummary {
  const DeviceAlarmSummary({
    this.active = 0,
    this.unacked = 0,
    this.bySeverity = const {},
    this.latest = const [],
  });

  /// Throws [FormatException] only when the body is not a JSON object.
  factory DeviceAlarmSummary.fromJson(Object? json) {
    if (json is! Map) {
      throw const FormatException('The alarm summary is not a JSON object.');
    }
    final severity = json['by_severity'];
    final latest = json['latest'];
    return DeviceAlarmSummary(
      active: _int(json['active']),
      unacked: _int(json['unacked']),
      bySeverity: {
        if (severity is Map)
          for (final e in severity.entries)
            if (e.key is String && e.value is num)
              e.key as String: (e.value as num).toInt(),
      },
      latest: [
        if (latest is List)
          for (final item in latest) ?DeviceAlarm.fromJson(item),
      ],
    );
  }

  /// How many alarms are on; what the banner counts.
  final int active;
  final int unacked;
  final Map<String, int> bySeverity;

  /// The most recent alarms, as the device chose them.
  final List<DeviceAlarm> latest;

  /// Same counts and the same newest alarm: nothing a screen shows moved.
  bool sameAs(DeviceAlarmSummary other) =>
      active == other.active &&
      unacked == other.unacked &&
      (latest.isEmpty ? null : latest.first.id) ==
          (other.latest.isEmpty ? null : other.latest.first.id);
}

// ---- requests ----

/// Most events one request asks for (the device allows 1..1000).
const int deviceAlarmLimit = 200;

/// The device's alarms, newest first. [request] is the authorised door
/// ([GatewayAccess.authorizedRequest]). Raises what the door raises, plus
/// [GatewayException] for an answer the app cannot read.
Future<DeviceAlarmList> fetchDeviceAlarms(
  GatewayRequester request, {
  int limit = deviceAlarmLimit,
}) async {
  try {
    final reply = await request('GET', '/api/alarms/events?limit=$limit');
    return DeviceAlarmList.fromJson(reply);
  } on FormatException {
    throw GatewayException('The device sent a reply the app cannot read.');
  }
}

/// The device's alarm counts (`GET /api/alarms/summary`).
Future<DeviceAlarmSummary> fetchDeviceAlarmSummary(
  GatewayRequester request,
) async {
  try {
    final reply = await request('GET', '/api/alarms/summary');
    return DeviceAlarmSummary.fromJson(reply);
  } on FormatException {
    throw GatewayException('The device sent a reply the app cannot read.');
  }
}

/// A failure shown to the person: the device's or the app's own text.
String deviceErrorText(Object error) => switch (error) {
  GatewayAuthException(:final message) => message,
  GatewayException(:final message) => message,
  TimeoutException() => 'The device did not answer in time.',
  _ => 'Could not read the device.',
};
