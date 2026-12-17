import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../logix_driver.dart';
import 'encapsulation.dart';

/// One device that answered a ListIdentity broadcast.
class DiscoveredDevice {
  DiscoveredDevice({
    required this.address,
    required this.productName,
    required this.vendorId,
    required this.deviceType,
    required this.productCode,
    required this.revision,
    required this.serialNumber,
  });

  /// IP address the reply came from.
  final String address;

  /// e.g. "1769-L33ER/A LOGIX5333ER".
  final String productName;

  final int vendorId;
  final int deviceType;
  final int productCode;

  /// "major.minor" firmware revision.
  final String revision;

  final int serialNumber;

  bool get isRockwell => vendorId == 0x0001;

  /// CIP device type 0x0E: Programmable Logic Controller.
  bool get isPlc => deviceType == 0x000E;

  @override
  String toString() =>
      '$address  $productName  (rev $revision, s/n ${serialNumber.toRadixString(16)})';
}

/// Parses the CPF payload of a ListIdentity reply (item type 0x000C).
/// Returns null when the packet holds no identity item.
DiscoveredDevice? parseListIdentityReply(Uint8List data, String address) {
  if (data.length < 2) return null;
  final bd = ByteData.sublistView(data);
  final itemCount = bd.getUint16(0, Endian.little);
  var offset = 2;
  for (var i = 0; i < itemCount; i++) {
    if (offset + 4 > data.length) return null;
    final type = bd.getUint16(offset, Endian.little);
    final length = bd.getUint16(offset + 2, Endian.little);
    offset += 4;
    if (offset + length > data.length) return null;
    if (type != 0x000C) {
      offset += length;
      continue;
    }
    // Identity item: protocol version (2), sockaddr (16), vendor (2),
    // device type (2), product code (2), revision (2), status (2),
    // serial (4), name length (1), name, state (1).
    if (length < 33) return null;
    final base = offset;
    final vendorId = bd.getUint16(base + 18, Endian.little);
    final deviceType = bd.getUint16(base + 20, Endian.little);
    final productCode = bd.getUint16(base + 22, Endian.little);
    final revisionMajor = data[base + 24];
    final revisionMinor = data[base + 25];
    final serial = bd.getUint32(base + 28, Endian.little);
    final nameLength = data[base + 32];
    if (base + 33 + nameLength > data.length) return null;
    final name =
        String.fromCharCodes(data.sublist(base + 33, base + 33 + nameLength));
    return DiscoveredDevice(
      address: address,
      productName: name,
      vendorId: vendorId,
      deviceType: deviceType,
      productCode: productCode,
      revision: '$revisionMajor.$revisionMinor',
      serialNumber: serial,
    );
  }
  return null;
}

/// What a scan did and found — the app shows this so "nothing found"
/// is diagnosable in the field.
class DiscoveryReport {
  DiscoveryReport({
    required this.devices,
    required this.localAddresses,
    required this.broadcastFailed,
    required this.usedTcpFallback,
  });

  final List<DiscoveredDevice> devices;

  /// This device's own IPv4 addresses. Empty means no network (or, on
  /// iOS, Local Network permission denied).
  final List<String> localAddresses;

  /// The 255.255.255.255 send was refused (iOS without the multicast
  /// entitlement); unicast and TCP still cover the local subnet.
  final bool broadcastFailed;

  /// UDP got no answers, so the TCP 44818 sweep ran as well.
  final bool usedTcpFallback;
}

/// Broadcasts ListIdentity on UDP 44818 and collects replies for
/// [timeout]. Kept for callers that only need the device list.
Future<List<DiscoveredDevice>> discoverDevices(
        {Duration timeout = const Duration(seconds: 3)}) async =>
    (await discoverDevicesDetailed(timeout: timeout)).devices;

/// Full scan: UDP broadcast, a double unicast sweep of every local /24,
/// and — when UDP stays silent — a TCP connect sweep of the same hosts.
/// UDP broadcast alone does not work on iOS (needs an Apple-granted
/// multicast entitlement) or across client-isolating access points.
Future<DiscoveryReport> discoverDevicesDetailed(
    {Duration timeout = const Duration(seconds: 3)}) async {
  final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
  socket.broadcastEnabled = true;
  final found = <String, DiscoveredDevice>{};
  var broadcastFailed = false;

  final subscription = socket.listen(
    (event) {
      if (event != RawSocketEvent.read) return;
      final datagram = socket.receive();
      if (datagram == null) return;
      try {
        final packet = EncapPacket.decode(Uint8List.fromList(datagram.data));
        if (packet.command != EncapCommand.listIdentity) return;
        final device =
            parseListIdentityReply(packet.data, datagram.address.address);
        if (device != null) found[device.address] = device;
      } on EipError {
        // Not an EIP reply — ignore.
      }
    },
    // Send failures to unreachable hosts surface asynchronously on this
    // stream (not at the send() call); without a handler one dead probe
    // would take the whole scan down as an unhandled error.
    onError: (Object _) {},
    cancelOnError: false,
  );

  final request = EncapPacket(command: EncapCommand.listIdentity).encode();
  final hosts = await localSubnetHosts();
  final localAddresses = await localScanAddresses();

  Future<void> probe() async {
    try {
      socket.send(request, InternetAddress('255.255.255.255'), 44818);
    } on SocketException {
      broadcastFailed = true;
    }
    for (final (i, target) in hosts.indexed) {
      try {
        socket.send(request, target, 44818);
      } catch (_) {
        // Unreachable single host — keep sweeping.
      }
      // Pace the sweep so the OS send buffer does not drop packets.
      if (i % 50 == 49) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }
  }

  // Two probe rounds: WiFi drops single UDP datagrams often enough that
  // one round misses devices that are actually there.
  await probe();
  final second = timeout ~/ 3;
  await Future<void>.delayed(second);
  if (found.isEmpty) await probe();
  await Future<void>.delayed(timeout - second);

  await subscription.cancel();
  socket.close();

  var usedTcpFallback = false;
  if (found.isEmpty && hosts.isNotEmpty) {
    usedTcpFallback = true;
    for (final device in await _tcpSweep(hosts)) {
      found[device.address] = device;
    }
  }

  return DiscoveryReport(
    devices: found.values.toList()
      ..sort((a, b) => a.address.compareTo(b.address)),
    localAddresses: localAddresses,
    broadcastFailed: broadcastFailed,
    usedTcpFallback: usedTcpFallback,
  );
}

/// ListIdentity over a plain TCP connection to 44818 — the same
/// encapsulation packet, just not broadcast. Slow (a connect per host)
/// but immune to the UDP restrictions above. Public: the
/// multi-protocol scan probes single hosts with it.
Future<DiscoveredDevice?> tcpListIdentity(
  InternetAddress host, {
  int port = 44818,
  Duration timeout = const Duration(milliseconds: 500),
}) async {
  final Socket socket;
  try {
    socket = await Socket.connect(host, port, timeout: timeout);
  } on Object {
    return null;
  }
  try {
    socket.add(EncapPacket(command: EncapCommand.listIdentity).encode());
    final buffer = BytesBuilder();
    await for (final chunk in socket.timeout(
      const Duration(milliseconds: 700),
      onTimeout: (sink) => sink.close(),
    )) {
      buffer.add(chunk);
      final bytes = buffer.toBytes();
      if (EncapPacket.packetLength(bytes) == null) continue;
      final packet = EncapPacket.decode(bytes);
      if (packet.command != EncapCommand.listIdentity) return null;
      return parseListIdentityReply(packet.data, host.address);
    }
    return null;
  } on Object {
    return null;
  } finally {
    socket.destroy();
  }
}

Future<List<DiscoveredDevice>> _tcpSweep(List<InternetAddress> hosts) async {
  const wave = 32;
  final devices = <DiscoveredDevice>[];
  for (var i = 0; i < hosts.length; i += wave) {
    final batch =
        hosts.sublist(i, i + wave < hosts.length ? i + wave : hosts.length);
    final results = await Future.wait(batch.map(tcpListIdentity));
    devices.addAll(results.whereType<DiscoveredDevice>());
  }
  return devices;
}

/// Reads a controller's project name over a short-lived session; null
/// on any failure within [timeout]. Slot 0 covers CompactLogix/5069 and
/// Micro800-style single-slot targets; a chassis controller behind an
/// ENxT card in another slot is skipped rather than guessed at.
Future<String?> tcpControllerName(
  InternetAddress host, {
  int port = 44818,
  Duration timeout = const Duration(milliseconds: 1500),
}) async {
  final driver = LogixDriver(host.address, tcpPort: port);
  try {
    return await () async {
      await driver.connect();
      return driver.controllerName();
    }()
        .timeout(timeout);
  } on Object {
    return null;
  } finally {
    // Fire and forget: a close() hanging on a dead network must not
    // stall the scan wave.
    unawaited(driver.disconnect().catchError((Object _) {}));
  }
}

/// This device's IPv4 addresses, loopback and link-local excluded.
Future<List<String>> localScanAddresses() async {
  try {
    final interfaces =
        await NetworkInterface.list(type: InternetAddressType.IPv4);
    return [
      for (final interface in interfaces)
        for (final address in interface.addresses)
          if (!address.isLoopback && !address.isLinkLocal) address.address,
    ];
  } on SocketException {
    return const [];
  }
}

/// Every other host of the [prefixLength] block around each local IPv4
/// address, so devices are found even where broadcast is blocked (iOS,
/// isolated APs). The OS does not expose the netmask here, so the sweep
/// starts from /24 — by far the most common size for plant and home
/// networks; the multi-protocol scan retries with /22 when the first
/// pass finds nothing (eWON-style routers hand out wider subnets).
Future<List<InternetAddress>> localSubnetHosts({int prefixLength = 24}) async {
  final targets = <InternetAddress>[];
  try {
    final interfaces =
        await NetworkInterface.list(type: InternetAddressType.IPv4);
    for (final interface in interfaces) {
      for (final address in interface.addresses) {
        // Link-local 169.254.x.x is the self-assigned "no network" range
        // (iOS AWDL interfaces sit there too) — nothing to sweep.
        if (address.isLoopback || address.isLinkLocal) continue;
        targets.addAll(subnetSweepHosts(address, prefixLength: prefixLength));
      }
    }
  } on SocketException {
    // Interface enumeration unavailable — broadcast alone will have to do.
  }
  return targets;
}

/// Every sweepable host of the [prefixLength] block around [address]:
/// the whole block minus the network address, the broadcast address and
/// [address] itself. Returns an empty list for non-IPv4 addresses and
/// for prefixes outside 8..30 (a /31 has no hosts to sweep; anything
/// wider than /8 is not a LAN).
List<InternetAddress> subnetSweepHosts(
  InternetAddress address, {
  int prefixLength = 24,
}) {
  final raw = address.rawAddress;
  if (raw.length != 4 || prefixLength < 8 || prefixLength > 30) {
    return const [];
  }
  final self = (raw[0] << 24) | (raw[1] << 16) | (raw[2] << 8) | raw[3];
  final mask = (0xFFFFFFFF << (32 - prefixLength)) & 0xFFFFFFFF;
  final network = self & mask;
  final broadcast = network | (~mask & 0xFFFFFFFF);
  final targets = <InternetAddress>[];
  for (var host = network + 1; host < broadcast; host++) {
    if (host == self) continue;
    targets.add(InternetAddress.fromRawAddress(Uint8List.fromList([
      (host >> 24) & 0xFF,
      (host >> 16) & 0xFF,
      (host >> 8) & 0xFF,
      host & 0xFF,
    ])));
  }
  return targets;
}
