/// Thin, testable seam over the platform in-app purchase store.
///
/// [ProUnlock] talks only to this interface; the real StoreKit/Play
/// implementation lives in `iap_store_real.dart` (mobile) and a stub in
/// `iap_store_stub.dart` keeps the web build compiling — mirroring the
/// `driver_factory_io/stub` pattern used for PLC transports.
library;

/// One event from the platform purchase stream, reduced to what the
/// unlock logic needs.
enum IapEventKind { pending, purchased, restored, canceled, error }

class IapEvent {
  const IapEvent(this.kind, {this.productId = '', this.message});

  final IapEventKind kind;
  final String productId;

  /// User-presentable error text (only for [IapEventKind.error]).
  final String? message;
}

abstract class IapStore {
  /// False on platforms with no store at all (web build).
  bool get supported;

  /// Purchase updates. Implementations must complete/acknowledge
  /// transactions themselves before emitting the event.
  Stream<IapEvent> get events;

  /// True when the store is reachable and the user can make payments.
  Future<bool> isAvailable();

  /// Localized price string for [productId] ("$59.99"), or null when the
  /// product is not found (typical until it is approved in App Store
  /// Connect).
  Future<String?> loadPrice(String productId);

  /// Starts the purchase flow. Outcome arrives via [events].
  Future<void> buy(String productId);

  /// Replays previous purchases. Outcome arrives via [events]
  /// as [IapEventKind.restored] (or nothing when there is none).
  Future<void> restore();

  void dispose() {}
}
