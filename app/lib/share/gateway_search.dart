import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../driver/driver_factory_stub.dart'
    if (dart.library.io) '../driver/driver_factory_io.dart'
    show localIpv4Addresses;
import 'gateway_devices.dart';

/// How long the mDNS browse may stay silent before the screens start
/// looking for devices by address.
const gatewaySearchDelay = Duration(seconds: 2);

/// Tests replace the search by address with their own.
@visibleForTesting
Stream<GatewayTarget> Function()? debugGatewaySearch;

/// LineKeeper devices on the phone's own network, found by asking every
/// address — for networks where mDNS stays silent. Seen on the owner's
/// own Wi-Fi: the panel answered a direct mDNS question, and no
/// multicast one, so no browse could find it.
Stream<GatewayTarget> searchGatewaysByAddress() {
  final debug = debugGatewaySearch;
  if (debug != null) return debug();
  // A test never sweeps the network of the machine it runs on.
  if (Platform.environment.containsKey('FLUTTER_TEST')) {
    return const Stream.empty();
  }
  return sweepForGateways();
}

/// True for the `/api/health` answer of LineKeeper device software: it
/// carries a `device_id`, or (software before 1.35) its `status` with
/// the `plc` and `collector` sections. Port 5000 is popular — anything
/// else that answers there is not listed.
bool isGatewayHealth(Map<String, dynamic>? health) {
  if (health == null) return false;
  final id = health['device_id'];
  if (id is String && id.isNotEmpty) return true;
  return health['status'] is String &&
      health['plc'] is Map &&
      health['collector'] is Map;
}

/// The addresses to ask: every host of the /24 around each private LAN
/// address in [localAddresses], without those addresses themselves. A
/// VPN (Tailscale's 100.64/10), a link-local or a mobile address has no
/// device next to it and is skipped; at most two networks are swept.
List<String> sweepHosts(List<String> localAddresses) {
  final own = localAddresses.toSet();
  final prefixes = <String>{};
  for (final address in localAddresses) {
    final parts = address.split('.');
    if (parts.length != 4) continue;
    final a = int.tryParse(parts[0]);
    final b = int.tryParse(parts[1]);
    if (a == null || b == null) continue;
    final private =
        a == 10 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168);
    if (private) prefixes.add('${parts[0]}.${parts[1]}.${parts[2]}');
  }
  return [
    for (final prefix in prefixes.take(2))
      for (var host = 1; host < 255; host++)
        if (!own.contains('$prefix.$host')) '$prefix.$host',
  ];
}

Future<List<String>> _ownSubnetHosts() async =>
    sweepHosts(await localIpv4Addresses());

/// Asks each of [hosts] on [port]: a TCP connect first (most addresses
/// are empty and only cost [connectTimeout]), then `/api/health` where
/// the port is open. [parallel] addresses at a time — a /24 takes about
/// six seconds at worst. Ends when every address was asked; cancelling
/// the subscription stops it.
Stream<GatewayTarget> sweepForGateways({
  Future<List<String>> Function() hosts = _ownSubnetHosts,
  int port = 5000,
  Duration connectTimeout = const Duration(milliseconds: 700),
  int parallel = 32,
}) {
  var cancelled = false;
  late final StreamController<GatewayTarget> out;

  Future<void> run() async {
    final candidates = await hosts();
    var next = 0;
    Future<void> worker() async {
      while (!cancelled && next < candidates.length) {
        final host = candidates[next++];
        if (!await _portOpen(host, port, connectTimeout) || cancelled) {
          continue;
        }
        final health = await fetchGatewayHealth(host, port);
        if (cancelled || !isGatewayHealth(health)) continue;
        final id = health!['device_id'];
        out.add(
          GatewayTarget.manual(
            host: host,
            port: port,
            deviceId: id is String && id.isNotEmpty ? id : null,
          ),
        );
      }
    }

    await Future.wait([for (var i = 0; i < parallel; i++) worker()]);
    await out.close();
  }

  out = StreamController<GatewayTarget>(
    onListen: () => unawaited(run()),
    onCancel: () => cancelled = true,
  );
  return out.stream;
}

Future<bool> _portOpen(String host, int port, Duration timeout) async {
  try {
    final socket = await Socket.connect(host, port, timeout: timeout);
    socket.destroy();
    return true;
  } on Object {
    return false;
  }
}
