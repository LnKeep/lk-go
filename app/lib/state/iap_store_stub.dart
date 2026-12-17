/// Web build: there is no purchase store. Real PLC connections are also
/// unavailable on web, so the write gate is never reached — this stub
/// only keeps the build compiling.
library;

import 'iap_store.dart';

IapStore createIapStore() => _StubIapStore();

class _StubIapStore implements IapStore {
  @override
  bool get supported => false;

  @override
  Stream<IapEvent> get events => const Stream.empty();

  @override
  Future<bool> isAvailable() async => false;

  @override
  Future<String?> loadPrice(String productId) async => null;

  @override
  Future<void> buy(String productId) async {}

  @override
  Future<void> restore() async {}

  @override
  void dispose() {}
}
