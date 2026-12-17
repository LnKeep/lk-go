import 'dart:io';
import 'dart:typed_data';

import 'package:eip_client/src/eip/discovery.dart';
import 'package:test/test.dart';

Uint8List identityReplyData() {
  const name = '1769-L33ER/A LOGIX5333ER';
  final item = BytesBuilder();
  // protocol version
  item.add([0x01, 0x00]);
  // sockaddr_in (big-endian, 16 bytes)
  item.add([0x00, 0x02, 0xAF, 0x12, 192, 168, 1, 10, 0, 0, 0, 0, 0, 0, 0, 0]);
  item.add([0x01, 0x00]); // vendor: Rockwell
  item.add([0x0E, 0x00]); // device type: PLC
  item.add([0x96, 0x00]); // product code
  item.add([0x21, 0x0B]); // revision 33.11
  item.add([0x60, 0x30]); // status
  item.add([0x78, 0x56, 0x34, 0x12]); // serial
  item.addByte(name.length);
  item.add(name.codeUnits);
  item.addByte(0x03); // state
  final itemBytes = item.toBytes();

  final data = BytesBuilder();
  data.add([0x01, 0x00]); // item count
  data.add([0x0C, 0x00]); // identity item type
  data.add([itemBytes.length, 0x00]);
  data.add(itemBytes);
  return data.toBytes();
}

void main() {
  test('parses a CompactLogix identity reply', () {
    final device = parseListIdentityReply(identityReplyData(), '192.168.1.10');
    expect(device, isNotNull);
    expect(device!.productName, '1769-L33ER/A LOGIX5333ER');
    expect(device.isRockwell, true);
    expect(device.isPlc, true);
    expect(device.revision, '33.11');
    expect(device.serialNumber, 0x12345678);
    expect(device.address, '192.168.1.10');
  });

  test('returns null for non-identity or truncated payloads', () {
    expect(parseListIdentityReply(Uint8List(0), 'x'), null);
    expect(
        parseListIdentityReply(Uint8List.fromList([1, 0, 0xB2, 0, 0, 0]), 'x'),
        null);
    final truncated = identityReplyData().sublist(0, 20);
    expect(parseListIdentityReply(truncated, 'x'), null);
  });

  group('subnetSweepHosts', () {
    test('sweeps the /24, skipping self, network and broadcast', () {
      final hosts = subnetSweepHosts(InternetAddress('192.168.1.37'));
      expect(hosts, hasLength(253));
      final addresses = hosts.map((h) => h.address).toSet();
      expect(addresses, contains('192.168.1.1'));
      expect(addresses, contains('192.168.1.254'));
      expect(addresses, isNot(contains('192.168.1.0')));
      expect(addresses, isNot(contains('192.168.1.255')));
      expect(addresses, isNot(contains('192.168.1.37')));
      expect(addresses.every((a) => a.startsWith('192.168.1.')), isTrue);
    });

    test('a /22 spans the four surrounding /24 blocks', () {
      final hosts =
          subnetSweepHosts(InternetAddress('10.0.5.37'), prefixLength: 22);
      // 1024 addresses minus network, broadcast and self.
      expect(hosts, hasLength(1021));
      final addresses = hosts.map((h) => h.address).toSet();
      expect(addresses, contains('10.0.4.1')); // first host of the block
      expect(addresses, contains('10.0.7.254')); // last host of the block
      // .0 and .255 are plain hosts inside a /22, not network/broadcast.
      expect(addresses, contains('10.0.5.0'));
      expect(addresses, contains('10.0.6.255'));
      expect(addresses, isNot(contains('10.0.4.0'))); // network
      expect(addresses, isNot(contains('10.0.7.255'))); // broadcast
      expect(addresses, isNot(contains('10.0.5.37'))); // self
      expect(addresses, isNot(contains('10.0.8.1'))); // outside the block
      expect(addresses, isNot(contains('10.0.3.254'))); // outside the block
    });

    test('block edges: the address itself may sit on a boundary host', () {
      final first = subnetSweepHosts(InternetAddress('192.168.0.1'));
      expect(first, hasLength(253));
      expect(first.map((h) => h.address), isNot(contains('192.168.0.1')));
      final last = subnetSweepHosts(InternetAddress('192.168.0.254'));
      expect(last, hasLength(253));
      expect(last.map((h) => h.address), isNot(contains('192.168.0.254')));
    });

    test('non-IPv4 addresses and out-of-range prefixes sweep nothing', () {
      expect(subnetSweepHosts(InternetAddress('::1')), isEmpty);
      expect(subnetSweepHosts(InternetAddress('10.0.0.1'), prefixLength: 31),
          isEmpty);
      expect(subnetSweepHosts(InternetAddress('10.0.0.1'), prefixLength: 4),
          isEmpty);
    });
  });
}
