import 'dart:async';
import 'dart:io';

import 'package:eip_client/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/state/app_state.dart';
import 'package:plc_dashboard/state/tag_cache.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// A [TagCacheStore] that remembers the writes and deletes AppState
/// fires and forgets, so a test waits for the disk work itself instead
/// of sleeping and hoping it finished (it does not on a loaded machine).
class _TrackedTagCache extends TagCacheStore {
  _TrackedTagCache({super.rootPathProvider});

  final List<Future<void>> _pending = [];

  @override
  Future<void> write(
    String profileId,
    String plcId,
    List<TagInfo> tags, {
    String protocol = 'eip',
  }) => _track(super.write(profileId, plcId, tags, protocol: protocol));

  @override
  Future<void> deleteProfile(String profileId) =>
      _track(super.deleteProfile(profileId));

  Future<void> _track(Future<void> work) {
    _pending.add(work);
    return work;
  }

  /// Completes once every write and delete started so far has landed.
  Future<void> idle() async {
    while (_pending.isNotEmpty) {
      final batch = List.of(_pending);
      _pending.clear();
      await Future.wait(batch);
    }
  }
}

/// A controller that never answers — "every PLC down" without a real
/// socket to a real address, which could be slow or even answer.
class _DownDriver extends PlcDriver {
  static const _noRoute = SocketException('no route to host');

  @override
  Future<void> connect() async => throw _noRoute;

  @override
  Future<void> disconnect() async {}

  @override
  bool get isConnected => false;

  @override
  Future<PlcValue> read(String address) async => throw _noRoute;

  @override
  Future<void> write(String address, Object value) async => throw _noRoute;

  @override
  Future<List<TagInfo>> browse() async => throw _noRoute;
}

/// Completes once [condition] holds, re-checked on every AppState
/// notification (each poll cycle notifies) — the moment the state is
/// there, not after a guessed delay. The test timeout is the failsafe.
Future<void> until(AppState state, bool Function() condition) async {
  if (condition()) return;
  final reached = Completer<void>();
  void check() {
    if (!reached.isCompleted && condition()) reached.complete();
  }

  state.addListener(check);
  try {
    await reached.future;
  } finally {
    state.removeListener(check);
  }
}

/// The tag cache through AppState: connect saves the browse, opening
/// the equipment later works without the PLC, and a live browse
/// replaces the cache once the PLC answers.
void main() {
  late Directory temp;
  late _TrackedTagCache store;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    temp = Directory.systemTemp.createTempSync('offline_open_test');
    store = _TrackedTagCache(rootPathProvider: () async => temp.path);
  });

  tearDown(() {
    try {
      temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  EquipmentProfile eipProfile() => EquipmentProfile(
    id: 'mill',
    name: 'Mill',
    plcs: [PlcConnection(id: 'p1', name: 'Main', host: '10.0.0.9')],
  );

  test('connect on a real EIP profile writes the cache', () async {
    final state = AppState(tagCache: store);
    await state.load();
    state.profiles.add(eipProfile());
    state.debugDriverFactory = (profile, plc) =>
        SimulatorDriver(variant: SimulatorVariant.line);

    expect(await state.connect(state.profiles.last), isTrue);
    // The browse ran live (no cache existed) and was saved.
    expect(state.tagsFromCache('p1'), isFalse);
    expect(state.tagsByPlc['p1'], isNotEmpty);
    // The write is fire-and-forget — wait for the write itself.
    await store.idle();
    expect(await store.exists('mill', 'p1'), isTrue);
    await state.disconnect();
  });

  test('openEquipment serves the cache with every PLC down', () async {
    await store.write('mill', 'p1', [
      TagInfo(
        name: 'Part_Count',
        typeName: 'DINT',
        members: TagInfo.bitChildren('Part_Count', 'DINT'),
      ),
      const TagInfo(name: 'Push_Button', typeName: 'BOOL'),
    ]);

    final state = AppState(tagCache: store);
    await state.load();
    state.profiles.add(eipProfile());
    // The PLC never answers: connect() would fail, but openEquipment
    // still opens with the cached list.
    state.debugDriverFactory = (profile, plc) => _DownDriver();
    await state.openEquipment(state.profiles.last);

    expect(state.active, isNotNull);
    expect(state.plcLink['p1'], isFalse);
    expect(state.tagsFromCache('p1'), isTrue);
    expect(state.tagsByPlc['p1']!.map((t) => t.name), [
      'Part_Count',
      'Push_Button',
    ]);
    expect(state.tagCacheTimes['p1'], isNotNull);

    await state.disconnect();
    expect(state.tagsFromCache('p1'), isFalse);
  });

  test('the PLC coming online replaces the cache with a live browse', () async {
    await store.write('mill', 'p1', [
      const TagInfo(name: 'Stale_Tag', typeName: 'BOOL'),
    ]);

    final state = AppState(tagCache: store);
    await state.load();
    state.profiles.add(eipProfile());
    state.debugDriverFactory = (profile, plc) =>
        SimulatorDriver(variant: SimulatorVariant.line);

    await state.openEquipment(state.profiles.last);
    expect(state.tagsFromCache('p1'), isTrue);
    expect(state.tagsByPlc['p1']!.single.name, 'Stale_Tag');

    // The simulator "PLC" answers the first poll cycle; _onSample then
    // triggers the live browse that replaces the stale cache.
    await until(state, () => !state.tagsFromCache('p1'));

    expect(state.tagsByPlc['p1']!.map((t) => t.name), contains('Push_Button'));
    // And the cache file now holds the fresh browse.
    await store.idle();
    final cached = await store.read('mill', 'p1');
    expect(cached!.tags.map((t) => t.name), contains('Push_Button'));

    await state.disconnect();
  });

  test('deleting the profile deletes its cache directory', () async {
    await store.write('mill', 'p1', [
      const TagInfo(name: 'T', typeName: 'BOOL'),
    ]);
    final state = AppState(tagCache: store);
    await state.load();
    final profile = eipProfile();
    state.profiles.add(profile);

    await state.deleteProfile(profile);
    await store.idle();
    expect(await store.exists('mill', 'p1'), isFalse);
  });
}
