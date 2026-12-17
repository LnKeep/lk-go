import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/state/history_recorder.dart';
import 'package:plc_dashboard/state/history_store.dart';

/// In-memory store: captures appends, reports a scripted file size.
class FakeHistoryStore extends HistoryStore {
  final List<HistoryRecord> appended = [];
  final List<String> appendedPlcs = [];
  int compactCalls = 0;
  int reportedSize = 100;

  @override
  Future<int> append(
    String profileId,
    String plcId,
    List<HistoryRecord> records,
  ) async {
    appended.addAll(records);
    appendedPlcs.add(plcId);
    return reportedSize;
  }

  @override
  Future<void> compact(
    String profileId,
    String plcId, {
    int perTagCap = 500,
    int markerCap = 50,
  }) async {
    compactCalls++;
  }
}

void main() {
  late FakeHistoryStore store;
  late HistoryRecorder recorder;

  DateTime t(int seconds) =>
      DateTime.utc(2026, 8, 6).add(Duration(seconds: seconds));

  setUp(() {
    store = FakeHistoryStore();
    recorder = HistoryRecorder(store, 'prof');
  });

  tearDown(() => recorder.dispose());

  Future<List<HistoryRecord>> drain() async {
    await recorder.flush();
    return store.appended;
  }

  test('first value per session is recorded, repeats are not', () async {
    recorder.setTracked({'plc/Speed': null});
    recorder.onValue('plc', 'Speed', 42, t(0));
    recorder.onValue('plc', 'Speed', 42, t(1));

    final records = await drain();
    expect(records, hasLength(1));
    expect(records.single.sessionFirst, isTrue);
    expect(records.single.value, 42);
    expect(store.appendedPlcs, ['plc']);
  });

  test('untracked keys and structure values are ignored', () async {
    recorder.setTracked({'plc/Speed': null});
    recorder.onValue('plc', 'Other', 1, t(0));
    recorder.onValue('plc', 'Speed', [1, 2], t(0));
    recorder.onValue('plc', 'Speed', {'a': 1}, t(0));

    expect(await drain(), isEmpty);
  });

  test('bool changes record immediately until they chatter', () async {
    recorder.setTracked({'plc/Run': null});
    // Flips one second apart: session-first + 20 immediate records,
    // then the guard kicks in and further flips coalesce.
    for (var i = 0; i < 30; i++) {
      recorder.onValue('plc', 'Run', i.isEven, t(i));
    }
    await recorder.flush();
    // 21 immediate + 1 coalesced pending materialized by the flush.
    expect(store.appended, hasLength(22));
    expect(store.appended.last.value, false); // newest state won
  });

  test('int changes are throttled to one record per window', () async {
    recorder.setTracked({'plc/Count': null});
    recorder.onValue('plc', 'Count', 1, t(0)); // session first
    recorder.onValue('plc', 'Count', 2, t(1)); // in throttle -> pending
    recorder.onValue('plc', 'Count', 3, t(2)); // newest pending wins
    recorder.onValue('plc', 'Count', 4, t(11)); // window passed -> records

    final records = await drain();
    expect(records.map((r) => r.value), [1, 4]);

    recorder.onValue('plc', 'Count', 5, t(12)); // pending again
    await recorder.flush();
    expect(store.appended.map((r) => r.value), [1, 4, 5]);
  });

  test('a value returning to the last record drops the pending one', () async {
    recorder.setTracked({'plc/Count': null});
    recorder.onValue('plc', 'Count', 1, t(0));
    recorder.onValue('plc', 'Count', 2, t(1)); // pending
    recorder.onValue('plc', 'Count', 1, t(2)); // back home

    final records = await drain();
    expect(records.map((r) => r.value), [1]);
  });

  test('doubles honor the configured deadband', () async {
    recorder.setTracked({'plc/Temp': 0.5});
    recorder.onValue('plc', 'Temp', 20.0, t(0));
    recorder.onValue('plc', 'Temp', 20.3, t(20)); // inside deadband
    recorder.onValue('plc', 'Temp', 20.6, t(40)); // outside -> records

    final records = await drain();
    expect(records.map((r) => r.value), [20.0, 20.6]);
  });

  test('doubles without a range fall back to an adaptive deadband', () async {
    recorder.setTracked({'plc/Flow': null});
    recorder.onValue('plc', 'Flow', 1000.0, t(0));
    recorder.onValue('plc', 'Flow', 1002.0, t(20)); // < 0.5% of 1000
    recorder.onValue('plc', 'Flow', 1010.0, t(40)); // >= 5.0 -> records

    final records = await drain();
    expect(records.map((r) => r.value), [1000.0, 1010.0]);
  });

  test('strings are truncated to the cap', () async {
    recorder.setTracked({'plc/Code': null});
    recorder.onValue('plc', 'Code', 'x' * 200, t(0));

    final records = await drain();
    expect(
      (records.single.value as String).length,
      HistoryRecorder.maxStringLength,
    );
  });

  test('link loss writes one gap marker per drop and flushes', () async {
    recorder.setTracked({'plc/Speed': null});
    recorder.onLinkDown('plc', t(0)); // never up -> nothing
    recorder.onValue('plc', 'Speed', 1, t(1));
    recorder.onLinkDown('plc', t(2));
    recorder.onLinkDown('plc', t(3)); // still down -> nothing
    await recorder.flush();

    expect(store.appended.map((r) => r.marker), [null, 'gap']);

    recorder.onValue('plc', 'Speed', 2, t(20));
    recorder.onLinkDown('plc', t(21));
    await recorder.flush();
    expect(store.appended.where((r) => r.isMarker), hasLength(2));
  });

  test('a full buffer flushes on its own', () async {
    recorder.setTracked({for (var i = 0; i < 200; i++) 'plc/T$i': null});
    for (var i = 0; i < 200; i++) {
      recorder.onValue('plc', 'T$i', i, t(i ~/ 10));
    }
    // The 200-record threshold fired without an explicit flush call.
    await Future<void>.delayed(Duration.zero);
    expect(store.appended, hasLength(200));
  });

  test('a large file triggers compaction after the append', () async {
    store.reportedSize = HistoryRecorder.compactThresholdBytes + 1;
    recorder.setTracked({'plc/Speed': null});
    recorder.onValue('plc', 'Speed', 1, t(0));
    await recorder.flush();

    expect(store.compactCalls, 1);
  });

  test('dispose flushes and stops accepting values', () async {
    recorder.setTracked({'plc/Speed': null});
    recorder.onValue('plc', 'Speed', 1, t(0));
    await recorder.dispose();
    expect(store.appended, hasLength(1));

    recorder.onValue('plc', 'Speed', 2, t(1));
    await recorder.flush();
    expect(store.appended, hasLength(1));
  });

  test('records flushed together arrive in time order', () async {
    recorder.setTracked({'plc/A': null, 'plc/B': null});
    recorder.onValue('plc', 'A', 1, t(0));
    recorder.onValue('plc', 'B', 1, t(1));
    recorder.onValue('plc', 'A', 2, t(2)); // pending, materializes late
    recorder.onValue('plc', 'B', 2, t(30));

    final records = await drain();
    final times = records.map((r) => r.time).toList();
    expect(times, List.of(times)..sort((a, b) => a.compareTo(b)));
  });
}
