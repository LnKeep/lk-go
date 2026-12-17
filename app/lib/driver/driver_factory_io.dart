import 'dart:io';

import 'package:eip_client/eip_client.dart';
import 'package:modbus_client/modbus_client.dart';
import 'package:net_scan/net_scan.dart';
import 'package:s7_client/s7_client.dart';

import '../model/models.dart';
import '../model/scan_result.dart';
import 'gateway_driver.dart';
import 'sim_devices.dart';

/// Builds the driver a connection's protocol calls for.
PlcDriver createPlcDriver(PlcConnection plc) {
  switch (plc.protocol) {
    case 'modbus':
      return ModbusDriver(
        plc.host,
        port: plc.port > 0 ? plc.port : 502,
        unitId: plc.unitId,
        swapWords: plc.swapWords,
      );
    case 's7':
      return S7Driver(
        plc.host,
        port: plc.port > 0 ? plc.port : 102,
        rack: plc.rack,
        slot: plc.slot,
      );
    case 'ab_slc':
      return AbLegacyDriver(
        plc.host,
        family: AbLegacyFamily.slc,
        tcpPort: plc.port > 0 ? plc.port : 44818,
      );
    case 'ab_plc5':
      return AbLegacyDriver(
        plc.host,
        family: AbLegacyFamily.plc5,
        tcpPort: plc.port > 0 ? plc.port : 44818,
      );
    case 'lkon':
      return GatewayDriver(
        plc.host,
        port: plc.lkOnPort,
        gatewayKey: plc.gatewayKey,
      );
    default:
      return LogixDriver(plc.host, slot: plc.slot);
  }
}

/// Applies a word-order change to a live driver (Modbus only) so the
/// address screen's preview flips without reconnecting.
void applyWordSwap(PlcDriver driver, bool swapWords) {
  if (driver is ModbusDriver) driver.swapWords = swapWords;
}

/// Scan outcome, reduced to a platform-neutral record so the web stub
/// does not need the dart:io types.
typedef ScanReport = ({
  List<({String address, String name})> devices,
  List<String> localAddresses,
});

/// UDP broadcast + unicast sweep + TCP fallback scan of the local subnet.
Future<ScanReport> scanForPlcs() async {
  final report = await discoverDevicesDetailed();
  return (
    devices: [
      for (final device in report.devices)
        (address: device.address, name: device.productName),
    ],
    localAddresses: report.localAddresses,
  );
}

/// Multi-protocol scan: EtherNet/IP + Modbus + S7 + open-port
/// fingerprints across every local /24 (widening to /22 when nothing
/// answers), converted to the web-safe [MultiScanResult] the UI renders.
Future<MultiScanResult> scanForPlcsMulti() async {
  final report = await scanNetworkMulti();
  return MultiScanResult(
    devices: [for (final device in report.devices) _scanDevice(device)],
    localAddresses: report.localAddresses,
    sweptWider: report.sweptWider,
  );
}

/// Streaming variant: stage descriptions and per-device hits as the
/// sweep runs, then the final report. Cancelling the subscription
/// aborts the scan.
Stream<MultiScanUpdate> scanForPlcsMultiLive() async* {
  await for (final event in scanNetworkMultiLive()) {
    yield switch (event) {
      ScanPhase(:final description) => MultiScanUpdate(phase: description),
      ScanHit(:final device) => MultiScanUpdate(device: _scanDevice(device)),
      ScanDone(:final report) => MultiScanUpdate(
        done: MultiScanResult(
          devices: [for (final device in report.devices) _scanDevice(device)],
          localAddresses: report.localAddresses,
          sweptWider: report.sweptWider,
        ),
      ),
    };
  }
}

ScanDevice _scanDevice(ScannedDevice device) {
  final productName = device.productName;
  final driveMonitor =
      device.isDrive &&
      productName != null &&
      DriveProfile.forProduct(productName) != null;
  final eipConfirmed = device.findings.any(
    (f) =>
        f.protocol == ScanProtocol.eip && f.status == ProtocolStatus.confirmed,
  );
  return ScanDevice(
    address: device.address,
    title: device.title,
    recommended: _finding(device.recommended),
    findings: [for (final finding in device.findings) _finding(finding)!],
    category: device.category,
    driveMonitor: driveMonitor,
    // Anything EtherNet/IP identified can at least show its identity
    // card — drives without a monitor profile (Kinetix), overload
    // relays, I/O adapters, HMIs.
    deviceView: eipConfirmed && !driveMonitor,
    productName: productName,
    serial: device.serial,
    revision: device.revision,
    deviceType: device.deviceType,
  );
}

ScanFinding? _finding(ProtocolFinding? finding) {
  if (finding == null) return null;
  return ScanFinding(
    // A driver hint reroutes the add form: legacy AB gear answers
    // EtherNet/IP identity but reads data over PCCC.
    protocolId:
        finding.driverHint ??
        switch (finding.protocol) {
          ScanProtocol.eip => 'eip',
          ScanProtocol.modbus => 'modbus',
          ScanProtocol.s7 => 's7',
          _ => '',
        },
    protocolLabel: finding.protocol.label,
    port: finding.port,
    confidence: switch (finding.status) {
      ProtocolStatus.confirmed => ScanConfidence.confirmed,
      ProtocolStatus.accessClosed => ScanConfidence.accessClosed,
      ProtocolStatus.portOpen => ScanConfidence.portOpen,
    },
    supported: finding.protocol.supported,
    name: finding.name,
    detail: finding.detail,
  );
}

/// IPv4 addresses of this device's network interfaces, loopback excluded.
/// Used to warn when a typed PLC address is outside every local subnet.
Future<List<String>> localIpv4Addresses() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    );
    return [
      for (final interface in interfaces)
        for (final address in interface.addresses)
          if (!address.isLoopback) address.address,
    ];
  } on SocketException {
    return const [];
  }
}

const bool supportsRealPlc = true;

/// The drive monitor's polling client — EtherNet/IP endpoint device,
/// profile picked by the scan's product name, unless the user forced a
/// family onto a misidentified device ([profileKey]). Demo devices
/// ('sim:' hosts) get the simulator behind the same profile.
DriveMonitor createDriveMonitor(
  String host,
  String productName, {
  String? profileKey,
}) {
  final profile =
      DriveProfile.byKey(profileKey) ??
      DriveProfile.forProduct(productName) ??
      const PowerFlex520Profile();
  if (isSimDeviceHost(host)) return SimDriveMonitor(host, profile: profile);
  return PowerFlexClient(host, profile: profile);
}

const bool supportsDriveMonitor = true;

/// The generic EtherNet/IP device card's read-only client.
CipDeviceMonitor createCipDevice(String host) =>
    isSimDeviceHost(host) ? SimCipDeviceMonitor(host) : CipDeviceClient(host);

const bool supportsDeviceView = true;
