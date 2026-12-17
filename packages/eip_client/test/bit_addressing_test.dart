import 'package:eip_client/eip_client.dart';
import 'package:eip_client/src/cip/message_router.dart';
import 'package:test/test.dart';

void main() {
  test('splitBitAddress accepts trailing bit numbers only', () {
    expect(LogixDriver.splitBitAddress('Flags.5'), (parent: 'Flags', bit: 5));
    expect(LogixDriver.splitBitAddress('Local:1:I.Data[2].14'),
        (parent: 'Local:1:I.Data[2]', bit: 14));
    expect(LogixDriver.splitBitAddress('Mix_Timer.PRE'), isNull);
    expect(LogixDriver.splitBitAddress('Speed'), isNull);
    expect(LogixDriver.splitBitAddress('Zone_Temps[3]'), isNull);
  });

  test('read-modify-write sets one DINT bit', () {
    final request = CipRequest.readModifyWrite('Flags', 4, 1 << 5, -1);
    expect(request, [
      0x4E, 0x04, // service, path words
      0x91, 0x05, ...'Flags'.codeUnits, 0x00, // symbolic segment + pad
      0x04, 0x00, // mask size in bytes
      0x20, 0x00, 0x00, 0x00, // OR mask: bit 5
      0xFF, 0xFF, 0xFF, 0xFF, // AND mask: keep everything
    ]);
  });

  test('read-modify-write clears one INT bit', () {
    final request = CipRequest.readModifyWrite('Word', 2, 0, ~(1 << 3));
    expect(request.sublist(request.length - 6), [
      0x02, 0x00, // mask size
      0x00, 0x00, // OR mask: nothing set
      0xF7, 0xFF, // AND mask: everything but bit 3
    ]);
  });

  test('simulator reads bits of integer tags', () async {
    final driver = SimulatorDriver(
        clock: () => DateTime.fromMillisecondsSinceEpoch(125000));
    await driver.connect();
    final count = await driver.read('Part_Count');
    final bit0 = await driver.read('Part_Count.0');
    expect(bit0.typeName, 'BOOL');
    expect(bit0.value, (count.value as int) & 1 == 1);
  });
}
