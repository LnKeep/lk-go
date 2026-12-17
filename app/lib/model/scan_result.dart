/// Web-safe scan result the UI renders. The io driver factory converts
/// net_scan's socket-backed types into these plain models (like
/// `ScanReport` already does for EtherNet/IP discovery), so the scan
/// sheet compiles on web without dart:io.
library;

/// How sure the scan is about a protocol on a device.
enum ScanConfidence { confirmed, accessClosed, portOpen }

/// One protocol seen on one device.
class ScanFinding {
  const ScanFinding({
    required this.protocolId,
    required this.protocolLabel,
    required this.port,
    required this.confidence,
    required this.supported,
    this.name,
    this.detail,
  });

  /// Stable id used to prefill the add form ('eip' | 'modbus' | 's7');
  /// empty for protocols without an app driver.
  final String protocolId;
  final String protocolLabel;
  final int port;
  final ScanConfidence confidence;

  /// The app has a driver for it.
  final bool supported;

  final String? name;
  final String? detail;
}

/// Everything one IP answered.
class ScanDevice {
  const ScanDevice({
    required this.address,
    required this.title,
    required this.findings,
    this.recommended,
    this.category,
    this.driveMonitor = false,
    this.deviceView = false,
    this.productName,
    this.serial,
    this.revision,
    this.deviceType,
  });

  final String address;
  final String title;
  final List<ScanFinding> findings;

  /// The protocol the add form should preselect.
  final ScanFinding? recommended;

  /// Human device category from identification ("PLC", "HMI panel",
  /// "AC drive"); null when the scan could not tell.
  final String? category;

  /// True when the drive monitor screen supports this device.
  final bool driveMonitor;

  /// True when the generic CIP device card can show this device
  /// (EtherNet/IP identified, but no add route and no drive monitor).
  final bool deviceView;

  /// EtherNet/IP identity extras, for the device card and the
  /// seen-devices store.
  final String? productName;
  final String? serial;
  final String? revision;
  final int? deviceType;
}

/// What the whole sweep found.
class MultiScanResult {
  const MultiScanResult({
    required this.devices,
    required this.localAddresses,
    this.sweptWider = false,
  });

  final List<ScanDevice> devices;
  final List<String> localAddresses;

  /// Nothing answered in the nearest addresses, so the scan also swept
  /// the wider /22 range around the phone.
  final bool sweptWider;
}

/// One live update while the scan runs — exactly one field is set.
/// [phase] is a user-presentable description of the current stage,
/// [device] a found/updated card (replace by address), [done] the final
/// report.
class MultiScanUpdate {
  const MultiScanUpdate({this.phase, this.device, this.done});
  final String? phase;
  final ScanDevice? device;
  final MultiScanResult? done;
}
