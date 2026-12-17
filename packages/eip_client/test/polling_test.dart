import 'dart:async';

import 'package:eip_client/eip_client.dart';
import 'package:test/test.dart';

/// Driver stub whose connectivity can be toggled to exercise reconnects.
class FlakyDriver extends PlcDriver {
  bool connected = false;
  bool failConnect = false;
  int connectCalls = 0;

  @override
  Future<void> connect() async {
    connectCalls++;
    if (failConnect) throw EipError('no route to PLC');
    connected = true;
  }

  @override
  Future<void> disconnect() async => connected = false;

  @override
  bool get isConnected => connected;

  @override
  Future<PlcValue> read(String address) async {
    if (!connected) throw EipError('not connected');
    return PlcValue(
        address: address, typeName: 'DINT', value: 42, raw: const []);
  }

  @override
  Future<void> write(String address, Object value) async {}

  @override
  Future<List<TagInfo>> browse() async => [];
}

void main() {
  test('emits samples with values on a healthy connection', () async {
    final driver = FlakyDriver();
    final poller =
        TagPoller(driver, interval: const Duration(milliseconds: 10));
    poller.addTags(['A', 'B']);
    final first = poller.stream.first;
    poller.start();
    final sample = await first.timeout(const Duration(seconds: 2));
    await poller.dispose();
    expect(sample.connected, true);
    expect(sample.values.keys.toSet(), {'A', 'B'});
    expect(sample.values['A']!.value, 42);
  });

  test('reports failed cycles and recovers when the PLC returns', () async {
    final driver = FlakyDriver()..failConnect = true;
    final poller =
        TagPoller(driver, interval: const Duration(milliseconds: 10));
    poller.addTag('A');
    final samples = <PollSample>[];
    final gotRecovery = Completer<void>();
    final sub = poller.stream.listen((s) {
      samples.add(s);
      if (samples.length == 3) driver.failConnect = false;
      if (s.connected && !gotRecovery.isCompleted) {
        gotRecovery.complete();
      }
    });
    poller.start();
    await gotRecovery.future.timeout(const Duration(seconds: 2));
    await poller.dispose();
    await sub.cancel();
    expect(samples.first.connected, false);
    expect(samples.first.connectionError, isA<EipError>());
    expect(samples.last.connected, true);
    expect(driver.connectCalls, greaterThan(1));
  });

  test('an empty tag set still probes the connection', () async {
    // An equipment opened offline may have nothing to poll yet — the
    // cycle must still connect and emit, or the link would never come
    // up and the tag list would never be browsed.
    final driver = FlakyDriver();
    final poller =
        TagPoller(driver, interval: const Duration(milliseconds: 10));
    final first = poller.stream.first;
    poller.start();
    final sample = await first.timeout(const Duration(seconds: 2));
    await poller.dispose();
    expect(sample.connected, true);
    expect(sample.entries, isEmpty);
    expect(driver.connectCalls, greaterThan(0));
  });

  test('stop halts the loop', () async {
    final driver = FlakyDriver();
    final poller = TagPoller(driver, interval: const Duration(milliseconds: 5));
    poller.addTag('A');
    poller.start();
    await poller.stream.first.timeout(const Duration(seconds: 2));
    await poller.stop();
    final countAtStop = driver.connectCalls;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(driver.connectCalls, countAtStop);
    await poller.dispose();
  });
}
