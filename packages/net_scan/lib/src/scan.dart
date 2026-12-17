/// Multi-protocol PLC scan: one sweep, every wire protocol the plant
/// floor speaks. Port fingerprinting (TCP 44818 / 502 / 102 / 4840 /
/// 5007, UDP 9600) plus real identification where a driver exists —
/// ListIdentity for EtherNet/IP, FC43/14 for Modbus, SZL for S7. A port
/// that is open but refuses the protocol is reported as "found, access
/// closed", never as a silent timeout.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:eip_client/eip_client.dart' as eip;
import 'package:modbus_client/modbus_client.dart';
import 'package:s7_client/s7_client.dart';

/// Protocols the scan can tell apart. The first three have drivers in
/// the app; the rest are labeled so the user knows what the device is.
enum ScanProtocol {
  eip('EtherNet/IP'),
  modbus('Modbus TCP'),
  s7('S7'),
  opcUa('OPC UA'),
  mc('MC protocol'),
  fins('Omron FINS');

  const ScanProtocol(this.label);
  final String label;

  /// The app has a driver for it (recommendation order: EIP first —
  /// it browses tag names; then S7; then Modbus).
  bool get supported =>
      this == ScanProtocol.eip ||
      this == ScanProtocol.s7 ||
      this == ScanProtocol.modbus;
}

/// How sure the scan is about one protocol on one device.
enum ProtocolStatus {
  /// The device answered the protocol itself.
  confirmed,

  /// The device answered the protocol but refuses data access
  /// (PUT/GET disabled and the like) — "PLC found, access closed".
  accessClosed,

  /// The TCP port accepts connections; the protocol was not verified.
  portOpen,
}

/// One protocol seen on one device.
class ProtocolFinding {
  const ProtocolFinding({
    required this.protocol,
    required this.port,
    required this.status,
    this.name,
    this.detail,
    this.identified = false,
    this.deviceType,
    this.driverHint,
    this.productName,
    this.serial,
    this.revision,
  });

  final ScanProtocol protocol;
  final int port;
  final ProtocolStatus status;

  /// Device name when identification worked ("1769-L24ER…", "S7-1500").
  final String? name;

  /// True when [name] came from the device itself (ListIdentity, SZL,
  /// FC43) rather than being a generic label.
  final bool identified;

  /// CIP device type code from ListIdentity (EtherNet/IP only) — what
  /// kind of gear this is: PLC, HMI, drive, adapter.
  final int? deviceType;

  /// App protocol id this device should be added with when it is not the
  /// finding's default driver — 'ab_slc' / 'ab_plc5' for legacy AB gear
  /// that answers EtherNet/IP identity but speaks PCCC for data.
  final String? driverHint;

  /// Raw ListIdentity catalog string, kept even when [name] carries the
  /// controller's project name instead.
  final String? productName;

  /// Serial number as 8 lowercase hex digits (EtherNet/IP only).
  final String? serial;

  /// "major.minor" firmware revision (EtherNet/IP only).
  final String? revision;

  /// Extra line ("rev 33.11", "6ES7 515… V2.9", the access-closed hint).
  final String? detail;

  @override
  String toString() =>
      '${protocol.label}:$port ${status.name}${name == null ? '' : ' $name'}';
}

/// Everything one IP answered.
class ScannedDevice {
  const ScannedDevice({required this.address, required this.findings});

  final String address;
  final List<ProtocolFinding> findings;

  /// Add-form preference within a status class: EIP browses tag names,
  /// S7 has absolute addressing, Modbus needs a hand-entered register
  /// map. Explicit ranks — enum order is not the preference order.
  static int _preference(ScanProtocol protocol) => switch (protocol) {
        ScanProtocol.eip => 0,
        ScanProtocol.s7 => 1,
        ScanProtocol.modbus => 2,
        ScanProtocol.opcUa => 3,
        ScanProtocol.mc => 4,
        ScanProtocol.fins => 5,
      };

  List<ProtocolFinding> get _ranked => List.of(findings)
    ..sort((a, b) {
      int statusRank(ProtocolStatus s) => switch (s) {
            ProtocolStatus.confirmed => 0,
            ProtocolStatus.accessClosed => 1,
            ProtocolStatus.portOpen => 2,
          };
      final byStatus = statusRank(a.status).compareTo(statusRank(b.status));
      if (byStatus != 0) return byStatus;
      final bySupport = (a.protocol.supported ? 0 : 1).compareTo(
        b.protocol.supported ? 0 : 1,
      );
      if (bySupport != 0) return bySupport;
      return _preference(a.protocol).compareTo(_preference(b.protocol));
    });

  /// The protocol the add-form should preselect: confirmed beats
  /// access-closed beats port-open; supported protocols beat labels;
  /// EIP > S7 > Modbus within a class.
  ProtocolFinding? get recommended {
    final ranked = _ranked;
    return ranked.isEmpty ? null : ranked.first;
  }

  /// CIP device type code, when EtherNet/IP identified this device.
  int? get deviceType {
    for (final finding in findings) {
      if (finding.deviceType != null) return finding.deviceType;
    }
    return null;
  }

  /// Human category ("PLC", "HMI panel", "AC drive"): from the CIP
  /// device type where EtherNet/IP identified the device, else from the
  /// confirmed protocol (an S7comm or Modbus speaker is controller-class
  /// gear as far as the card is concerned).
  String? get category {
    final type = deviceType;
    if (type != null) {
      final label = eip.cipDeviceCategory(type);
      if (label != null) return label;
    }
    for (final finding in findings) {
      if (finding.status != ProtocolStatus.confirmed) continue;
      if (finding.protocol == ScanProtocol.s7) return 'PLC';
    }
    return null;
  }

  /// True when the drive monitor card can target this device.
  bool get isDrive {
    final type = deviceType;
    return type != null && eip.cipIsDrive(type);
  }

  /// First non-null across findings (EtherNet/IP identity extras).
  String? get driverHint => _firstText((f) => f.driverHint);
  String? get productName => _firstText((f) => f.productName);
  String? get serial => _firstText((f) => f.serial);
  String? get revision => _firstText((f) => f.revision);

  String? _firstText(String? Function(ProtocolFinding) pick) {
    for (final finding in findings) {
      final value = pick(finding);
      if (value != null && value.isNotEmpty) return value;
    }
    return null;
  }

  /// Card headline: the best identification the scan got. A name the
  /// device itself reported (ListIdentity, SZL, FC43) beats a generic
  /// label like "Modbus device", whatever the protocol ranking says.
  String get title {
    final ranked = _ranked;
    for (final finding in ranked) {
      if (finding.identified && (finding.name?.isNotEmpty ?? false)) {
        return finding.name!;
      }
    }
    for (final finding in ranked) {
      if (finding.name?.isNotEmpty ?? false) return finding.name!;
    }
    final best = recommended;
    if (best == null) return 'Device';
    return switch (best.status) {
      ProtocolStatus.portOpen =>
        '${best.protocol.label} device (port ${best.port} open)',
      _ => '${best.protocol.label} device',
    };
  }
}

/// What the whole sweep did and found.
class MultiScanReport {
  const MultiScanReport({
    required this.devices,
    required this.localAddresses,
    this.sweptWider = false,
  });

  final List<ScannedDevice> devices;
  final List<String> localAddresses;

  /// Nothing answered in the nearest /24, so the sweep widened to the
  /// surrounding /22 block before finishing.
  final bool sweptWider;
}

/// One live update from the streaming scan, so the UI can show what is
/// being checked and surface devices the moment they answer instead of
/// after the whole sweep.
sealed class MultiScanEvent {
  const MultiScanEvent();
}

/// The scan moved to a new stage; [description] is user-presentable.
class ScanPhase extends MultiScanEvent {
  const ScanPhase(this.description);
  final String description;
}

/// A device answered. May repeat for the same address with richer
/// findings (the EtherNet/IP broadcast names a PLC seconds before the
/// port sweep finishes fingerprinting it) — replace by [ScannedDevice.address].
class ScanHit extends MultiScanEvent {
  const ScanHit(this.device);
  final ScannedDevice device;
}

/// The sweep finished; [report] carries the complete result.
class ScanDone extends MultiScanEvent {
  const ScanDone(this.report);
  final MultiScanReport report;
}

/// Ports to probe, overridable so tests can point every protocol at
/// fake servers on the loopback.
class ScanPorts {
  const ScanPorts({
    this.eip = 44818,
    this.modbus = 502,
    this.s7 = 102,
    this.opcUa = 4840,
    this.mc = 5007,
    this.finsUdp = 9600,
  });

  final int eip;
  final int modbus;
  final int s7;
  final int opcUa;
  final int mc;

  /// 0 disables the FINS UDP probe.
  final int finsUdp;
}

/// Full multi-protocol scan around every local address: the existing
/// EIP UDP broadcast/unicast sweep first (fast, finds Rockwell gear
/// with names), then TCP fingerprinting of the other ports on every
/// /24 host — widening to the surrounding /22 when nothing answers.
Future<MultiScanReport> scanNetworkMulti({
  Duration timeout = const Duration(seconds: 3),
}) async {
  await for (final event in scanNetworkMultiLive(timeout: timeout)) {
    if (event is ScanDone) return event.report;
  }
  return const MultiScanReport(devices: [], localAddresses: []);
}

/// Streaming variant of [scanNetworkMulti]: phase descriptions and
/// per-device hits as they happen, then a [ScanDone] with the full
/// report. Cancelling the subscription aborts the sweep. [discover] and
/// [localHosts] are seams for tests — they default to the real
/// EtherNet/IP discovery and local interface enumeration.
Stream<MultiScanEvent> scanNetworkMultiLive({
  Duration timeout = const Duration(seconds: 3),
  ScanPorts ports = const ScanPorts(),
  Future<eip.DiscoveryReport> Function({Duration timeout})? discover,
  Future<List<InternetAddress>> Function({int prefixLength})? localHosts,
}) async* {
  discover ??= eip.discoverDevicesDetailed;
  localHosts ??= eip.localSubnetHosts;
  yield const ScanPhase(
    'Asking EtherNet/IP devices to announce themselves…',
  );
  final eipReport = await discover(timeout: timeout);
  final knownEip = {
    for (final device in eipReport.devices) device.address: device,
  };
  final devices = <String, ScannedDevice>{};
  // Rockwell gear names itself in this first phase — show it now; the
  // port sweep below re-emits the same address with full findings.
  for (final device in eipReport.devices) {
    final scanned = ScannedDevice(
      address: device.address,
      findings: [_eipFinding(device, ports.eip)],
    );
    devices[device.address] = scanned;
    yield ScanHit(scanned);
  }
  // Controllers can also report which project they run — a far better
  // card title than the catalog number. Cards re-emit (replace by
  // address) as the names land.
  final programNames = await _readProgramNames(eipReport.devices);
  for (final entry in programNames.entries) {
    final device = knownEip[entry.key]!;
    final scanned = ScannedDevice(
      address: device.address,
      findings: [_eipFinding(device, ports.eip, programName: entry.value)],
    );
    devices[device.address] = scanned;
    yield ScanHit(scanned);
  }
  final hosts = await localHosts();
  yield ScanPhase(_probePhrase(hosts));
  await for (final hit in fingerprintHostsLive(
    hosts,
    ports: ports,
    knownEip: knownEip,
    programNames: programNames,
  )) {
    devices[hit.device.address] = hit.device;
    yield hit;
  }
  var sweptWider = false;
  if (devices.isEmpty) {
    // Nothing in the nearest /24. Subnets wider than /24 exist in the
    // field (eWON-style routers hand out /21s) and the netmask is not
    // readable from Dart — so before giving up, sweep the rest of the
    // surrounding /22 block. Skipped when the first pass found anything:
    // a second multi-minute sweep after a successful one helps nobody.
    final seen = {for (final host in hosts) host.address};
    final widerHosts = [
      for (final host in await localHosts(prefixLength: 22))
        if (seen.add(host.address)) host,
    ];
    if (widerHosts.isNotEmpty) {
      sweptWider = true;
      yield ScanPhase(_widerProbePhrase(widerHosts));
      await for (final hit in fingerprintHostsLive(
        widerHosts,
        ports: ports,
        knownEip: knownEip,
        programNames: programNames,
      )) {
        devices[hit.device.address] = hit.device;
        yield hit;
      }
    }
  }
  final all = devices.values.toList()
    ..sort((a, b) => a.address.compareTo(b.address));
  yield ScanDone(
    MultiScanReport(
      devices: all,
      localAddresses: eipReport.localAddresses,
      sweptWider: sweptWider,
    ),
  );
}

String _probePhrase(List<InternetAddress> hosts) {
  final where = _blockLabel(hosts, fallback: 'this network');
  return 'Checking ${hosts.length} nearby addresses ($where) for '
      'PLCs, drives and other machine devices…';
}

/// Second pass when the nearest /24 stayed silent: names the extra
/// blocks so the user sees the search genuinely widening.
String _widerProbePhrase(List<InternetAddress> hosts) {
  final where = _blockLabel(hosts, fallback: 'the wider network');
  return 'Nothing answered nearby — looking wider: ${hosts.length} more '
      'addresses ($where)…';
}

/// ".x" labels of the /24 blocks the hosts span — the closest thing to
/// a subnet name that means anything to a non-network person.
String _blockLabel(List<InternetAddress> hosts, {required String fallback}) {
  final blocks = {
    for (final host in hosts)
      if (host.address.contains('.'))
        '${host.address.substring(0, host.address.lastIndexOf('.'))}.x',
  };
  return blocks.isEmpty ? fallback : blocks.join(', ');
}

/// Fingerprints [hosts] (parallel waves, bounded timeouts) and returns
/// one card per device that answered anything. [knownEip] carries the
/// UDP-phase results so those hosts skip the TCP 44818 probe.
Future<List<ScannedDevice>> fingerprintHosts(
  List<InternetAddress> hosts, {
  ScanPorts ports = const ScanPorts(),
  Duration timeout = const Duration(milliseconds: 400),
  Map<String, eip.DiscoveredDevice>? knownEip,
  Map<String, String>? programNames,
}) async {
  final results = <ScannedDevice>[
    await for (final hit in fingerprintHostsLive(
      hosts,
      ports: ports,
      timeout: timeout,
      knownEip: knownEip,
      programNames: programNames,
    ))
      hit.device,
  ];
  results.sort((a, b) => a.address.compareTo(b.address));
  return results;
}

/// The EIP line of a card. With a controller's project name the name
/// becomes the headline and the catalog number moves to the detail.
ProtocolFinding _eipFinding(
  eip.DiscoveredDevice device,
  int port, {
  String? programName,
}) {
  // Legacy AB gear (SLC/MicroLogix/PLC-5) answers ListIdentity like any
  // PLC but reads data over PCCC — hint the add form at the right driver.
  final family = eip.abLegacyFamily(device.productName);
  return ProtocolFinding(
    protocol: ScanProtocol.eip,
    port: port,
    status: ProtocolStatus.confirmed,
    name: programName ?? device.productName,
    detail: programName != null
        ? '${device.productName} · rev ${device.revision}'
        : 'rev ${device.revision}',
    identified: true,
    deviceType: device.deviceType,
    driverHint: switch (family) {
      'plc5' => 'ab_plc5',
      'slc' => 'ab_slc',
      _ => null,
    },
    productName: device.productName,
    serial: device.serialNumber.toRadixString(16).padLeft(8, '0'),
    revision: device.revision,
  );
}

/// Project names of the discovered controllers (address -> name),
/// fetched concurrently; devices that refuse or time out are simply
/// absent.
Future<Map<String, String>> _readProgramNames(
  List<eip.DiscoveredDevice> devices,
) async {
  final plcs = devices.where((device) => device.isPlc).toList();
  if (plcs.isEmpty) return const {};
  final names = await Future.wait([
    for (final device in plcs)
      eip.tcpControllerName(InternetAddress(device.address)),
  ]);
  return {
    for (var i = 0; i < plcs.length; i++)
      if (names[i] != null && names[i]!.isNotEmpty) plcs[i].address: names[i]!,
  };
}

/// Streaming core of [fingerprintHosts]: emits a [ScanHit] the moment a
/// wave finds a device, in discovery order. Cancelling the subscription
/// stops the remaining waves.
Stream<ScanHit> fingerprintHostsLive(
  List<InternetAddress> hosts, {
  ScanPorts ports = const ScanPorts(),
  Duration timeout = const Duration(milliseconds: 400),
  Map<String, eip.DiscoveredDevice>? knownEip,
  Map<String, String>? programNames,
}) async* {
  const wave = 32;
  for (var i = 0; i < hosts.length; i += wave) {
    final batch = hosts.sublist(
      i,
      i + wave < hosts.length ? i + wave : hosts.length,
    );
    final scanned = await Future.wait([
      for (final host in batch)
        _fingerprintHost(
          host,
          ports: ports,
          timeout: timeout,
          known: knownEip?[host.address],
          programName: programNames?[host.address],
        ),
    ]);
    for (final device in scanned.whereType<ScannedDevice>()) {
      yield ScanHit(device);
    }
  }
}

Future<ScannedDevice?> _fingerprintHost(
  InternetAddress host, {
  required ScanPorts ports,
  required Duration timeout,
  eip.DiscoveredDevice? known,
  String? programName,
}) async {
  final findings = await Future.wait<ProtocolFinding?>([
    known != null
        ? Future.value(_eipFinding(known, ports.eip, programName: programName))
        : _probeEip(host, ports.eip, timeout),
    _probeModbus(host, ports.modbus, timeout),
    _probeS7(host, ports.s7, timeout),
    _probePort(host, ports.opcUa, timeout, ScanProtocol.opcUa),
    _probePort(host, ports.mc, timeout, ScanProtocol.mc),
    if (ports.finsUdp > 0) _probeFins(host, ports.finsUdp, timeout),
  ]);
  final found = findings.whereType<ProtocolFinding>().toList();
  if (found.isEmpty) return null;
  return ScannedDevice(address: host.address, findings: found);
}

/// Plain TCP connect: proves only that something listens.
Future<bool> _portOpen(InternetAddress host, int port, Duration timeout) async {
  try {
    final socket = await Socket.connect(host, port, timeout: timeout);
    socket.destroy();
    return true;
  } on Object {
    return false;
  }
}

Future<ProtocolFinding?> _probePort(
  InternetAddress host,
  int port,
  Duration timeout,
  ScanProtocol protocol,
) async {
  if (!await _portOpen(host, port, timeout)) return null;
  return ProtocolFinding(
    protocol: protocol,
    port: port,
    status: ProtocolStatus.portOpen,
  );
}

Future<ProtocolFinding?> _probeEip(
  InternetAddress host,
  int port,
  Duration timeout,
) async {
  final device = await eip.tcpListIdentity(host, port: port, timeout: timeout);
  if (device != null) {
    // TCP-only discoveries (broadcast missed them) still get the
    // project-name upgrade when they are controllers.
    final programName =
        device.isPlc ? await eip.tcpControllerName(host, port: port) : null;
    return _eipFinding(device, port, programName: programName);
  }
  if (await _portOpen(host, port, timeout)) {
    return ProtocolFinding(
      protocol: ScanProtocol.eip,
      port: port,
      status: ProtocolStatus.portOpen,
    );
  }
  return null;
}

Future<ProtocolFinding?> _probeModbus(
  InternetAddress host,
  int port,
  Duration timeout,
) async {
  if (!await _portOpen(host, port, timeout)) return null;
  final driver = ModbusDriver(host.address, port: port, timeout: timeout);
  try {
    await driver.connect();
    try {
      final identity = await driver.readDeviceIdentification();
      final name = identity.toString();
      return ProtocolFinding(
        protocol: ScanProtocol.modbus,
        port: port,
        status: ProtocolStatus.confirmed,
        name: name.isEmpty ? 'Modbus device' : name,
        identified: name.isNotEmpty,
      );
    } on ModbusError catch (error) {
      final code = error.exceptionCode;
      // A gateway answered but found no device behind this unit ID:
      // Modbus is there, the unit ID is wrong — found, access closed.
      if (code == 0x0A || code == 0x0B) {
        return ProtocolFinding(
          protocol: ScanProtocol.modbus,
          port: port,
          status: ProtocolStatus.accessClosed,
          name: 'Modbus gateway',
          detail: 'A gateway answered, but no device at this unit ID.',
        );
      }
      // Any other exception reply IS Modbus — the device just has no
      // FC43.
      if (code != null) {
        return ProtocolFinding(
          protocol: ScanProtocol.modbus,
          port: port,
          status: ProtocolStatus.confirmed,
          name: 'Modbus device',
        );
      }
      // The port accepts TCP but a Modbus request got no reply —
      // report "found, access closed", not a silent timeout.
      return ProtocolFinding(
        protocol: ScanProtocol.modbus,
        port: port,
        status: ProtocolStatus.accessClosed,
        name: 'Modbus device',
        detail: 'Port $port open, but a Modbus request got no reply.',
      );
    }
  } on Object {
    return ProtocolFinding(
      protocol: ScanProtocol.modbus,
      port: port,
      status: ProtocolStatus.portOpen,
    );
  } finally {
    unawaited(driver.disconnect().catchError((_) {}));
  }
}

Future<ProtocolFinding?> _probeS7(
  InternetAddress host,
  int port,
  Duration timeout,
) async {
  if (!await _portOpen(host, port, timeout)) return null;
  // Slot 1 covers S7-1200/1500, slot 2 covers S7-300.
  for (final slot in const [1, 2]) {
    final driver =
        S7Driver(host.address, port: port, slot: slot, timeout: timeout);
    try {
      await driver.connect();
    } on S7Error catch (error) {
      // Setup refused with the PUT/GET signature: found, access closed.
      if (error.hint == S7Hint.putGet) return _s7AccessClosed(port);
      continue; // wrong slot — try the next one
    } on Object {
      continue;
    }

    // Connected and negotiated — it IS an S7 CPU. SZL identification
    // usually works even with PUT/GET off, so it names the device; a
    // data read then tells "ready" from "access closed".
    String? model;
    String? detail;
    try {
      final identity = await driver.identify();
      model = identity.model;
      detail = '${identity.orderNumber} · ${identity.version}';
    } on S7Error {
      // No SZL — keep going; the data probe still classifies it.
    }
    try {
      await driver.read('MB0');
      unawaited(driver.disconnect().catchError((_) {}));
      return ProtocolFinding(
        protocol: ScanProtocol.s7,
        port: port,
        status: ProtocolStatus.confirmed,
        name: model ?? 'S7 PLC',
        detail: detail,
        identified: model != null,
      );
    } on S7Error catch (error) {
      unawaited(driver.disconnect().catchError((_) {}));
      if (error.hint == S7Hint.putGet) return _s7AccessClosed(port, model);
      // A missing MB0 on a tiny CPU is still a confirmed S7.
      return ProtocolFinding(
        protocol: ScanProtocol.s7,
        port: port,
        status: ProtocolStatus.confirmed,
        name: model ?? 'S7 PLC',
        detail: detail,
        identified: model != null,
      );
    }
  }
  return ProtocolFinding(
    protocol: ScanProtocol.s7,
    port: port,
    status: ProtocolStatus.portOpen,
    name: 'Siemens PLC',
    detail: 'Port $port open — S7 handshake not confirmed.',
  );
}

ProtocolFinding _s7AccessClosed(int port, [String? model]) => ProtocolFinding(
      protocol: ScanProtocol.s7,
      port: port,
      status: ProtocolStatus.accessClosed,
      name: model ?? 'Siemens PLC',
      detail: 'Access closed — PUT/GET is disabled.',
      identified: model != null,
    );

/// Minimal FINS node probe. UDP silence proves nothing, so only a reply
/// produces a finding. Remember the RawDatagramSocket gotcha: send
/// errors surface asynchronously on the stream.
Future<ProtocolFinding?> _probeFins(
  InternetAddress host,
  int port,
  Duration timeout,
) async {
  RawDatagramSocket? socket;
  try {
    socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    final completer = Completer<ProtocolFinding?>();
    final subscription = socket.listen(
      (event) {
        if (event != RawSocketEvent.read) return;
        final datagram = socket!.receive();
        if (datagram == null || datagram.data.length < 12) return;
        if (datagram.data[0] & 0x40 == 0) return; // not a FINS response
        if (!completer.isCompleted) {
          completer.complete(
            ProtocolFinding(
              protocol: ScanProtocol.fins,
              port: port,
              status: ProtocolStatus.confirmed,
              name: 'Omron PLC (FINS)',
            ),
          );
        }
      },
      onError: (Object _) {},
      cancelOnError: false,
    );
    // CONTROLLER DATA READ to the node guessed from the last octet.
    final frame = Uint8List.fromList([
      0x80, 0x00, 0x02, // ICF, RSV, GCT
      0x00, host.rawAddress.length == 4 ? host.rawAddress[3] : 0, 0x00,
      0x00, 0x01, 0x00, // source network/node/unit
      0x00, // SID
      0x05, 0x01, // MRC/SRC: controller data read
    ]);
    socket.send(frame, host, port);
    final finding = await completer.future.timeout(
      timeout,
      onTimeout: () => null,
    );
    await subscription.cancel();
    return finding;
  } on Object {
    return null;
  } finally {
    socket?.close();
  }
}
