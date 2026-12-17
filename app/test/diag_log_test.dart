import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/state/diag_log.dart';

void main() {
  setUp(DiagLog.instance.clear);

  test('keeps only the newest entries once capacity is exceeded', () {
    for (var i = 0; i < DiagLog.capacity + 10; i++) {
      DiagLog.instance.add('t', 'line $i');
    }
    final entries = DiagLog.instance.entries;
    expect(entries.length, DiagLog.capacity);
    expect(entries.first.message, 'line 10');
    expect(entries.last.message, 'line ${DiagLog.capacity + 9}');
  });

  test('export renders the header and lines oldest first', () {
    DiagLog.instance.add('conn', '192.168.1.10 (eip) connected, 42 tags');
    DiagLog.instance.add('write', 'OK 192.168.1.10: Motor <= true in 12 ms');
    final text = DiagLog.instance.export(header: 'LineKeeper diagnostics');
    final lines = text.trim().split('\n');
    expect(lines[0], 'LineKeeper diagnostics');
    expect(lines[1], '---');
    expect(lines[2], contains('[conn] 192.168.1.10 (eip) connected, 42 tags'));
    expect(lines[3], contains('[write] OK 192.168.1.10: Motor <= true'));
  });

  test('export without a header is just the journal lines', () {
    DiagLog.instance.add('scan', 'network scan started');
    final text = DiagLog.instance.export();
    expect(text.trim().split('\n'), hasLength(1));
    expect(text, contains('[scan] network scan started'));
  });
}
