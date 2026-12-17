import 'package:eip_client/src/fault_codes.dart';
import 'package:test/test.dart';

void main() {
  const familyKeys = {
    'pf52x',
    'pf4',
    'pf75x',
    'kinetix5500',
    'slc_major',
    'modbus_exception',
  };

  group('tables', () {
    test('exactly the expected families, present in both maps', () {
      expect(faultTables.keys.toSet(), familyKeys);
      expect(faultFamilies.keys.toSet(), familyKeys);
    });

    test('every family is non-empty with non-blank text/cause/action', () {
      faultTables.forEach((family, table) {
        expect(table, isNotEmpty, reason: family);
        table.forEach((code, entry) {
          expect(entry.text.trim(), isNotEmpty,
              reason: '$family:$code missing text');
          expect(entry.cause.trim(), isNotEmpty,
              reason: '$family:$code missing cause');
          expect(entry.action.trim(), isNotEmpty,
              reason: '$family:$code missing action');
        });
      });
    });

    test('per-family entry counts match the source catalog', () {
      expect(faultTables['pf52x']!.length, 32);
      expect(faultTables['modbus_exception']!.length, 9);
      expect(faultTables['pf4']!.length, 32);
      expect(faultTables['pf75x']!.length, 91);
      expect(faultTables['kinetix5500']!.length, 34);
      expect(faultTables['slc_major']!.length, 50);
      final total =
          faultTables.values.fold<int>(0, (sum, table) => sum + table.length);
      expect(total, 248);
    });

    test('only slc_major is slot-coded', () {
      expect(faultFamilies['slc_major']!.slotCoded, isTrue);
      for (final family in familyKeys.where((f) => f != 'slc_major')) {
        expect(faultFamilies[family]!.slotCoded, isFalse, reason: family);
      }
    });
  });

  group('faultCodeLabel', () {
    test('renders each family format', () {
      expect(faultCodeLabel('pf52x', 4), 'F004');
      expect(faultCodeLabel('pf4', 5), 'F5');
      expect(faultCodeLabel('pf75x', 64), 'F64');
      expect(faultCodeLabel('slc_major', 0x22), '0x0022');
      expect(faultCodeLabel('kinetix5500', 7), 'FLT S07');
      expect(faultCodeLabel('modbus_exception', 2), '0x02');
    });

    test('unknown family falls back to the bare number', () {
      expect(faultCodeLabel('no_such_family', 7), '7');
    });
  });

  group('faultLookup', () {
    test('known and unknown codes', () {
      final entry = faultLookup('pf52x', 59)!;
      expect(entry.code, 59);
      expect(entry.label, 'F059');
      expect(entry.text, 'Safety Open');
      expect(faultLookup('pf52x', 9999), isNull);
      expect(faultLookup('no_such_family', 1), isNull);
    });

    test('slot-coded SLC errors decode the slot from the high byte', () {
      // 0x0352 = module missing in slot 3
      final entry = faultLookup('slc_major', 0x0352)!;
      expect(entry.text, 'I/O Module Missing (slot 3)');
      expect(entry.label, '0x0352');
      expect(entry.code, 0x0352);
    });

    test('plain (non-slot) codes still resolve directly', () {
      expect(faultLookup('slc_major', 0x52)!.text, 'I/O Module Missing');
      expect(faultLookup('slc_major', 0x0022)!.text, 'Watchdog Timeout');
    });

    test('a literal wide code resolves without slot decoration', () {
      final entry = faultLookup('slc_major', 0x0083)!;
      expect(entry.text, 'Max I/O Cables Exceeded');
      expect(entry.label, '0x0083');
    });

    test('no slot fallback outside slot-coded families', () {
      // 0x0304 & 0xFF == 4 exists in pf52x, but pf52x is not slot-coded
      expect(faultLookup('pf52x', 0x0304), isNull);
    });
  });

  group('generated pf75x port codes', () {
    test('port adapter faults 71-76', () {
      final entry = faultLookup('pf75x', 71)!;
      expect(entry.label, 'F71');
      expect(entry.text, 'Port 1 Adapter');
      expect(entry.cause, 'The option module in port 1 reports a fault');
      expect(entry.action, "See that module's own event queue");
    });

    test('DPI comm loss 81-86', () {
      final entry = faultLookup('pf75x', 86)!;
      expect(entry.text, 'Port 6 DPI Loss');
      expect(entry.cause, 'DPI port 6 stopped communicating');
      expect(entry.action,
          'Check module seating, connections and drive grounding');
    });

    test('port comm loss 224-234', () {
      final first = faultLookup('pf75x', 224)!;
      expect(first.text, 'Port 4 Comm Loss');
      expect(first.cause,
          'The option module in port 4 stopped talking to the control board');
      expect(first.action,
          'Verify the module is present, seated and screwed down');
      final last = faultLookup('pf75x', 234)!;
      expect(last.text, 'Port 14 Comm Loss');
      expect(last.cause,
          'The option module in port 14 stopped talking to the control board');
    });
  });

  group('faultSearch', () {
    test('text and numeric queries', () {
      expect(faultSearch('pf52x', 'safety').map((e) => e.code), contains(59));
      expect(faultSearch('pf52x', '59').map((e) => e.code), contains(59));
      expect(faultSearch('pf52x', 'F059').map((e) => e.code), contains(59));
      expect(
          faultSearch('slc_major', '0x22').map((e) => e.code), contains(0x22));
    });

    test('empty query returns the whole family sorted ascending', () {
      final all = faultSearch('modbus_exception', '');
      expect(all.length, faultTables['modbus_exception']!.length);
      final codes = all.map((e) => e.code).toList();
      expect(codes, [1, 2, 3, 4, 5, 6, 8, 10, 11]);
    });

    test('unknown family returns an empty list', () {
      expect(faultSearch('no_such_family', 'anything'), isEmpty);
    });

    test('non-numeric queries fall back to substring matching only', () {
      expect(faultSearch('pf52x', 'junk'), isEmpty);
      // Label substrings match too: 'f0' hits every zero-padded pf52x label
      expect(faultSearch('pf52x', 'f0').map((e) => e.code), contains(4));
    });
  });
}
