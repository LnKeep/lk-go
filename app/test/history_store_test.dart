import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/state/history_store.dart';

void main() {
  late Directory temp;
  late HistoryStore store;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('history_store_test');
    store = HistoryStore(rootPathProvider: () async => temp.path);
  });

  tearDown(() {
    try {
      temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  File logFile() => File('${temp.path}/history/prof/plc1.jsonl');

  HistoryRecord change(String tag, Object value, int minute) => HistoryRecord(
    time: DateTime.utc(2026, 8, 6, 12, minute),
    tag: tag,
    value: value,
  );

  test('append creates a header and read groups per tag', () async {
    await store.append('prof', 'plc1', [
      change('Speed', 42.5, 0),
      HistoryRecord(
        time: DateTime.utc(2026, 8, 6, 12, 1),
        tag: 'Running',
        value: true,
        sessionFirst: true,
      ),
      HistoryRecord(time: DateTime.utc(2026, 8, 6, 12, 2), marker: 'gap'),
      change('Speed', 43.5, 3),
    ]);

    final lines = logFile().readAsLinesSync();
    expect(lines.first, contains('"linekeeper-history"'));
    expect(lines, hasLength(5));

    final grouped = await store.readAll('prof', 'plc1');
    expect(grouped['Speed']!.map((r) => r.value), [42.5, 43.5]);
    expect(grouped['Running']!.single.sessionFirst, isTrue);
    expect(grouped[HistoryStore.markerKey]!.single.marker, 'gap');
    // Timestamps come back in local time.
    expect(grouped['Speed']!.first.time.isUtc, isFalse);
  });

  test('append returns the file size and grows it', () async {
    final first = await store.append('prof', 'plc1', [change('Speed', 1, 0)]);
    expect(first, greaterThan(0));
    final second = await store.append('prof', 'plc1', [change('Speed', 2, 1)]);
    expect(second, greaterThan(first));
  });

  test('a crash-truncated tail and foreign lines are skipped', () async {
    await store.append('prof', 'plc1', [change('Speed', 1, 0)]);
    logFile().writeAsStringSync(
      '{"t":"2026-08-06T12:01:00.000Z","g":"Speed","v"',
      mode: FileMode.append,
    );
    logFile().writeAsStringSync('\nnot json at all\n', mode: FileMode.append);

    final grouped = await store.readAll('prof', 'plc1');
    expect(grouped['Speed'], hasLength(1));
  });

  test('missing file reads as an empty map', () async {
    expect(await store.readAll('prof', 'nope'), isEmpty);
  });

  test('compact keeps the newest records per tag and markers', () async {
    final records = <HistoryRecord>[
      for (var i = 0; i < 600; i++)
        HistoryRecord(
          time: DateTime.utc(2026, 8, 6).add(Duration(minutes: i)),
          tag: 'Count',
          value: i,
        ),
      for (var i = 0; i < 60; i++)
        HistoryRecord(
          time: DateTime.utc(2026, 8, 7).add(Duration(minutes: i)),
          marker: 'gap',
        ),
      change('Speed', 5.0, 0),
    ];
    await store.append('prof', 'plc1', records);
    await store.compact('prof', 'plc1');

    final grouped = await store.readAll('prof', 'plc1');
    expect(grouped['Count'], hasLength(500));
    expect(grouped['Count']!.first.value, 100); // oldest 100 dropped
    expect(grouped['Count']!.last.value, 599);
    expect(grouped[HistoryStore.markerKey], hasLength(50));
    expect(grouped['Speed'], hasLength(1));
    // Rewritten file keeps its header and no tmp file is left behind.
    expect(logFile().readAsLinesSync().first, contains('"linekeeper-history"'));
    expect(File('${logFile().path}.tmp').existsSync(), isFalse);
  });

  test('snapshot round trip', () async {
    expect(await store.snapshotExists('prof', 'plc1'), isFalse);
    await store.writeSnapshot(
      'prof',
      'plc1',
      SnapshotDoc(
        savedAt: DateTime.utc(2026, 8, 6, 9),
        plcName: 'Line PLC',
        protocol: 'eip',
        truncated: true,
        entries: const [
          SnapshotEntry(tag: 'Speed', typeName: 'REAL', value: 42.5),
          SnapshotEntry(tag: 'Code', typeName: 'STRING', value: 'A-17'),
        ],
      ),
    );

    expect(await store.snapshotExists('prof', 'plc1'), isTrue);
    final doc = await store.readSnapshot('prof', 'plc1');
    expect(doc!.plcName, 'Line PLC');
    expect(doc.truncated, isTrue);
    expect(doc.entries.map((e) => e.tag), ['Speed', 'Code']);
    expect(doc.entries.first.value, 42.5);
    expect(doc.savedAt.isUtc, isFalse);
  });

  test('garbage snapshot self-heals: null and the file is removed', () async {
    await store.writeSnapshot(
      'prof',
      'plc1',
      SnapshotDoc(
        savedAt: DateTime.now(),
        plcName: 'x',
        protocol: 'eip',
        truncated: false,
        entries: const [],
      ),
    );
    final file = File('${temp.path}/history/prof/plc1.snap.json.gz');
    file.writeAsBytesSync([1, 2, 3]);

    expect(await store.readSnapshot('prof', 'plc1'), isNull);
    expect(file.existsSync(), isFalse);
  });

  test('a newer snapshot version reads as null but keeps the file', () async {
    await store.writeSnapshot(
      'prof',
      'plc1',
      SnapshotDoc(
        savedAt: DateTime.now(),
        plcName: 'x',
        protocol: 'eip',
        truncated: false,
        entries: const [],
      ),
    );
    final file = File('${temp.path}/history/prof/plc1.snap.json.gz');
    final json = utf8
        .decode(gzip.decode(file.readAsBytesSync()))
        .replaceFirst('"version":1', '"version":99');
    file.writeAsBytesSync(gzip.encode(utf8.encode(json)));

    expect(await store.readSnapshot('prof', 'plc1'), isNull);
    expect(file.existsSync(), isTrue);
  });

  test('delete removes log and snapshot; deleteProfile removes all', () async {
    await store.append('prof', 'plc1', [change('Speed', 1, 0)]);
    await store.writeSnapshot(
      'prof',
      'plc1',
      SnapshotDoc(
        savedAt: DateTime.now(),
        plcName: 'x',
        protocol: 'eip',
        truncated: false,
        entries: const [],
      ),
    );
    await store.append('prof', 'plc2', [change('Speed', 1, 0)]);

    await store.delete('prof', 'plc1');
    expect(await store.readAll('prof', 'plc1'), isEmpty);
    expect(await store.snapshotExists('prof', 'plc1'), isFalse);
    expect(await store.readAll('prof', 'plc2'), isNotEmpty);

    await store.deleteProfile('prof');
    expect(await store.readAll('prof', 'plc2'), isEmpty);
  });

  test('hostile ids cannot escape the history directory', () async {
    await store.append('../../evil', '../up', [change('Speed', 1, 0)]);
    expect(await store.readAll('../../evil', '../up'), isNotEmpty);
    expect(Directory('${temp.path}/history/.._.._evil').existsSync(), isTrue);
  });
}
