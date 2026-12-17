// The search for LineKeeper devices by address — what the screens fall
// back to when the mDNS browse stays silent.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/share/gateway_search.dart';

import 'support/fake_lkon_device.dart';

void main() {
  group('sweepHosts', () {
    test('the /24 around a private address, without the phone itself', () {
      final hosts = sweepHosts(['192.168.1.68']);
      expect(hosts, hasLength(253));
      expect(hosts.first, '192.168.1.1');
      expect(hosts.last, '192.168.1.254');
      expect(hosts, contains('192.168.1.197'));
      expect(hosts, isNot(contains('192.168.1.68')));
    });

    test('10/8 and 172.16/12 are plant networks too', () {
      expect(sweepHosts(['10.20.30.40']), contains('10.20.30.1'));
      expect(sweepHosts(['172.16.5.9']), contains('172.16.5.200'));
      expect(sweepHosts(['172.31.5.9']), contains('172.31.5.200'));
    });

    test('a VPN, a link-local, a mobile or a broken address is not swept', () {
      expect(sweepHosts(['100.115.95.107']), isEmpty); // Tailscale
      expect(sweepHosts(['169.254.10.2']), isEmpty);
      expect(sweepHosts(['172.32.0.5']), isEmpty);
      expect(sweepHosts(['21.14.3.9']), isEmpty);
      expect(sweepHosts(['not an address', '']), isEmpty);
      expect(sweepHosts(const []), isEmpty);
    });

    test('two addresses of one network are swept once', () {
      final hosts = sweepHosts(['192.168.1.68', '192.168.1.69']);
      expect(hosts, hasLength(252));
      expect(hosts.toSet(), hasLength(252));
    });

    test('at most two networks', () {
      final hosts = sweepHosts(['192.168.1.2', '10.0.0.2', '172.16.0.2']);
      expect(hosts, hasLength(253 * 2));
      expect(hosts, isNot(contains('172.16.0.1')));
    });
  });

  group('isGatewayHealth', () {
    test('a device that reports its id', () {
      expect(isGatewayHealth({'status': 'ok', 'device_id': 'abc'}), true);
    });

    test('older device software: status with plc and collector', () {
      expect(
        isGatewayHealth({
          'status': 'ok',
          'plc': {'status': 'connected'},
          'collector': {'running': true},
        }),
        true,
      );
    });

    test('something else that answers on the port', () {
      expect(isGatewayHealth(null), false);
      expect(isGatewayHealth({}), false);
      expect(isGatewayHealth({'status': 'ok'}), false);
      expect(isGatewayHealth({'device_id': ''}), false);
      expect(isGatewayHealth({'device_id': 7}), false);
    });
  });

  group('sweepForGateways', () {
    late FakeLkOnDevice dev;
    HttpServer? other;

    setUp(() async {
      dev = await FakeLkOnDevice.start();
    });

    tearDown(() async {
      await dev.close();
      await other?.close(force: true);
      other = null;
    });

    test('finds the device among empty addresses, with its id', () async {
      final found = await sweepForGateways(
        // 127.0.0.1 is the device; nothing listens at the neighbours.
        hosts: () async => ['127.0.0.3', '127.0.0.1', '127.0.0.2'],
        port: dev.port,
        connectTimeout: const Duration(milliseconds: 300),
      ).toList();
      expect(found, hasLength(1));
      expect(found.single.host, '127.0.0.1');
      expect(found.single.port, dev.port);
      expect(found.single.deviceId, dev.deviceId);
      expect(found.single.manual, true);
      expect(dev.count('GET', '/api/health'), 1);
    });

    test('a closed port is nobody', () async {
      final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = closed.port;
      await closed.close();
      final found = await sweepForGateways(
        hosts: () async => ['127.0.0.1'],
        port: port,
        connectTimeout: const Duration(milliseconds: 300),
      ).toList();
      expect(found, isEmpty);
    });

    test('another service on the port is not listed', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      other = server;
      server.listen((request) {
        request.response
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'status': 'ok', 'service': 'something else'}))
          ..close();
      });
      final found = await sweepForGateways(
        hosts: () async => ['127.0.0.1'],
        port: server.port,
      ).toList();
      expect(found, isEmpty);
    });

    test('no addresses: ends at once with nothing', () async {
      expect(await sweepForGateways(hosts: () async => []).toList(), isEmpty);
    });
  });
}
