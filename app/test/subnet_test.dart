import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/util/subnet.dart';

void main() {
  group('sameSweepWindow', () {
    test('same /24 is inside the window', () {
      expect(sameSweepWindow('192.168.1.20', '192.168.1.10'), isTrue);
    });

    test('a different /24 inside the same /22 still counts as reachable', () {
      // eWON-style wide subnet: 10.0.4.0/22 spans 10.0.4.x-10.0.7.x.
      expect(sameSweepWindow('10.0.5.37', '10.0.6.50'), isTrue);
      expect(sameSweepWindow('192.168.1.20', '192.168.0.10'), isTrue);
    });

    test('an address outside the /22 window is a different network', () {
      expect(sameSweepWindow('10.0.5.37', '10.0.2.50'), isFalse);
      expect(sameSweepWindow('192.168.1.20', '10.0.0.1'), isFalse);
      expect(sameSweepWindow('192.168.1.20', '192.168.4.10'), isFalse);
    });

    test('malformed addresses are never inside the window', () {
      expect(sameSweepWindow('not-an-ip', '10.0.0.1'), isFalse);
      expect(sameSweepWindow('10.0.0.1', ''), isFalse);
      expect(sameSweepWindow('10.0.0', '10.0.0.1'), isFalse);
      expect(sameSweepWindow('10.0.0.300', '10.0.0.1'), isFalse);
    });
  });
}
