/// Persisted app models: equipment profiles (one machine = one or more
/// PLCs + a shared dashboard + a shared operator panel), stored as JSON
/// and exchangeable as a file.
library;

import 'dart:convert';

const String _profileFileType = 'plc-dashboard-profile';

/// Default HTTP port of a LineKeeper device (LK On source).
const int lkOnDefaultPort = 5000;

/// Wraps a profile into the shareable file format (version 2).
String profileToShareJson(EquipmentProfile profile) =>
    const JsonEncoder.withIndent('  ').convert({
      'type': _profileFileType,
      'version': 2,
      'profile': profile.toJson(),
    });

/// Parses a shared profile file — both the current multi-PLC format and
/// the original single-controller version 1. Throws [FormatException]
/// with a user-presentable message when the file is not a profile.
EquipmentProfile profileFromShareJson(String text) {
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (_) {
    throw const FormatException('This file is not a valid profile (not JSON).');
  }
  if (decoded is! Map || decoded['type'] != _profileFileType) {
    throw const FormatException(
      'This file is not a LineKeeper machine profile.',
    );
  }
  final body = decoded['profile'];
  if (body is! Map) {
    throw const FormatException('The profile file is missing its body.');
  }
  try {
    return EquipmentProfile.fromJson(body.cast<String, Object?>());
  } catch (_) {
    throw const FormatException('The profile file is damaged.');
  }
}

enum WidgetKind {
  number,
  gauge,
  led,
  trend,

  /// Writes a BOOL: an on-screen switch with confirmation.
  toggle,

  /// Writes a numeric value typed into a dialog.
  input,

  /// Hold-to-run: writes 1 while pressed, 0 on release (momentary).
  button,

  /// One tap: writes 1, then 0 half a second later (command pulse).
  pulse,

  /// Maintained pushbutton: one tap writes the opposite value and it
  /// stays — switch semantics with a panel-button face.
  latch,

  /// An integer tag (or 1-D integer array) shown as a strip of numbered
  /// bit cells — shift registers tracking product along stations.
  bits,

  /// Alarm words: an integer tag (or 1-D integer array) where every bit
  /// is one alarm. [DashboardWidgetConfig.messages] maps bit numbers to
  /// operator-facing texts, the way HMI alarm lists do.
  alarms,

  /// Status code: an integer tag whose value names a machine state.
  /// [DashboardWidgetConfig.messages] maps values to texts
  /// ("0" -> STOPPED, "2" -> CHANGEOVER); the tile shows the text.
  status;

  /// Kinds that write into the controller.
  bool get writes =>
      this == toggle ||
      this == input ||
      this == button ||
      this == pulse ||
      this == latch;

  /// Kinds rendered as large operator-panel controls.
  bool get isAction => this == button || this == pulse || this == latch;

  /// Kinds whose array tags are polled element by element
  /// (see AppState.bitSourceAddresses).
  bool get usesBitElements => this == bits || this == alarms;
}

/// Accent color of panel action buttons (start = go, stop = stop).
enum WidgetAccent { blue, green, red }

class DashboardWidgetConfig {
  DashboardWidgetConfig({
    required this.id,
    required this.tag,
    required this.kind,
    this.plcId = '',
    String? label,
    this.unit = '',
    this.min = 0,
    this.max = 100,
    this.bits = 0,
    this.scale = 1,
    this.page = 0,
    this.accent = WidgetAccent.blue,
    Map<String, String>? messages,
  }) : label = label ?? tag.split('.').last,
       messages = messages ?? {};

  final String id;
  final String tag;
  final WidgetKind kind;

  /// Which PLC of the equipment this widget reads/writes. An empty value
  /// means "the first PLC" — the version-1 format had exactly one.
  final String plcId;

  final String label;
  final String unit;

  /// Gauge scale bounds.
  final double min;
  final double max;

  /// Bit-array tiles: how many bits to show. 0 = the full type width.
  final int bits;

  /// Display scale: the tile shows raw × scale, writes send the typed
  /// value ÷ scale. Machine screens often show a register ÷10/÷100, so
  /// a scale lets tiles match the screen.
  final double scale;

  /// Which page of the dashboard/panel the widget lives on. Mutable:
  /// edit mode moves widgets between pages. Missing in JSON = 0, so
  /// profiles from before pages (and old apps reading new profiles)
  /// see one flat grid.
  int page;

  /// Panel button color; ignored by non-action kinds.
  final WidgetAccent accent;

  /// Message dictionary for [WidgetKind.alarms] (key = bit number as a
  /// string) and [WidgetKind.status] (key = tag value as a string).
  /// Mutable on purpose: texts are taught over time ("name on fire").
  final Map<String, String> messages;

  DashboardWidgetConfig withPlcId(String newPlcId) => DashboardWidgetConfig(
    id: id,
    tag: tag,
    kind: kind,
    plcId: newPlcId,
    label: label,
    unit: unit,
    min: min,
    max: max,
    bits: bits,
    scale: scale,
    page: page,
    accent: accent,
    messages: Map.of(messages),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'tag': tag,
    'kind': kind.name,
    'plcId': plcId,
    'label': label,
    'unit': unit,
    'min': min,
    'max': max,
    'bits': bits,
    // Additive: old apps ignore it and show the raw register value.
    if (scale != 1) 'scale': scale,
    // Additive: old apps ignore it and show one flat grid.
    if (page != 0) 'page': page,
    'accent': accent.name,
    if (messages.isNotEmpty) 'messages': messages,
  };

  static DashboardWidgetConfig fromJson(Map<String, Object?> json) =>
      DashboardWidgetConfig(
        id: json['id'] as String,
        tag: json['tag'] as String,
        // Tolerant on purpose: an unknown kind (profile written by a
        // newer app) must degrade to a number tile, not wipe the store.
        kind: WidgetKind.values.asNameMap()[json['kind']] ?? WidgetKind.number,
        plcId: (json['plcId'] as String?) ?? '',
        label: json['label'] as String?,
        unit: (json['unit'] as String?) ?? '',
        min: ((json['min'] as num?) ?? 0).toDouble(),
        max: ((json['max'] as num?) ?? 100).toDouble(),
        bits: ((json['bits'] as num?) ?? 0).toInt(),
        scale: _readScale(json['scale']),
        page: ((json['page'] as num?) ?? 0).toInt().clamp(0, 1 << 16),
        accent:
            WidgetAccent.values.asNameMap()[json['accent']] ??
            WidgetAccent.blue,
        messages: (json['messages'] as Map?)?.cast<String, String>(),
      );

  /// A zero or damaged scale would divide writes by zero — fall back to 1.
  static double _readScale(Object? value) {
    final scale = value is num ? value.toDouble() : 1.0;
    return scale.isFinite && scale > 0 ? scale : 1.0;
  }
}

/// One PLC inside a piece of equipment.
class PlcConnection {
  PlcConnection({
    required this.id,
    required this.name,
    required this.host,
    this.slot = 0,
    this.protocol = 'eip',
    this.port = 0,
    this.unitId = 1,
    this.rack = 0,
    this.swapWords = false,
    this.gatewayKey,
    List<NamedAddress>? addressBook,
  }) : addressBook = addressBook ?? [];

  final String id;
  String name;
  String host;

  /// CPU slot (EtherNet/IP and S7). S7-1200/1500 use slot 1, S7-300
  /// slot 2; CompactLogix uses 0.
  int slot;

  /// Wire protocol: 'eip' (EtherNet/IP, the version-1 implicit value),
  /// 'modbus' (Modbus TCP), 's7' (Siemens S7comm), 'ab_slc'
  /// (SLC-500/MicroLogix over PCCC), 'ab_plc5' (PLC-5 over PCCC,
  /// experimental) or 'lkon' (a LineKeeper device read over its HTTP
  /// API; view only unless the device has remote control set up). Additive JSON — old profiles have no key and stay
  /// EtherNet/IP.
  String protocol;

  /// S7 rack (0 for almost everything).
  int rack;

  /// TCP port; 0 = the protocol default (44818 for EIP, 502 for Modbus).
  int port;

  /// Modbus unit/slave ID.
  int unitId;

  /// Modbus 32-bit word order: false = high word first (common),
  /// true = low word first. Flipped from the address screen's live
  /// preview until the number looks sane.
  bool swapWords;

  /// LK On source only: the key of this device's sign-in in the phone's
  /// session store (`device:<device_id>`). It names the device, it is
  /// NOT a credential — the token itself never leaves that store, so it
  /// is never part of a profile, an export file or a share link.
  String? gatewayKey;

  /// The named register map (Modbus has no tag names): entered once,
  /// exported with the profile, the next shift sees names.
  final List<NamedAddress> addressBook;

  bool get isModbus => protocol == 'modbus';
  bool get isS7 => protocol == 's7';
  bool get isAbSlc => protocol == 'ab_slc';
  bool get isAbPlc5 => protocol == 'ab_plc5';

  /// A LineKeeper device used as a read-only data source.
  bool get isLkOn => protocol == 'lkon';

  /// HTTP port of an LK On source (0 = the device default).
  int get lkOnPort => port > 0 ? port : lkOnDefaultPort;

  /// Both legacy Allen-Bradley families (PCCC over EtherNet/IP).
  bool get isAbLegacy => isAbSlc || isAbPlc5;

  /// Protocols with no tag browser — points are entered as addresses.
  /// The SLC family browses its file directory; the PLC-5 cannot, so it
  /// uses the address book like Modbus and S7.
  bool get isAddressBased => isModbus || isS7 || isAbPlc5;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'host': host,
    'slot': slot,
    // Additive: defaults are omitted so old apps read old-shaped JSON.
    if (protocol != 'eip') 'protocol': protocol,
    if (port != 0) 'port': port,
    if (unitId != 1) 'unitId': unitId,
    if (rack != 0) 'rack': rack,
    if (swapWords) 'swapWords': true,
    if (gatewayKey != null) 'gatewayKey': gatewayKey,
    if (addressBook.isNotEmpty)
      'addresses': [for (final entry in addressBook) entry.toJson()],
  };

  static PlcConnection fromJson(Map<String, Object?> json) => PlcConnection(
    id: json['id'] as String,
    name: json['name'] as String,
    host: json['host'] as String,
    slot: (json['slot'] as num?)?.toInt() ?? 0,
    protocol: (json['protocol'] as String?) ?? 'eip',
    port: (json['port'] as num?)?.toInt() ?? 0,
    unitId: (json['unitId'] as num?)?.toInt() ?? 1,
    rack: (json['rack'] as num?)?.toInt() ?? 0,
    swapWords: (json['swapWords'] as bool?) ?? false,
    gatewayKey: json['gatewayKey'] as String?,
    addressBook: [
      for (final entry in (json['addresses'] as List? ?? const []))
        NamedAddress.fromJson((entry as Map).cast<String, Object?>()),
    ],
  );
}

/// One named point of a register-addressed PLC: the operator-facing
/// name for an address like "hr100:f32". The grammar itself lives in
/// the driver package; this is just the label + display scale.
class NamedAddress {
  NamedAddress({required this.name, required this.address, this.scale = 1});

  String name;

  /// Canonical driver-package spelling ("hr100", "co34", "hr10:f32").
  String address;

  /// Display scale, like [DashboardWidgetConfig.scale]: shown = raw ×
  /// scale. Copied into widgets created from this entry.
  double scale;

  Map<String, Object?> toJson() => {
    'name': name,
    'address': address,
    if (scale != 1) 'scale': scale,
  };

  static NamedAddress fromJson(Map<String, Object?> json) => NamedAddress(
    name: (json['name'] as String?) ?? '',
    address: (json['address'] as String?) ?? '',
    scale: DashboardWidgetConfig._readScale(json['scale']),
  );
}

/// A non-PLC member of a piece of equipment: an AC drive or any other
/// EtherNet/IP device, watched read-only from its own card. Devices do
/// not poll into dashboards — tapping one opens its monitor screen.
class EquipmentDevice {
  EquipmentDevice({
    required this.id,
    required this.name,
    required this.host,
    this.kind = 'cip',
    this.driveFamily,
    this.productName,
    this.category,
    this.serial,
    this.revision,
  });

  final String id;
  String name;
  String host;

  /// 'drive' opens the drive monitor card, 'cip' the generic device
  /// card. Mutable: identification can be wrong, the user re-cards it.
  String kind;

  /// Forced drive family key ('pf52x', 'pf75x', ...) when the user
  /// picked one explicitly; null = detect from the product name.
  String? driveFamily;

  /// ListIdentity extras remembered from the scan that found it.
  String? productName;
  String? category;
  String? serial;
  String? revision;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'host': host,
    // Additive: defaults are omitted.
    if (kind != 'cip') 'kind': kind,
    if (driveFamily != null) 'driveFamily': driveFamily,
    if (productName != null) 'productName': productName,
    if (category != null) 'category': category,
    if (serial != null) 'serial': serial,
    if (revision != null) 'revision': revision,
  };

  static EquipmentDevice fromJson(Map<String, Object?> json) => EquipmentDevice(
    id: (json['id'] as String?) ?? '',
    name: (json['name'] as String?) ?? '',
    host: (json['host'] as String?) ?? '',
    kind: (json['kind'] as String?) ?? 'cip',
    driveFamily: json['driveFamily'] as String?,
    productName: json['productName'] as String?,
    category: json['category'] as String?,
    serial: json['serial'] as String?,
    revision: json['revision'] as String?,
  );
}

/// A machine: PLCs plus a shared dashboard and operator panel, and any
/// attached read-only devices (drives, overload relays, adapters).
class EquipmentProfile {
  EquipmentProfile({
    required this.id,
    required this.name,
    required List<PlcConnection> plcs,
    this.isDemo = false,
    List<EquipmentDevice>? devices,
    List<DashboardWidgetConfig>? widgets,
    List<DashboardWidgetConfig>? panel,
    List<String>? dashboardPages,
    List<String>? panelPages,
  }) : plcs = List.of(plcs),
       devices = devices ?? [],
       widgets = widgets ?? [],
       panel = panel ?? [],
       dashboardPages = dashboardPages ?? [],
       panelPages = panelPages ?? [];

  final String id;
  String name;
  final bool isDemo;
  final List<PlcConnection> plcs;

  /// Attached non-PLC devices. Additive JSON — old apps ignore them.
  final List<EquipmentDevice> devices;

  /// Dashboard layout — shared across every PLC of the equipment.
  List<DashboardWidgetConfig> widgets;

  /// Operator panel layout — large controls, shared the same way.
  List<DashboardWidgetConfig> panel;

  /// Named pages of each grid ("Filler", "Capper", …). Empty or a
  /// single entry = one page, chips hidden. Additive JSON: profiles
  /// from before pages have no keys, old apps ignore them and show
  /// every widget in one flat grid.
  List<String> dashboardPages;
  List<String> panelPages;

  /// The layout and page names of one grid, selected by surface.
  List<DashboardWidgetConfig> layoutOf({required bool panel}) =>
      panel ? this.panel : widgets;
  List<String> pageNamesOf({required bool panel}) =>
      panel ? panelPages : dashboardPages;
  int pageCountOf({required bool panel}) {
    final names = pageNamesOf(panel: panel).length;
    return names > 1 ? names : 1;
  }

  /// A widget's page clamped into the surface's real page range — an
  /// imported profile can carry indexes past the page list.
  int pageOf(DashboardWidgetConfig config, {required bool panel}) {
    final count = pageCountOf(panel: panel);
    return config.page < count ? (config.page < 0 ? 0 : config.page) : 0;
  }

  /// Widgets living on one page of a surface, layout order.
  List<DashboardWidgetConfig> widgetsOnPage(int page, {required bool panel}) =>
      [
        for (final config in layoutOf(panel: panel))
          if (pageOf(config, panel: panel) == page) config,
      ];

  /// Resolves a widget's PLC, tolerating the legacy empty id.
  ///
  /// Every profile the app builds has unique PLC ids. A profile that
  /// arrives with one id on two PLCs (a damaged or hand-edited file) is
  /// loaded as it is — nothing is renamed or dropped — and the first PLC
  /// with the id owns it: widgets bound to the id resolve to that one,
  /// and only that one is connected (see [ownsId]). The later PLC stays
  /// listed, so the user can remove it and add it again under a fresh id.
  PlcConnection? plcFor(DashboardWidgetConfig config) {
    if (plcs.isEmpty) return null;
    if (config.plcId.isEmpty) return plcs.first;
    for (final plc in plcs) {
      if (plc.id == config.plcId) return plc;
    }
    return null;
  }

  /// False for a PLC that repeats the id of an earlier one: lookups by
  /// that id never reach it, so it gets no connection and owns no
  /// widgets, tag cache or history (see [plcFor]).
  bool ownsId(PlcConnection plc) {
    for (final other in plcs) {
      if (other.id == plc.id) return identical(other, plc);
    }
    return false;
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'isDemo': isDemo,
    'plcs': plcs.map((p) => p.toJson()).toList(),
    'widgets': widgets.map((w) => w.toJson()).toList(),
    'panel': panel.map((w) => w.toJson()).toList(),
    // Additive: only written once a surface actually has pages.
    if (dashboardPages.isNotEmpty) 'dashboardPages': dashboardPages,
    if (panelPages.isNotEmpty) 'panelPages': panelPages,
    if (devices.isNotEmpty) 'devices': devices.map((d) => d.toJson()).toList(),
  };

  /// Reads both formats: version 2 (with a `plcs` list — possibly empty
  /// for device-only equipment) and version 1 (a single controller with
  /// `host`/`slot` at the top level).
  static EquipmentProfile fromJson(Map<String, Object?> json) {
    final rawPlcs = json['plcs'];
    final List<PlcConnection> plcs;
    if (rawPlcs is List) {
      plcs = [
        for (final p in rawPlcs)
          PlcConnection.fromJson((p as Map).cast<String, Object?>()),
      ];
    } else {
      // Version 1: the profile itself was the controller.
      plcs = [
        PlcConnection(
          id: 'plc1',
          name: json['name'] as String,
          host: (json['host'] as String?) ?? '',
          slot: (json['slot'] as num?)?.toInt() ?? 0,
        ),
      ];
    }
    final firstId = plcs.isEmpty ? '' : plcs.first.id;
    List<DashboardWidgetConfig> readWidgets(String key) => [
      for (final w in (json[key] as List? ?? const []))
        _normalize(
          DashboardWidgetConfig.fromJson((w as Map).cast<String, Object?>()),
          firstId,
        ),
    ];
    List<String> readPages(String key) => [
      for (final name in (json[key] as List? ?? const []))
        if (name is String) name,
    ];
    return EquipmentProfile(
      id: json['id'] as String,
      name: json['name'] as String,
      isDemo: (json['isDemo'] as bool?) ?? false,
      plcs: plcs,
      devices: [
        for (final d in (json['devices'] as List? ?? const []))
          if (d is Map) EquipmentDevice.fromJson(d.cast<String, Object?>()),
      ],
      widgets: readWidgets('widgets'),
      panel: readWidgets('panel'),
      dashboardPages: readPages('dashboardPages'),
      panelPages: readPages('panelPages'),
    );
  }

  static DashboardWidgetConfig _normalize(
    DashboardWidgetConfig config,
    String firstPlcId,
  ) => config.plcId.isEmpty ? config.withPlcId(firstPlcId) : config;
}
