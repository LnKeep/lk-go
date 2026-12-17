import 'dart:io';

import 'package:eip_client/eip_client.dart' as eip;
import 'package:modbus_client/testing.dart';
import 'package:net_scan/net_scan.dart';
import 'package:s7_client/testing.dart';
import 'package:test/test.dart';

/// A bare TCP listener: proves only that a port is open (stands in for
/// OPC UA / MC endpoints the scan can fingerprint but not talk to).
class _OpenPort {
  late ServerSocket _server;
  int get port => _server.port;
  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((s) => s.destroy());
  }

  Future<void> stop() => _server.close();
}

/// Accepts TCP and reads forever without ever replying — a firewalled
/// or allowlist-guarded Modbus port.
class _SilentPort {
  late ServerSocket _server;
  final _clients = <Socket>[];
  int get port => _server.port;
  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((s) {
      _clients.add(s);
      s.listen((_) {});
    });
  }

  Future<void> stop() async {
    for (final s in _clients) {
      s.destroy();
    }
    await _server.close();
  }
}

void main() {
  legacyHintTests();
  final loopback = InternetAddress.loopbackIPv4;

  test('Modbus device is confirmed by FC43/14 identity', () async {
    final server = FakeModbusServer(
      holding: {0: 1},
      deviceId: ['Schneider Electric', 'M241', 'V1.0'],
    );
    await server.start();
    final devices = await fingerprintHosts(
      [loopback],
      ports: ScanPorts(modbus: server.port, finsUdp: 0),
      timeout: const Duration(milliseconds: 400),
    );
    await server.stop();

    final device = devices.single;
    final modbus = device.findings.singleWhere(
      (f) => f.protocol == ScanProtocol.modbus,
    );
    expect(modbus.status, ProtocolStatus.confirmed);
    expect(modbus.name, 'Schneider Electric M241 V1.0');
    expect(device.recommended!.protocol, ScanProtocol.modbus);
  });

  test('a Modbus device without FC43 is still confirmed', () async {
    // deviceId null → the server answers ILLEGAL FUNCTION, which still
    // proves Modbus.
    final server = FakeModbusServer(holding: {0: 1});
    await server.start();
    final devices = await fingerprintHosts(
      [loopback],
      ports: ScanPorts(modbus: server.port, finsUdp: 0),
      timeout: const Duration(milliseconds: 400),
    );
    await server.stop();

    final modbus = devices.single.findings.single;
    expect(modbus.protocol, ScanProtocol.modbus);
    expect(modbus.status, ProtocolStatus.confirmed);
    expect(modbus.name, 'Modbus device');
  });

  test('S7 CPU is identified by SZL', () async {
    final server = FakeS7Server(orderNumber: '6ES7 515-2AM01-0AB0');
    await server.start();
    final devices = await fingerprintHosts(
      [loopback],
      ports: ScanPorts(s7: server.port, finsUdp: 0),
      timeout: const Duration(milliseconds: 400),
    );
    await server.stop();

    final s7 = devices.single.findings.singleWhere(
      (f) => f.protocol == ScanProtocol.s7,
    );
    expect(s7.status, ProtocolStatus.confirmed);
    expect(s7.name, 'S7-1500');
    expect(s7.detail, contains('6ES7 515'));
    expect(devices.single.title, 'S7-1500');
  });

  test('PUT/GET-disabled S7 reports access closed, not a timeout', () async {
    final server = FakeS7Server(putGetEnabled: false);
    await server.start();
    final devices = await fingerprintHosts(
      [loopback],
      ports: ScanPorts(s7: server.port, finsUdp: 0),
      timeout: const Duration(milliseconds: 400),
    );
    await server.stop();

    final s7 = devices.single.findings.singleWhere(
      (f) => f.protocol == ScanProtocol.s7,
    );
    expect(s7.status, ProtocolStatus.accessClosed);
    expect(s7.detail, contains('PUT/GET'));
    expect(devices.single.recommended!.status, ProtocolStatus.accessClosed);
  });

  test('an open but unidentified port is reported as port-open', () async {
    final opc = _OpenPort();
    await opc.start();
    final devices = await fingerprintHosts(
      [loopback],
      ports: ScanPorts(opcUa: opc.port, finsUdp: 0),
      timeout: const Duration(milliseconds: 400),
    );
    await opc.stop();

    final finding = devices.single.findings.singleWhere(
      (f) => f.protocol == ScanProtocol.opcUa,
    );
    expect(finding.status, ProtocolStatus.portOpen);
  });

  test('multiple protocols on one host land on one card, best recommended',
      () async {
    final modbus = FakeModbusServer(
      holding: {0: 1},
      deviceId: ['Acme', 'Gateway', 'V2'],
    );
    final opc = _OpenPort();
    await modbus.start();
    await opc.start();
    final devices = await fingerprintHosts(
      [loopback],
      ports: ScanPorts(modbus: modbus.port, opcUa: opc.port, finsUdp: 0),
      timeout: const Duration(milliseconds: 400),
    );
    await modbus.stop();
    await opc.stop();

    final device = devices.single;
    expect(
      device.findings.map((f) => f.protocol).toSet(),
      {ScanProtocol.modbus, ScanProtocol.opcUa},
    );
    // Confirmed Modbus beats a bare open OPC UA port.
    expect(device.recommended!.protocol, ScanProtocol.modbus);
    expect(device.recommended!.status, ProtocolStatus.confirmed);
  });

  test('S7 beats Modbus in the recommendation tiebreak', () {
    final device = ScannedDevice(
      address: '10.0.0.5',
      findings: const [
        ProtocolFinding(
          protocol: ScanProtocol.modbus,
          port: 502,
          status: ProtocolStatus.confirmed,
          name: 'Modbus device',
        ),
        ProtocolFinding(
          protocol: ScanProtocol.s7,
          port: 102,
          status: ProtocolStatus.confirmed,
          name: 'S7-1500',
          identified: true,
        ),
      ],
    );
    expect(device.recommended!.protocol, ScanProtocol.s7);
    // The card headline takes the device-reported name, not the first
    // finding in list order.
    expect(device.title, 'S7-1500');
  });

  test('an identified name beats a generic label even when it ranks lower', () {
    // Modbus is confirmed (ranks first among these two), but only the
    // access-closed S7 finding carries a device-reported name.
    final device = ScannedDevice(
      address: '10.0.0.6',
      findings: const [
        ProtocolFinding(
          protocol: ScanProtocol.modbus,
          port: 502,
          status: ProtocolStatus.confirmed,
          name: 'Modbus device',
        ),
        ProtocolFinding(
          protocol: ScanProtocol.s7,
          port: 102,
          status: ProtocolStatus.accessClosed,
          name: 'S7-1200',
          identified: true,
        ),
      ],
    );
    expect(device.recommended!.protocol, ScanProtocol.modbus);
    expect(device.title, 'S7-1200');
  });

  test('an open 502 that never answers Modbus reports access closed', () async {
    final silent = _SilentPort();
    await silent.start();
    final devices = await fingerprintHosts(
      [loopback],
      ports: ScanPorts(modbus: silent.port, finsUdp: 0),
      timeout: const Duration(milliseconds: 300),
    );
    await silent.stop();

    final modbus = devices.single.findings.single;
    expect(modbus.protocol, ScanProtocol.modbus);
    expect(modbus.status, ProtocolStatus.accessClosed);
    expect(modbus.detail, contains('got no reply'));
  });

  test('a host answering nothing produces no card', () async {
    final devices = await fingerprintHosts(
      [loopback],
      // Every port points at a closed one.
      ports: const ScanPorts(
        eip: 1,
        modbus: 1,
        s7: 1,
        opcUa: 1,
        mc: 1,
        finsUdp: 0,
      ),
      timeout: const Duration(milliseconds: 200),
    );
    expect(devices, isEmpty);
  });

  test('the live sweep emits a hit as soon as its wave finishes', () async {
    // 33 hosts = two waves of 32; the device sits in wave 1, wave 2 is
    // all dead addresses that each take the full timeout. The hit must
    // arrive while wave 2 is still running — that is the whole point of
    // the streaming scan.
    final server = FakeModbusServer(holding: {0: 1});
    await server.start();
    final hosts = [
      loopback,
      for (var i = 0; i < 32; i++) InternetAddress('203.0.113.$i'), // TEST-NET
    ];
    final events = <(ScanHit, Duration)>[];
    final clock = Stopwatch()..start();
    Duration? total;
    await fingerprintHostsLive(
      hosts,
      ports: ScanPorts(modbus: server.port, finsUdp: 0),
      timeout: const Duration(milliseconds: 500),
    ).forEach((hit) => events.add((hit, clock.elapsed)));
    total = clock.elapsed;
    await server.stop();

    final (hit, at) = events.single;
    expect(hit.device.address, loopback.address);
    expect(hit.device.findings.single.protocol, ScanProtocol.modbus);
    // The hit landed well before the dead wave timed out.
    expect(total - at, greaterThan(const Duration(milliseconds: 200)));
  });

  test('two-stage sweep: a hit in the /24 pass skips the wider /22 pass',
      () async {
    final server = FakeModbusServer(holding: {0: 1});
    await server.start();
    var widerRequested = false;
    final events = <MultiScanEvent>[];
    await scanNetworkMultiLive(
      ports: ScanPorts(
        eip: 1,
        modbus: server.port,
        s7: 1,
        opcUa: 1,
        mc: 1,
        finsUdp: 0,
      ),
      discover: ({Duration timeout = Duration.zero}) async =>
          eip.DiscoveryReport(
        devices: const [],
        localAddresses: [loopback.address],
        broadcastFailed: false,
        usedTcpFallback: false,
      ),
      localHosts: ({int prefixLength = 24}) async {
        if (prefixLength != 24) widerRequested = true;
        return [loopback];
      },
    ).forEach(events.add);
    await server.stop();

    expect(widerRequested, isFalse);
    final report = events.whereType<ScanDone>().single.report;
    expect(report.devices, hasLength(1));
    expect(report.sweptWider, isFalse);
    expect(
      events.whereType<ScanPhase>().map((p) => p.description),
      isNot(contains(contains('looking wider'))),
    );
  });

  test('two-stage sweep: an empty /24 pass widens to /22 and finds the PLC',
      () async {
    final server = FakeModbusServer(holding: {0: 1});
    await server.start();
    // TEST-NET: the /24 pass sweeps only this dead host and finds nothing.
    final dead = InternetAddress('203.0.113.7');
    final events = <MultiScanEvent>[];
    await scanNetworkMultiLive(
      ports: ScanPorts(
        eip: 1,
        modbus: server.port,
        s7: 1,
        opcUa: 1,
        mc: 1,
        finsUdp: 0,
      ),
      discover: ({Duration timeout = Duration.zero}) async =>
          eip.DiscoveryReport(
        devices: const [],
        localAddresses: [dead.address],
        broadcastFailed: false,
        usedTcpFallback: false,
      ),
      // The /22 window adds the loopback (where the fake PLC listens);
      // the already-swept dead host must not be probed twice.
      localHosts: ({int prefixLength = 24}) async =>
          prefixLength == 24 ? [dead] : [dead, loopback],
    ).forEach(events.add);
    await server.stop();

    final phases =
        events.whereType<ScanPhase>().map((p) => p.description).toList();
    expect(phases, contains(contains('Nothing answered nearby')));
    final report = events.whereType<ScanDone>().single.report;
    expect(report.sweptWider, isTrue);
    final device = report.devices.single;
    expect(device.address, loopback.address);
    expect(device.findings.single.protocol, ScanProtocol.modbus);
  });

  test('cancelling the live sweep stops the remaining waves', () async {
    final server = FakeModbusServer(holding: {0: 1});
    await server.start();
    final hosts = [
      loopback,
      for (var i = 0; i < 64; i++) InternetAddress('203.0.113.$i'),
    ];
    final clock = Stopwatch()..start();
    // Take only the first hit and cancel — the two dead waves (each up
    // to 500 ms) must not be waited out.
    final hit = await fingerprintHostsLive(
      hosts,
      ports: ScanPorts(modbus: server.port, finsUdp: 0),
      timeout: const Duration(milliseconds: 500),
    ).first;
    await server.stop();

    expect(hit.device.address, loopback.address);
    // Wave 1 (the one with the hit) runs out its dead-host timeouts,
    // but the two cancelled waves (500 ms each) must not be waited out.
    expect(clock.elapsed, lessThan(const Duration(milliseconds: 1500)));
  });
}

/// Legacy AB gear answers EtherNet/IP identity but reads over PCCC —
/// the finding carries a driver hint plus the identity extras so the
/// app's add form and seen-devices list route correctly.
void legacyHintTests() {
  test('driver hint and identity extras surface on the device', () {
    const finding = ProtocolFinding(
      protocol: ScanProtocol.eip,
      port: 44818,
      status: ProtocolStatus.confirmed,
      name: '1747-L552',
      identified: true,
      deviceType: 0x0E,
      driverHint: 'ab_slc',
      productName: '1747-L552',
      serial: '00c0ffee',
      revision: '5.2',
    );
    const device = ScannedDevice(address: '10.0.0.7', findings: [finding]);
    expect(device.driverHint, 'ab_slc');
    expect(device.productName, '1747-L552');
    expect(device.serial, '00c0ffee');
    expect(device.revision, '5.2');
    expect(device.category, 'PLC');
  });
}
