import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One device the scan has seen, remembered across app runs so the next
/// morning starts from "tap the drive" instead of "scan again".
class SeenDevice {
  const SeenDevice({
    required this.address,
    required this.title,
    required this.lastSeen,
    this.productName,
    this.category,
    this.serial,
    this.revision,
    this.protocolId,
    this.port = 0,
    this.driveMonitor = false,
    this.deviceView = false,
    this.memberKind,
    this.lastFaultLabel,
  });

  final String address;
  final String title;
  final DateTime lastSeen;
  final String? productName;
  final String? category;
  final String? serial;
  final String? revision;

  /// Add-form prefill ('eip', 'ab_slc', …); null when nothing addable.
  final String? protocolId;
  final int port;

  final bool driveMonitor;
  final bool deviceView;

  /// How this device joins equipment: 'drive' / 'cip' for non-PLC gear,
  /// null when it should be added as a PLC connection.
  final String? memberKind;

  /// Fault text remembered from the last drive-monitor session; a red
  /// badge on the card until the fault is seen cleared.
  final String? lastFaultLabel;

  /// Serial when known (stable across DHCP), else the address.
  String get key => serial ?? address;

  SeenDevice copyWith({
    DateTime? lastSeen,
    String? lastFaultLabel,
    bool clearFault = false,
  }) => SeenDevice(
    address: address,
    title: title,
    lastSeen: lastSeen ?? this.lastSeen,
    productName: productName,
    category: category,
    serial: serial,
    revision: revision,
    protocolId: protocolId,
    port: port,
    driveMonitor: driveMonitor,
    deviceView: deviceView,
    memberKind: memberKind,
    lastFaultLabel: clearFault ? null : (lastFaultLabel ?? this.lastFaultLabel),
  );

  Map<String, Object?> toJson() => {
    'a': address,
    't': title,
    'ls': lastSeen.millisecondsSinceEpoch,
    if (productName != null) 'pn': productName,
    if (category != null) 'c': category,
    if (serial != null) 'sn': serial,
    if (revision != null) 'rev': revision,
    if (protocolId != null) 'p': protocolId,
    if (port != 0) 'port': port,
    if (driveMonitor) 'dm': true,
    if (deviceView) 'dv': true,
    if (memberKind != null) 'mk': memberKind,
    if (lastFaultLabel != null) 'f': lastFaultLabel,
  };

  static SeenDevice? fromJson(Map<String, Object?> json) {
    final address = json['a'] as String?;
    final title = json['t'] as String?;
    if (address == null || title == null) return null;
    return SeenDevice(
      address: address,
      title: title,
      lastSeen: DateTime.fromMillisecondsSinceEpoch(
        (json['ls'] as num?)?.toInt() ?? 0,
      ),
      productName: json['pn'] as String?,
      category: json['c'] as String?,
      serial: json['sn'] as String?,
      revision: json['rev'] as String?,
      protocolId: json['p'] as String?,
      port: (json['port'] as num?)?.toInt() ?? 0,
      driveMonitor: json['dm'] as bool? ?? false,
      deviceView: json['dv'] as bool? ?? false,
      memberKind: json['mk'] as String?,
      lastFaultLabel: json['f'] as String?,
    );
  }
}

/// Persisted "seen on network" list: merged on every scan completion,
/// capped and recency-sorted. A singleton like DiagLog — the scan
/// stream, the drive screen and the connect screen all touch it.
class SeenDeviceStore extends ChangeNotifier {
  SeenDeviceStore._();

  static final SeenDeviceStore instance = SeenDeviceStore._();

  static const String _key = 'lk.seen.devices.v1';
  static const int capacity = 20;

  final SharedPreferencesAsync _preferences = SharedPreferencesAsync();

  List<SeenDevice> _devices = const [];
  bool _loaded = false;

  List<SeenDevice> get devices => _devices;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final raw = await _preferences.getString(_key);
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      _devices = [
        for (final item in decoded)
          if (item is Map) ?SeenDevice.fromJson(item.cast<String, Object?>()),
      ];
      notifyListeners();
    } on FormatException {
      // A corrupt blob starts the list over; nothing critical lives here.
    }
  }

  Future<void> _save() async {
    await _preferences.setString(
      _key,
      jsonEncode([for (final device in _devices) device.toJson()]),
    );
    notifyListeners();
  }

  /// Merges one sighting: replaces by key, keeps a remembered fault
  /// unless the new sighting knows better, trims to [capacity].
  Future<void> note(SeenDevice device) async {
    await load();
    final existing = _devices.where((d) => d.key == device.key).toList();
    final carriedFault =
        device.lastFaultLabel ??
        (existing.isEmpty ? null : existing.first.lastFaultLabel);
    final merged = [
      SeenDevice(
        address: device.address,
        title: device.title,
        lastSeen: device.lastSeen,
        productName: device.productName,
        category: device.category,
        serial: device.serial,
        revision: device.revision,
        protocolId: device.protocolId,
        port: device.port,
        driveMonitor: device.driveMonitor,
        deviceView: device.deviceView,
        memberKind: device.memberKind,
        lastFaultLabel: carriedFault,
      ),
      for (final d in _devices)
        if (d.key != device.key) d,
    ];
    merged.sort((a, b) => b.lastSeen.compareTo(a.lastSeen));
    _devices = merged.take(capacity).toList();
    await _save();
  }

  /// Drive-monitor fault transitions: label on trip, cleared on 0.
  Future<void> noteDriveFault(String address, String? faultLabel) async {
    await load();
    var changed = false;
    _devices = [
      for (final device in _devices)
        if (device.address == address)
          () {
            changed = true;
            return device.copyWith(
              lastSeen: DateTime.now(),
              lastFaultLabel: faultLabel,
              clearFault: faultLabel == null,
            );
          }()
        else
          device,
    ];
    if (changed) await _save();
  }

  Future<void> remove(String key) async {
    await load();
    _devices = [
      for (final d in _devices)
        if (d.key != key) d,
    ];
    await _save();
  }

  /// A new scan starts a new list — the network may be a different one.
  Future<void> clear() async {
    _loaded = true;
    _devices = const [];
    await _save();
  }
}
