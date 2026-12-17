/// Drive families the monitor card understands — pure data layer
/// (parameter maps, access paths, scaling, fault decode), safe for the
/// web build. The socket client lives in powerflex.dart.
///
/// Parameter maps and scales are ported from the LineKeeper gateway's
/// ab_drive.py, which sourced them from the family programming manuals:
/// 520-series display units proven in the field by this app; PF4-class
/// 0.1 Hz / 0.01 A pending hardware verification; 750-series host
/// parameters are native REALs and the pollable fault register is P951
/// Last Fault Code (the 750 has no "Fault 1..10 Code" host params).
library;

import 'dart:typed_data';

import '../fault_codes.dart';

/// A polling client for one drive; PowerFlexClient is the EtherNet/IP
/// implementation (io only).
abstract class DriveMonitor {
  DriveProfile get profile;
  bool get isConnected;
  Future<void> connect();
  Future<void> close();
  Future<DriveReading> read();
}

/// One way to read parameters: Get Attribute Single on [classCode],
/// instance = parameter number, attribute [attribute].
class DriveParamAccess {
  const DriveParamAccess(this.classCode, this.attribute);

  final int classCode;
  final int attribute;
}

/// One status pill on the monitor card.
class DriveChip {
  const DriveChip(this.label, {required this.active});

  final String label;
  final bool active;
}

/// One label/value row on the monitor card, pre-formatted by the profile.
class DriveRow {
  const DriveRow(this.label, this.value, {this.unit});

  final String label;
  final String value;
  final String? unit;
}

/// Read-only monitor profiles for AC drives over EtherNet/IP. Parameter
/// values are read with Get Attribute Single straight at the drive's
/// message router (drives are endpoint devices; no chassis routing).
/// The app never writes to a drive by design.
abstract class DriveProfile {
  const DriveProfile();

  /// Display name of the family ("PowerFlex 520-series").
  String get family;

  /// Stable family key ('pf52x', 'pf75x', 'pf7', 'pf4') — persisted when
  /// the user forces a card onto a misidentified device.
  String get key;

  /// Fault-catalog family key (fault_codes.dart), null when uncatalogued.
  String? get faultFamily;

  /// True while the family has not been verified against real hardware.
  bool get experimental => false;

  /// One-line honest caveat rendered under the monitor card.
  String get footnote;

  /// Whether this profile drives the given ListIdentity product name.
  bool matches(String productName);

  /// Parameter numbers the monitor polls, in read order.
  List<int> get parameters;

  /// Ordered access strategies; the client latches the first that works.
  List<DriveParamAccess> get access;

  /// Builds a reading from raw Get-Attribute-Single reply bytes.
  DriveReading decode(Map<int, Uint8List> raw);

  /// Registered families, in match order — 750-series must precede the
  /// 70/700 pattern or a PowerFlex 755 would land on the wrong profile.
  static const List<DriveProfile> all = [
    PowerFlex520Profile(),
    PowerFlex750Profile(),
    PowerFlex7Profile(),
    PowerFlex4Profile(),
  ];

  /// The profile with the given [key], or null.
  static DriveProfile? byKey(String? key) {
    if (key == null) return null;
    for (final profile in all) {
      if (profile.key == key) return profile;
    }
    return null;
  }

  /// The profile for a product name, or null when no family matches.
  static DriveProfile? forProduct(String productName) {
    for (final profile in all) {
      if (profile.matches(productName)) return profile;
    }
    return null;
  }
}

/// One snapshot of the drive's display parameters, shaped for the card.
class DriveReading {
  const DriveReading({
    required this.heroValue,
    required this.heroCaption,
    this.chips = const [],
    this.rows = const [],
    this.statusWord = 0,
    required this.faultCode,
    this.faultText,
    this.faultCause,
    this.faultAction,
    this.faultIsCurrent = true,
  });

  /// Big number at the top ("42.75") and its caption ("Output Hz").
  final String heroValue;
  final String heroCaption;

  final List<DriveChip> chips;
  final List<DriveRow> rows;

  /// Raw status word, 0 when the family exposes none.
  final int statusWord;

  /// Fault code, 0 when none. [faultIsCurrent] false means the code is a
  /// memory (750-series P951 Last Fault) — informational, not an alarm.
  final int faultCode;
  final String? faultText;
  final String? faultCause;
  final String? faultAction;
  final bool faultIsCurrent;

  bool get faulted => faultIsCurrent && faultCode != 0;
}

/// Little-endian parameter decode shared by the profiles: reply length
/// picks the width (4 -> 2 -> 1 bytes); REALs only when 4 bytes arrive.
int decodeDriveInt(Uint8List data, {bool signed = false}) {
  if (data.isEmpty) return 0;
  final bd = ByteData.sublistView(data);
  if (data.length >= 4) {
    return signed
        ? bd.getInt32(0, Endian.little)
        : bd.getUint32(0, Endian.little);
  }
  if (data.length >= 2) {
    return signed
        ? bd.getInt16(0, Endian.little)
        : bd.getUint16(0, Endian.little);
  }
  return data[0];
}

double decodeDriveReal(Uint8List data) {
  if (data.length >= 4) {
    return ByteData.sublistView(data).getFloat32(0, Endian.little);
  }
  return decodeDriveInt(data).toDouble();
}

({int code, String? text, String? cause, String? action}) _decodeFault(
    String? family, int code) {
  if (code == 0 || family == null) {
    return (code: code, text: null, cause: null, action: null);
  }
  final info = faultLookup(family, code);
  if (info == null) {
    return (code: code, text: 'Fault $code', cause: null, action: null);
  }
  return (
    code: code,
    text: '${info.label} ${info.text}',
    cause: info.cause,
    action: info.action,
  );
}

/// PowerFlex 523/525 — the basic display group b001..b007. Values live
/// in the DSI parameter object (class 0x93, attribute 9, UINT16); the
/// CIP Parameter Object (0x0F, attribute 1) is the fallback path.
class PowerFlex520Profile extends DriveProfile {
  const PowerFlex520Profile();

  @override
  String get key => 'pf52x';

  @override
  String get family => 'PowerFlex 520-series';

  @override
  String? get faultFamily => 'pf52x';

  @override
  String get footnote =>
      'Values come from the basic display group (b001–b007), read-only. '
      'The app never writes to a drive.';

  @override
  bool matches(String productName) =>
      RegExp(r'PowerFlex 52[0-9]?', caseSensitive: false).hasMatch(productName);

  /// b001 output Hz, b002 commanded Hz, b003 output A, b004 output V,
  /// b005 DC bus V, b006 status, b007 fault 1 code.
  @override
  List<int> get parameters => const [1, 2, 3, 4, 5, 6, 7];

  @override
  List<DriveParamAccess> get access =>
      const [DriveParamAccess(0x93, 9), DriveParamAccess(0x0F, 1)];

  @override
  DriveReading decode(Map<int, Uint8List> raw) {
    int value(int number) => decodeDriveInt(raw[number] ?? Uint8List(0));
    // Display units: xx.xx Hz and x.xx A (value is the display x100).
    final status = value(6);
    final fault = _decodeFault(faultFamily, value(7));
    return DriveReading(
      heroValue: (value(1) / 100).toStringAsFixed(2),
      heroCaption: 'Output Hz',
      chips: [
        DriveChip('Ready', active: status & 0x01 != 0),
        DriveChip('Running', active: status & 0x02 != 0),
        DriveChip('Forward', active: status & 0x08 != 0),
        if (status & 0x10 != 0) const DriveChip('Accelerating', active: true),
        if (status & 0x20 != 0) const DriveChip('Decelerating', active: true),
      ],
      rows: [
        DriveRow('Commanded frequency', (value(2) / 100).toStringAsFixed(2),
            unit: 'Hz'),
        DriveRow('Output current', (value(3) / 100).toStringAsFixed(2),
            unit: 'A'),
        DriveRow('Output voltage', '${value(4)}', unit: 'V'),
        DriveRow('DC bus voltage', '${value(5)}', unit: 'V'),
      ],
      statusWord: status,
      faultCode: fault.code,
      faultText: fault.text,
      faultCause: fault.cause,
      faultAction: fault.action,
    );
  }
}

/// PowerFlex 753/755 — host parameters P1/P7/P8/P11 (native REALs) plus
/// P951 Last Fault Code (750-PM001; the family has no Fault 1..10 host
/// params, so the card shows the last fault as information, not alarm).
class PowerFlex750Profile extends DriveProfile {
  const PowerFlex750Profile();

  @override
  String get key => 'pf75x';

  @override
  String get family => 'PowerFlex 750-series';

  @override
  String? get faultFamily => 'pf75x';

  @override
  bool get experimental => true;

  @override
  String get footnote =>
      'Host parameters P1/P7/P8/P11 and P951 Last Fault Code. P951 '
      'remembers the most recent fault — the drive may be running fine '
      'now. Access path not yet verified on real hardware.';

  @override
  bool matches(String productName) =>
      RegExp(r'PowerFlex 75[0-9]?', caseSensitive: false).hasMatch(productName);

  @override
  List<int> get parameters => const [1, 7, 8, 11, 951];

  @override
  List<DriveParamAccess> get access => const [DriveParamAccess(0x93, 9)];

  @override
  DriveReading decode(Map<int, Uint8List> raw) {
    double real(int number) => decodeDriveReal(raw[number] ?? Uint8List(0));
    final fault = _decodeFault(
        faultFamily, decodeDriveInt(raw[951] ?? Uint8List(0), signed: true));
    return DriveReading(
      heroValue: real(1).toStringAsFixed(2),
      heroCaption: 'Output Hz',
      rows: [
        DriveRow('Output current', real(7).toStringAsFixed(2), unit: 'A'),
        DriveRow('Output voltage', real(8).toStringAsFixed(1), unit: 'V'),
        DriveRow('DC bus voltage', real(11).toStringAsFixed(1), unit: 'V'),
      ],
      faultCode: fault.code,
      faultText: fault.text,
      faultCause: fault.cause,
      faultAction: fault.action,
      faultIsCurrent: false,
    );
  }
}

/// PowerFlex 70/700 — display parameters over the DSI object, raw units
/// (family not field-verified; no fault catalog mapping yet).
class PowerFlex7Profile extends DriveProfile {
  const PowerFlex7Profile();

  @override
  String get key => 'pf7';

  @override
  String get family => 'PowerFlex 70/700';

  @override
  String? get faultFamily => null;

  @override
  bool get experimental => true;

  @override
  String get footnote =>
      'Raw display parameters P1/P3/P6/P12 in the drive\'s own units — '
      'this family is not field-verified yet; compare against the drive '
      'display.';

  @override
  bool matches(String productName) =>
      RegExp(r'PowerFlex 7[05]0?\b', caseSensitive: false)
          .hasMatch(productName);

  @override
  List<int> get parameters => const [1, 3, 6, 12];

  @override
  List<DriveParamAccess> get access => const [DriveParamAccess(0x93, 9)];

  @override
  DriveReading decode(Map<int, Uint8List> raw) {
    int value(int number) =>
        decodeDriveInt(raw[number] ?? Uint8List(0), signed: true);
    return DriveReading(
      heroValue: '${value(1)}',
      heroCaption: 'Output frequency (raw)',
      rows: [
        DriveRow('Output current (raw)', '${value(3)}'),
        DriveRow('Output voltage (raw)', '${value(6)}'),
        DriveRow('DC bus voltage (raw)', '${value(12)}'),
      ],
      faultCode: 0,
      faultIsCurrent: false,
    );
  }
}

/// PowerFlex 4-class (4/4M/40/40P/400) — display group d001..d009 via
/// the CIP Parameter Object. Scaling per 22x-UM001: 0.1 Hz and 0.01 A —
/// verify against the drive's own display on first hardware contact.
class PowerFlex4Profile extends DriveProfile {
  const PowerFlex4Profile();

  @override
  String get key => 'pf4';

  @override
  String get family => 'PowerFlex 4-class';

  @override
  String? get faultFamily => 'pf4';

  @override
  bool get experimental => true;

  @override
  String get footnote =>
      'Display group d001–d009. Scaling assumes 0.1 Hz / 0.01 A display '
      'units — not field-verified yet; compare against the drive display.';

  @override
  bool matches(String productName) =>
      RegExp(r'PowerFlex 4', caseSensitive: false).hasMatch(productName);

  @override
  List<int> get parameters => const [1, 2, 3, 4, 5, 7];

  @override
  List<DriveParamAccess> get access => const [DriveParamAccess(0x0F, 1)];

  @override
  DriveReading decode(Map<int, Uint8List> raw) {
    int value(int number) => decodeDriveInt(raw[number] ?? Uint8List(0));
    final fault = _decodeFault(faultFamily, value(7));
    return DriveReading(
      heroValue: (value(1) / 10).toStringAsFixed(1),
      heroCaption: 'Output Hz',
      rows: [
        DriveRow('Commanded frequency', (value(2) / 10).toStringAsFixed(1),
            unit: 'Hz'),
        DriveRow('Output current', (value(3) / 100).toStringAsFixed(2),
            unit: 'A'),
        DriveRow('Output voltage', '${value(4)}', unit: 'V'),
        DriveRow('DC bus voltage', '${value(5)}', unit: 'V'),
      ],
      faultCode: fault.code,
      faultText: fault.text,
      faultCause: fault.cause,
      faultAction: fault.action,
    );
  }
}

/// 520-series fault text ("F059 Safety Open"), served from the shared
/// fault catalog; unknown codes render as the bare code. Kept for
/// callers of the 1.9.0 API.
String powerFlex520FaultText(int code) {
  final info = faultLookup('pf52x', code);
  if (info == null) return 'Fault F${code.toString().padLeft(3, '0')}';
  return '${info.label} ${info.text}';
}
