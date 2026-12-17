import 'package:eip_client/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/io_naming.dart';

TagInfo io(String name, String typeName) =>
    TagInfo(name: name, typeName: typeName, isStructure: true);

void main() {
  test('local chassis inputs and outputs', () {
    final inputs = IoTagLabel.of(io('Local:2:I', 'AB:1734_DI8:I:0'))!;
    expect(inputs.title, 'Inputs — slot 2');
    expect(inputs.module, '1734-DI8');

    final outputs = IoTagLabel.of(io('Local:3:O', 'AB:1734_OB8:O:0'))!;
    expect(outputs.title, 'Outputs — slot 3');

    final config = IoTagLabel.of(io('Local:2:C', 'AB:1734_DI8:C:0'))!;
    expect(config.title, 'Module config — slot 2');
  });

  test('embedded and analog modules humanize their names', () {
    final embedded = IoTagLabel.of(
      io('Local:1:I', 'AB:Embedded_DiscreteIO:I:0'),
    )!;
    expect(embedded.module, 'Embedded Discrete IO');

    final analog = IoTagLabel.of(io('Local:4:I', 'AB:1734_IE2C:I:0'))!;
    expect(analog.title, 'Inputs — slot 4');
    expect(analog.module, '1734-IE2C');
  });

  test('remote adapters and connection suffixes', () {
    final remote = IoTagLabel.of(io('Rack2:1:I', 'AB:1794_IB16:I:0'))!;
    expect(remote.title, 'Inputs — Rack2 slot 1');

    final adapterLevel = IoTagLabel.of(io('Rack2:I', 'AB:1794_AENT:I:0'))!;
    expect(adapterLevel.title, 'Inputs — Rack2');

    final suffixed = IoTagLabel.of(io('Local:1:I1', 'AB:5069_IB16:I1:0'));
    expect(suffixed, isNotNull);
    expect(suffixed!.kind, 'I');
  });

  test('ordinary tags are left alone', () {
    expect(IoTagLabel.of(io('Line_Speed', 'REAL')), isNull);
    expect(IoTagLabel.of(io('Program:Main', 'X')), isNull);
    expect(IoTagLabel.of(io('Mix_Timer', 'TIMER')), isNull);
  });

  test('sorting: inputs, outputs, config; local before remote', () {
    final labels = [
      IoTagLabel.of(io('Local:2:C', 'AB:1734_DI8:C:0'))!,
      IoTagLabel.of(io('Rack2:1:I', 'AB:1794_IB16:I:0'))!,
      IoTagLabel.of(io('Local:3:I', 'AB:1734_DI8:I:0'))!,
      IoTagLabel.of(io('Local:1:O', 'AB:Embedded_DiscreteIO:O:0'))!,
      IoTagLabel.of(io('Local:1:I', 'AB:Embedded_DiscreteIO:I:0'))!,
    ]..sort((a, b) => a.compareTo(b));
    expect(labels.map((l) => l.title), [
      'Inputs — slot 1',
      'Inputs — slot 3',
      'Inputs — Rack2 slot 1',
      'Outputs — slot 1',
      'Module config — slot 2',
    ]);
  });
}
