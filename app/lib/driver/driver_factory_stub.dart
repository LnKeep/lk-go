import 'package:eip_client/core.dart';

import '../model/models.dart';
import '../model/scan_result.dart';
import 'sim_devices.dart';

/// Web build: real PLC transports need dart:io sockets, so EtherNet/IP
/// connections run against the demo simulator instead — the whole
/// scan → add → browse → control flow stays walkable in a browser.
/// The simulator starts idle so pressing Start shows a real transition.
PlcDriver createPlcDriver(PlcConnection plc) {
  switch (plc.protocol) {
    case 'modbus':
    case 's7':
    case 'ab_slc':
    case 'ab_plc5':
    case 'lkon':
      throw UnsupportedError(
        'Real PLC connections are not available in the web demo. '
        'Install the mobile app to connect to a controller.',
      );
    default:
      return SimulatorDriver(idle: true);
  }
}

void applyWordSwap(PlcDriver driver, bool swapWords) {}

typedef ScanReport = ({
  List<({String address, String name})> devices,
  List<String> localAddresses,
});

Future<ScanReport> scanForPlcs() async => (
  devices: const <({String address, String name})>[],
  localAddresses: const <String>[],
);

const ScanFinding _webDemoEip = ScanFinding(
  protocolId: 'eip',
  protocolLabel: 'EtherNet/IP',
  port: 44818,
  confidence: ScanConfidence.confirmed,
  supported: true,
  name: 'CompactLogix 5370',
  detail: '1769-L33ER, slot 0',
);

/// Web build: no sockets, so the scan answers with the demo controller
/// (after a scan-like pause) instead of finding nothing.
Future<MultiScanResult> scanForPlcsMulti() async {
  await Future<void>.delayed(const Duration(seconds: 2));
  return const MultiScanResult(
    devices: [
      ScanDevice(
        address: '192.168.1.10',
        title: 'CompactLogix 5370',
        recommended: _webDemoEip,
        findings: [_webDemoEip],
        category: 'PLC',
      ),
    ],
    localAddresses: ['192.168.1.22'],
  );
}

/// Web build: the same canned answer, streamed like the real sweep.
Stream<MultiScanUpdate> scanForPlcsMultiLive() async* {
  yield const MultiScanUpdate(
    phase: 'Asking EtherNet/IP devices to announce themselves…',
  );
  await Future<void>.delayed(const Duration(seconds: 1));
  final result = await scanForPlcsMulti();
  yield MultiScanUpdate(device: result.devices.single);
  yield const MultiScanUpdate(
    phase:
        'Checking 253 nearby addresses (192.168.1.x) for '
        'PLCs, drives and other machine devices…',
  );
  await Future<void>.delayed(const Duration(seconds: 1));
  yield MultiScanUpdate(done: result);
}

Future<List<String>> localIpv4Addresses() async => const [];

const bool supportsRealPlc = false;

/// Web build: real drives need sockets, but the demo's simulated
/// drives ('sim:' hosts) work everywhere.
DriveMonitor createDriveMonitor(
  String host,
  String productName, {
  String? profileKey,
}) {
  if (isSimDeviceHost(host)) {
    return SimDriveMonitor(
      host,
      profile:
          DriveProfile.byKey(profileKey) ??
          DriveProfile.forProduct(productName) ??
          const PowerFlex520Profile(),
    );
  }
  throw UnsupportedError('Drive monitoring is not available in the web demo.');
}

const bool supportsDriveMonitor = false;

/// Web build: real device cards need sockets; the demo's simulated
/// device works everywhere.
CipDeviceMonitor createCipDevice(String host) => isSimDeviceHost(host)
    ? SimCipDeviceMonitor(host)
    : throw UnsupportedError(
        'Device monitoring is not available in the web demo.',
      );

const bool supportsDeviceView = false;
