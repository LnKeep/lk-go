import 'package:eip_client/eip_client.dart';
import 'package:test/test.dart';

void main() {
  late DateTime now;
  late SimulatorDriver plc;

  setUp(() async {
    now = DateTime(2026, 7, 14, 8, 0, 0);
    plc = SimulatorDriver(clock: () => now);
    await plc.connect();
  });

  test('browse lists demo tags with types', () async {
    final tags = await plc.browse();
    expect(tags.map((t) => t.name), contains('Line_Speed'));
    expect(tags.firstWhere((t) => t.name == 'Zone_Temps').dimensions, 1);
  });

  test('values move over time', () async {
    final before = await plc.read('Part_Count');
    now = now.add(const Duration(seconds: 30));
    final after = await plc.read('Part_Count');
    expect((after.value as int) > (before.value as int), true);
  });

  test('running machine has speed near setpoint, stopped machine zero',
      () async {
    final speed = await plc.read('Line_Speed');
    expect((speed.value as double), closeTo(62.0, 5.0));
    // 280s into every 300s window the line stops.
    now = now.add(const Duration(seconds: 285));
    final stopped = await plc.read('Line_Speed');
    expect(stopped.value, 0.0);
    expect((await plc.read('Running')).value, false);
    expect((await plc.read('Alarm_Active')).value, true);
  });

  test('writes only to writable tags, overrides simulation', () async {
    await plc.write('Line_Speed_Setpoint', 75.0);
    expect((await plc.read('Line_Speed_Setpoint')).value, 75.0);
    expect((await plc.read('Line_Speed')).value as double, closeTo(75.0, 5.0));
    expect(() => plc.write('Part_Count', 0), throwsA(isA<CipError>()));
    expect(() => plc.write('NoSuchTag', 0), throwsA(isA<CipError>()));
  });

  test('reading an unknown tag fails like a real PLC', () async {
    expect(() => plc.read('NoSuchTag'), throwsA(isA<CipError>()));
  });

  test('readMany default implementation collects per-tag outcomes', () async {
    final entries = await plc.readMany(['Line_Speed', 'NoSuchTag', 'Running']);
    expect(entries.length, 3);
    expect(entries[0].isOk, true);
    expect(entries[1].isOk, false);
    expect(entries[2].isOk, true);
  });

  test('line exposes Machine_State as a status code', () async {
    expect((await plc.read('Machine_State')).value, 1); // running
    await plc.write('Stop_Command', true);
    expect((await plc.read('Machine_State')).value, 0); // stopped
    await plc.write('Jog_Forward', true);
    expect((await plc.read('Machine_State')).value, 2); // jog
  });

  test('packager alarm word follows the jam story bit by bit', () async {
    final pack = SimulatorDriver(
      variant: SimulatorVariant.packager,
      clock: () => now,
    );
    await pack.connect();

    // Quiet machine at t=0: no alarm bits.
    expect((await pack.read('Alarm_Words[0]')).value, 0);
    final tags = await pack.browse();
    expect(tags.firstWhere((t) => t.name == 'Alarm_Words').dimensions, 1);

    // t=160s lands inside the periodic jam window: bit 0 (jam) and
    // bit 1 (stopped, because a jammed packager is not running).
    now = now.add(const Duration(seconds: 160));
    final word = (await pack.read('Alarm_Words[0]')).value as int;
    expect(word & 0x1, 0x1, reason: 'jam bit');
    expect(word & 0x2, 0x2, reason: 'stopped bit');
  });
}
