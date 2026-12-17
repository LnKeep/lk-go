/// LineKeeper Pro entitlement: a one-time non-consumable purchase that
/// gates tag writes and machine history on real controllers. The demo
/// line keeps every Pro feature free (see AppState.writesRequirePro and
/// AppState.historyRequiresPro).
///
/// The store outcome is the source of truth; the entitlement is cached
/// in preferences so an offline launch keeps the unlock.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'iap_store.dart';
import 'iap_store_stub.dart' if (dart.library.io) 'iap_store_real.dart';

class ProUnlock extends ChangeNotifier {
  ProUnlock({
    IapStore? store,
    SharedPreferencesAsync? preferences,
    this.restoreTimeout = const Duration(seconds: 5),
  }) : _store = store ?? createIapStore(),
       _preferences = preferences ?? SharedPreferencesAsync();

  /// How long a restore waits for the store to replay purchases before
  /// reporting "nothing found". Shortened in tests.
  final Duration restoreTimeout;

  /// Product ID of the non-consumable. Must match the store record exactly.
  /// Google Play forbids uppercase in product IDs, so the two stores use
  /// different spellings of the same product.
  ///
  /// The product launched as "Write Unlock" and was renamed to "Pro" in
  /// the store consoles only — product IDs are immutable, and keeping
  /// them is what makes every Write Unlock buyer a Pro owner for free.
  static const appStoreProductId = 'net.linekeeper.plcDashboard.writeUnlock';
  static const playStoreProductId = 'net.linekeeper.plc_dashboard.write_unlock';

  static String get productId => defaultTargetPlatform == TargetPlatform.android
      ? playStoreProductId
      : appStoreProductId;

  /// Sentence-initial store name for user-facing messages.
  static String get _storeName =>
      defaultTargetPlatform == TargetPlatform.android
      ? 'Google Play'
      : 'The App Store';

  /// Historical name — the key existing buyers' entitlement is cached
  /// under. Never change it.
  static const _ownedKey = 'writeUnlock.owned.v1';

  final IapStore _store;
  final SharedPreferencesAsync _preferences;
  StreamSubscription<IapEvent>? _subscription;

  bool _unlocked = false;
  bool _busy = false;
  bool _storeReady = false;
  bool _restoreFoundNothing = false;
  String? _price;
  String? _error;

  /// True when this platform has a store at all (false on web).
  bool get supported => _store.supported;

  /// True when Pro (writes + history on real PLCs) is paid for.
  bool get unlocked => _unlocked;

  /// True while a purchase or restore is in flight.
  bool get busy => _busy;

  /// True when the store answered and the product can be bought.
  bool get storeReady => _storeReady;

  /// Localized price ("$59.99"); null until the store answers.
  String? get price => _price;

  /// User-presentable error from the last purchase/restore attempt.
  String? get error => _error;

  /// True right after a restore that found no previous purchase.
  bool get restoreFoundNothing => _restoreFoundNothing;

  Future<void> init() async {
    _unlocked = await _preferences.getBool(_ownedKey) ?? false;
    notifyListeners();
    if (!_store.supported) return;
    _subscription = _store.events.listen(_onEvent);
    try {
      if (await _store.isAvailable()) {
        _price = await _store.loadPrice(productId);
        _storeReady = _price != null;
      }
    } catch (_) {
      // Store unreachable — the paywall shows a retry-later message.
    }
    notifyListeners();
  }

  Future<void> buy() async {
    if (_busy || _unlocked) return;
    _begin();
    if (!_storeReady) {
      // One retry: the product may not have been loaded yet (offline at
      // launch, or the store record only just went live).
      try {
        _price = await _store.loadPrice(productId);
        _storeReady = _price != null;
      } catch (_) {
        _fail(
          '$_storeName is not reachable right now. '
          'Check your connection and try again.',
        );
        return;
      }
      if (!_storeReady) {
        _fail(
          '$_storeName has not published this purchase yet — '
          'a new product can take up to a day to appear. '
          'Please try again later.',
        );
        return;
      }
    }
    try {
      await _store.buy(productId);
      // Outcome arrives via _onEvent; busy clears there.
    } catch (error) {
      _fail('Purchase failed: $error');
    }
  }

  Future<void> restore() async {
    if (_busy || _unlocked) return;
    _begin();
    try {
      await _store.restore();
      // StoreKit replays owned transactions through the purchase stream;
      // when nothing arrives shortly, tell the user instead of spinning.
      await Future<void>.delayed(restoreTimeout);
      if (_busy && !_unlocked) {
        _busy = false;
        _restoreFoundNothing = true;
        notifyListeners();
      }
    } catch (error) {
      _fail('Restore failed: $error');
    }
  }

  void _begin() {
    _busy = true;
    _error = null;
    _restoreFoundNothing = false;
    notifyListeners();
  }

  void _fail(String message) {
    _busy = false;
    _error = message;
    notifyListeners();
  }

  Future<void> _onEvent(IapEvent event) async {
    switch (event.kind) {
      case IapEventKind.pending:
        _busy = true;
      case IapEventKind.purchased || IapEventKind.restored:
        if (event.productId == productId || event.productId.isEmpty) {
          _unlocked = true;
          _busy = false;
          _error = null;
          await _preferences.setBool(_ownedKey, true);
        }
      case IapEventKind.canceled:
        _busy = false;
      case IapEventKind.error:
        _busy = false;
        _error = event.message ?? 'The purchase did not complete.';
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _store.dispose();
    super.dispose();
  }
}
