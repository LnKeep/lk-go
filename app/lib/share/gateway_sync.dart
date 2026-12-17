import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../model/models.dart';
import 'gateway_http.dart';

// The auth / transport errors live with the HTTP helper; callers of this
// file keep seeing them from here.
export 'gateway_http.dart' show GatewayAuthException, GatewayException;

/// Talking to a LineKeeper gateway (Level 2): sign-in, pulling its
/// dashboards + control panel into an equipment profile, pushing a
/// profile back as ONE named dashboard (the gateway merge endpoint never
/// touches the other dashboards) plus its panel pages upserted by name
/// into the gateway's control panel — other panels are left alone.
///
/// Mapping is lossy on purpose and every skip is counted and reported —
/// silent drops read as bugs. Dashboard write controls stay on the
/// phone (the gateway dashboard has no equivalent widgets); the operator
/// panel maps to the gateway's control panel both ways.

class GatewaySession {
  GatewaySession({required this.token, required this.role});

  final String token;
  final String role;

  Map<String, Object?> toJson() => {'token': token, 'role': role};

  static GatewaySession? fromJson(Object? json) {
    if (json is! Map) return null;
    final token = json['token'];
    final role = json['role'];
    if (token is! String || role is! String) return null;
    return GatewaySession(token: token, role: role);
  }
}

/// The device's own role name as the app shows it.
String gatewayRoleLabel(String role) => switch (role) {
  'engineer' => 'Administrator',
  'viewer' => 'Viewer',
  'operator' => 'Operator',
  _ => role,
};

/// Per-device session store, keyed by the mDNS service name — it is
/// stable across DHCP address changes. A device that reports a
/// `device_id` is also reachable under `device:<device_id>`
/// ([gatewayDeviceKey]): one session, several keys (see
/// [GatewayTarget.sessionKeys]).
///
/// This store is the only place a device token lives: never in an
/// equipment profile, an export file or a share link.
class GatewaySessionStore {
  static const _key = 'lk.gateway.sessions.v1';

  Future<Map<String, GatewaySession>> _all() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final entry in decoded.entries)
          if (GatewaySession.fromJson(entry.value) != null)
            entry.key as String: GatewaySession.fromJson(entry.value)!,
      };
    } catch (_) {
      return {};
    }
  }

  Future<GatewaySession?> read(String serviceKey) async =>
      (await _all())[serviceKey];

  Future<void> write(String serviceKey, GatewaySession session) async {
    final all = await _all();
    all[serviceKey] = session;
    await _persist(all);
  }

  Future<void> clear(String serviceKey) async {
    final all = await _all();
    all.remove(serviceKey);
    await _persist(all);
  }

  /// Stores one session under every key of a device.
  Future<void> writeAll(Iterable<String> keys, GatewaySession session) async {
    final all = await _all();
    for (final key in keys) {
      all[key] = session;
    }
    await _persist(all);
  }

  /// Signs out: drops the session under every key of a device.
  Future<void> clearAll(Iterable<String> keys) async {
    final all = await _all();
    keys.forEach(all.remove);
    await _persist(all);
  }

  Future<void> _persist(Map<String, GatewaySession> all) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode({for (final e in all.entries) e.key: e.value.toJson()}),
    );
  }
}

/// Result of a pull or push: what made it across and what did not.
class GatewaySyncReport {
  GatewaySyncReport({
    required this.transferred,
    required this.skipped,
    this.detail = '',
    this.warnings = const [],
  });

  /// Widgets that made it across.
  final int transferred;

  /// Skip reason -> count ("table", "write controls", "panel gauge", …).
  final Map<String, int> skipped;

  final String detail;

  /// Human-readable caveats about the transfer (e.g. the device has no
  /// PLC address yet) — shown in the report dialog, never dropped.
  final List<String> warnings;

  String get skippedSummary => skipped.isEmpty
      ? ''
      : (skipped.entries.map((e) => '${e.key}×${e.value}').join(', '));
}

/// Signs in and returns a session. Role is the gateway's: 'engineer'
/// (shown as Administrator) or 'operator'.
Future<GatewaySession> gatewayLogin(
  String host,
  int port, {
  required String role,
  required String password,
}) async {
  final res = await gatewayRequest(
    'POST',
    host,
    port,
    '/api/auth/login',
    body: {'role': role, 'password': password},
  );
  if (res is! Map || res['token'] is! String) {
    throw GatewayException('Unexpected sign-in response.');
  }
  return GatewaySession(
    token: res['token'] as String,
    role: (res['role'] as String?) ?? role,
  );
}

// ---- panel mapping: app panel kinds <-> control panel widget types ----

/// Control-panel widget type for an app panel kind; null = no equivalent.
String? _panelTypeFor(WidgetKind kind) => switch (kind) {
  WidgetKind.button || WidgetKind.pulse => 'momentary_button',
  WidgetKind.toggle || WidgetKind.latch => 'maintained_button',
  WidgetKind.input => 'numeric_input',
  WidgetKind.led => 'indicator',
  WidgetKind.number => 'numeric_display',
  _ => null,
};

/// App kind for a control-panel widget. `appKind` is the round-trip hint
/// this app wrote on push (the web panel keeps unknown fields); it is
/// only trusted when it still matches the widget's actual type, so a
/// panel edited on the web cannot smuggle in a stale kind.
WidgetKind? _kindFromPanelType(String type, Object? appKind) {
  final base = switch (type) {
    'momentary_button' => WidgetKind.button,
    'maintained_button' => WidgetKind.latch,
    'indicator' => WidgetKind.led,
    'numeric_display' => WidgetKind.number,
    'numeric_input' => WidgetKind.input,
    _ => null,
  };
  if (base == null) return null;
  final declared = WidgetKind.values.asNameMap()[appKind];
  if (declared != null && _panelTypeFor(declared) == type) return declared;
  return base;
}

/// Parses the gateway's `hmi_ctrl_widgets` blob the same way the web
/// panel does (static/control.js _parsePanels): either a legacy flat
/// widget array (one panel named "Panel 1") or `{panels: [...]}`.
List<Map<String, Object?>> _parseGatewayPanels(Object? blob) {
  if (blob is! String || blob.isEmpty) return [];
  Object? data;
  try {
    data = jsonDecode(blob);
  } catch (_) {
    return [];
  }
  if (data is List) {
    return [
      {'id': 'p1', 'name': 'Panel 1', 'widgets': data},
    ];
  }
  if (data is Map && data['panels'] is List) {
    return [
      for (final p in data['panels'] as List)
        if (p is Map) p.cast<String, Object?>(),
    ];
  }
  return [];
}

/// Gateway panel names the push will create or replace, page-indexed.
/// Public so the confirm dialog can name what gets overwritten.
List<String> panelPushNames(EquipmentProfile profile) {
  final count = profile.pageCountOf(panel: true);
  final names = profile.pageNamesOf(panel: true);
  return [
    for (var i = 0; i < count; i++)
      i < names.length && names[i].isNotEmpty ? names[i] : 'Panel ${i + 1}',
  ];
}

// ---- pull: gateway dashboards -> one equipment profile ----

WidgetKind? _kindFromGateway(String type) => switch (type) {
  'stat' || 'counter' => WidgetKind.number,
  'gauge' => WidgetKind.gauge,
  'line_chart' => WidgetKind.trend,
  'boolean' => WidgetKind.led,
  'error_code' => WidgetKind.status,
  _ => null,
};

/// Pulls every dashboard of the device's active machine profile into ONE
/// profile (each gateway dashboard becomes a page) plus the gateway's
/// control panel (each gateway panel becomes a panel page). Returns the
/// assembled profile (not yet added to the app state) and the report.
Future<(EquipmentProfile, GatewaySyncReport)> gatewayPull(
  String host,
  int port,
  GatewaySession session, {
  required String deviceLabel,
}) async {
  final boards = await gatewayRequest(
    'GET',
    host,
    port,
    '/api/dashboard',
    token: session.token,
  );
  if (boards is! List) throw GatewayException('Unexpected dashboard list.');

  String plcHost = '';
  try {
    final health = await gatewayRequest('GET', host, port, '/api/health');
    plcHost = ((health as Map?)?['plc'] as Map?)?['ip'] as String? ?? '';
  } catch (_) {}

  final widgets = <DashboardWidgetConfig>[];
  final pages = <String>[];
  final skipped = <String, int>{};
  var nextId = 0;

  for (final board in boards) {
    if (board is! Map) continue;
    final page = pages.length;
    pages.add((board['name'] as String?) ?? 'Page ${page + 1}');
    for (final w in (board['widgets'] as List? ?? const [])) {
      if (w is! Map) continue;
      final type = (w['widget_type'] as String?) ?? '';
      final kind = _kindFromGateway(type);
      final tag = (w['tag_name'] as String?) ?? '';
      if (kind == null || tag.isEmpty) {
        skipped[type.isEmpty ? 'unknown' : type] =
            (skipped[type.isEmpty ? 'unknown' : type] ?? 0) + 1;
        continue;
      }
      widgets.add(
        DashboardWidgetConfig(
          id: 'gw${DateTime.now().millisecondsSinceEpoch}_${nextId++}',
          tag: tag,
          kind: kind,
          label: w['title'] as String?,
          min: (w['gauge_min'] as num?)?.toDouble() ?? 0,
          max: (w['gauge_max'] as num?)?.toDouble() ?? 100,
          page: page,
        ),
      );
    }
  }

  // Control panel of the same machine profile (/api/settings blob).
  final panelWidgets = <DashboardWidgetConfig>[];
  final panelPages = <String>[];
  final settings = await gatewayRequest(
    'GET',
    host,
    port,
    '/api/settings',
    token: session.token,
  );
  final gwPanels = _parseGatewayPanels(
    settings is Map ? settings['hmi_ctrl_widgets'] : null,
  );
  for (final gwPanel in gwPanels) {
    final page = panelPages.length;
    panelPages.add((gwPanel['name'] as String?) ?? 'Panel ${page + 1}');
    for (final w in (gwPanel['widgets'] as List? ?? const [])) {
      if (w is! Map) continue;
      final type = (w['type'] as String?) ?? '';
      final kind = _kindFromPanelType(type, w['appKind']);
      final tag = (w['tag'] as String?) ?? '';
      if (kind == null || tag.isEmpty) {
        final key = 'panel ${type.isEmpty ? 'unknown' : type}';
        skipped[key] = (skipped[key] ?? 0) + 1;
        continue;
      }
      final label = (w['label'] as String?) ?? '';
      panelWidgets.add(
        DashboardWidgetConfig(
          id: 'gw${DateTime.now().millisecondsSinceEpoch}_p${nextId++}',
          tag: tag,
          kind: kind,
          label: label.isEmpty ? null : label,
          unit: (w['unit'] as String?) ?? '',
          min: (w['min'] as num?)?.toDouble() ?? 0,
          max: (w['max'] as num?)?.toDouble() ?? 100,
          scale: (w['scale'] as num?)?.toDouble() ?? 1,
          accent:
              WidgetAccent.values.asNameMap()[w['accent']] ?? WidgetAccent.blue,
          page: page,
        ),
      );
    }
  }

  final profile = EquipmentProfile(
    id: 'gateway-pull',
    name: 'From $deviceLabel',
    plcs: [
      PlcConnection(
        id: 'plc1',
        name: plcHost.isEmpty ? 'PLC (set the address)' : 'PLC',
        host: plcHost,
      ),
    ],
    widgets: widgets,
    dashboardPages: pages,
    panel: panelWidgets,
    panelPages: panelPages,
  );
  final detail = [
    '${pages.length} dashboards',
    if (panelPages.isNotEmpty)
      '${panelPages.length} panel${panelPages.length == 1 ? '' : 's'}',
  ].join(', ');
  return (
    profile,
    GatewaySyncReport(
      transferred: widgets.length + panelWidgets.length,
      skipped: skipped,
      detail: detail,
      warnings: [
        if (plcHost.isEmpty)
          'The device has no active PLC. Set the controller address in '
              'the equipment profile, or it will not connect.',
      ],
    ),
  );
}

// ---- push: one profile dashboard -> one named gateway dashboard ----

String? _gatewayTypeFor(WidgetKind kind) => switch (kind) {
  WidgetKind.number => 'stat',
  WidgetKind.gauge => 'gauge',
  WidgetKind.trend => 'line_chart',
  WidgetKind.led => 'boolean',
  WidgetKind.status => 'error_code',
  _ => null,
};

/// Pushes the profile's dashboard widgets as one gateway dashboard named
/// after the profile. Creates it or replaces it; other dashboards on the
/// device are never touched. The profile's panel pages are then upserted
/// by name into the gateway's control panel — panels with other names
/// stay as they are.
Future<GatewaySyncReport> gatewayPush(
  String host,
  int port,
  GatewaySession session,
  EquipmentProfile profile,
) async {
  final widgets = <Map<String, Object?>>[];
  final skipped = <String, int>{};

  for (final w in profile.widgets) {
    if (w.kind.writes) {
      skipped['write controls'] = (skipped['write controls'] ?? 0) + 1;
      continue;
    }
    final type = _gatewayTypeFor(w.kind);
    if (type == null) {
      skipped[w.kind.name] = (skipped[w.kind.name] ?? 0) + 1;
      continue;
    }
    final i = widgets.length;
    widgets.add({
      'tag_name': w.tag,
      'widget_type': type,
      'title': w.label,
      'position_x': (i % 2) * 6,
      'position_y': (i ~/ 2) * 4,
      'width': 6,
      'height': 4,
      if (w.kind == WidgetKind.gauge) 'gauge_min': w.min,
      if (w.kind == WidgetKind.gauge) 'gauge_max': w.max,
    });
  }

  await gatewayRequest(
    'POST',
    host,
    port,
    '/api/dashboard/merge',
    token: session.token,
    body: {'name': profile.name, 'widgets': widgets},
  );

  final panelCount = await _pushPanels(host, port, session, profile, skipped);
  return GatewaySyncReport(
    transferred: widgets.length + panelCount,
    skipped: skipped,
    detail: [
      '${widgets.length} dashboard widgets',
      if (panelCount > 0) '$panelCount panel controls',
    ].join(', '),
  );
}

/// Upserts the profile's panel pages into the gateway's control panel
/// blob. Returns the number of controls pushed; skips are counted into
/// [skipped]. Pages where nothing maps are NOT pushed — replacing an
/// existing gateway panel with an empty one would be a silent wipe.
Future<int> _pushPanels(
  String host,
  int port,
  GatewaySession session,
  EquipmentProfile profile,
  Map<String, int> skipped,
) async {
  if (profile.panel.isEmpty) return 0;

  final names = panelPushNames(profile);
  final byName = <String, List<Map<String, Object?>>>{};
  for (final w in profile.panel) {
    final page = profile.pageOf(w, panel: true);
    final type = _panelTypeFor(w.kind);
    if (type == null) {
      final key = 'panel ${w.kind.name}';
      skipped[key] = (skipped[key] ?? 0) + 1;
      continue;
    }
    byName.putIfAbsent(names[page], () => []).add({
      'id': w.id,
      'type': type,
      'tag': w.tag,
      'label': w.label,
      // Round-trip extras: the web panel ignores unknown fields but
      // keeps them, so a later pull restores the exact kind and look.
      'appKind': w.kind.name,
      'accent': w.accent.name,
      if (w.unit.isNotEmpty) 'unit': w.unit,
      if (w.scale != 1) 'scale': w.scale,
      if (w.min != 0) 'min': w.min,
      if (w.max != 100) 'max': w.max,
    });
  }
  if (byName.isEmpty) return 0;

  final settings = await gatewayRequest(
    'GET',
    host,
    port,
    '/api/settings',
    token: session.token,
  );
  final panels = _parseGatewayPanels(
    settings is Map ? settings['hmi_ctrl_widgets'] : null,
  );
  var seq = DateTime.now().millisecondsSinceEpoch;
  for (final entry in byName.entries) {
    final existing = panels.indexWhere((p) => p['name'] == entry.key);
    if (existing >= 0) {
      panels[existing] = {...panels[existing], 'widgets': entry.value};
    } else {
      panels.add({
        'id': 'lk${seq++}',
        'name': entry.key,
        'widgets': entry.value,
      });
    }
  }
  await gatewayRequest(
    'POST',
    host,
    port,
    '/api/settings',
    token: session.token,
    body: {
      'hmi_ctrl_widgets': jsonEncode({'panels': panels}),
    },
  );
  return byName.values.fold<int>(0, (sum, widgets) => sum + widgets.length);
}
