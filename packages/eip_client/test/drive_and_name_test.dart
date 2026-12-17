import 'dart:typed_data';

import 'package:eip_client/eip_client.dart';
import 'package:eip_client/src/cip/message_router.dart';
import 'package:test/test.dart';

void main() {
  group('controller name', () {
    test('parses a plausible name reply', () {
      final data = Uint8List.fromList([
        7, 0, // character count
        ...'CupLine'.codeUnits,
        0xAA, // trailing junk must be ignored
      ]);
      expect(LogixDriver.parseControllerName(data), 'CupLine');
    });

    test('rejects empty, oversized, truncated and binary names', () {
      expect(
          LogixDriver.parseControllerName(Uint8List.fromList([0, 0])), isNull);
      expect(LogixDriver.parseControllerName(Uint8List.fromList([65, 0, 1, 2])),
          isNull);
      expect(
          LogixDriver.parseControllerName(
              Uint8List.fromList([5, 0, 65, 66])), // says 5, carries 2
          isNull);
      expect(
          LogixDriver.parseControllerName(
              Uint8List.fromList([2, 0, 0x01, 0x41])),
          isNull);
    });
  });

  group('drive parameter request', () {
    test('encodes Get Attribute Single to class 0x93', () {
      final request = CipRequest.getAttributeSingle(0x93, 5, 9);
      expect(
        request,
        Uint8List.fromList([
          0x0E, // Get Attribute Single
          0x03, // 3 words of path
          0x20, 0x93, // class
          0x24, 0x05, // instance = parameter number
          0x30, 0x09, // attribute 9 = value
        ]),
      );
    });
  });

  group('PowerFlex 520 profile', () {
    const profile = PowerFlex520Profile();

    Uint8List u16(int value) => Uint8List.fromList([value & 0xFF, value >> 8]);

    test('matches 520-series product names only', () {
      expect(profile.matches('PowerFlex 525'), isTrue);
      expect(profile.matches('PowerFlex 523'), isTrue);
      expect(profile.matches('PowerFlex 753'), isFalse);
      expect(profile.matches('1769-L33ER'), isFalse);
      expect(DriveProfile.forProduct('PowerFlex 525 5.5kW'),
          isA<PowerFlex520Profile>());
    });

    test('decodes the basic display group with scaling and status bits', () {
      final reading = profile.decode({
        1: u16(4275), // 42.75 Hz
        2: u16(5000),
        3: u16(312), // 3.12 A
        4: u16(402),
        5: u16(561),
        6: u16(0x1B), // ready | running | forward | accelerating
        7: u16(0),
      });
      expect(reading.heroValue, '42.75');
      expect(reading.heroCaption, 'Output Hz');
      expect(reading.rows.map((r) => r.value), ['50.00', '3.12', '402', '561']);
      expect(reading.rows.map((r) => r.unit), ['Hz', 'A', 'V', 'V']);
      final chips = {for (final c in reading.chips) c.label: c.active};
      expect(chips['Ready'], isTrue);
      expect(chips['Running'], isTrue);
      expect(chips['Forward'], isTrue);
      expect(chips['Accelerating'], isTrue);
      expect(chips.containsKey('Decelerating'), isFalse);
      expect(reading.faulted, isFalse);
      expect(reading.faultText, isNull);
    });

    test('fault codes decode via the catalog, with cause and action', () {
      final faulted = profile.decode({7: u16(59)});
      expect(faulted.faulted, isTrue);
      expect(faulted.faultText, 'F059 Safety Open');
      expect(faulted.faultCause, contains('safety inputs'));
      expect(faulted.faultAction, contains('S1-S2'));
      expect(powerFlex520FaultText(59), 'F059 Safety Open');
      expect(powerFlex520FaultText(219), 'Fault F219');
    });
  });

  group('device categories', () {
    test('labels the plant-floor profiles and skips generic codes', () {
      expect(cipDeviceCategory(0x0E), 'PLC');
      expect(cipDeviceCategory(0x18), 'HMI panel');
      expect(cipDeviceCategory(0x02), 'AC drive');
      expect(cipDeviceCategory(0x0C), 'Comms adapter');
      expect(cipDeviceCategory(0x2B), isNull);
      expect(cipIsDrive(0x02), isTrue);
      expect(cipIsDrive(0x13), isTrue);
      expect(cipIsDrive(0x0E), isFalse);
    });
  });
}
