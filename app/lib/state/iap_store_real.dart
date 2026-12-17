/// Mobile implementation of [IapStore] on top of the `in_app_purchase`
/// federated plugin (StoreKit on iOS, Play Billing on Android).
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:in_app_purchase/in_app_purchase.dart';

import 'iap_store.dart';
import 'iap_store_stub.dart' as stub;

/// Widget tests have no platform channels — hand them the inert stub so
/// constructing AppState never touches StoreKit/Play Billing. Tests of
/// the purchase logic inject a fake store explicitly.
IapStore createIapStore() => Platform.environment.containsKey('FLUTTER_TEST')
    ? stub.createIapStore()
    : PlatformIapStore();

class PlatformIapStore implements IapStore {
  PlatformIapStore({InAppPurchase? plugin})
    : _plugin = plugin ?? InAppPurchase.instance {
    _subscription = _plugin.purchaseStream.listen(
      _onPurchases,
      // A dead stream must not kill the app; surface as a store error.
      onError: (Object error) =>
          _events.add(IapEvent(IapEventKind.error, message: '$error')),
    );
  }

  final InAppPurchase _plugin;
  final _events = StreamController<IapEvent>.broadcast();
  StreamSubscription<List<PurchaseDetails>>? _subscription;
  final Map<String, ProductDetails> _products = {};

  @override
  bool get supported => true;

  @override
  Stream<IapEvent> get events => _events.stream;

  @override
  Future<bool> isAvailable() => _plugin.isAvailable();

  @override
  Future<String?> loadPrice(String productId) async {
    final response = await _plugin.queryProductDetails({productId});
    // A transport/store failure throws; an empty result below means the
    // store answered but does not (yet) serve this product.
    if (response.error != null) {
      throw StateError('Store query failed: ${response.error!.message}');
    }
    if (response.productDetails.isEmpty) {
      debugPrint(
        'IAP: store answered but has no product '
        '(not found: ${response.notFoundIDs})',
      );
      return null;
    }
    final details = response.productDetails.first;
    _products[details.id] = details;
    return details.price;
  }

  @override
  Future<void> buy(String productId) async {
    var details = _products[productId];
    if (details == null) {
      await loadPrice(productId);
      details = _products[productId];
    }
    if (details == null) {
      _events.add(
        const IapEvent(
          IapEventKind.error,
          message:
              'The purchase is not available right now. '
              'Check your connection and try again.',
        ),
      );
      return;
    }
    await _plugin.buyNonConsumable(
      purchaseParam: PurchaseParam(productDetails: details),
    );
  }

  @override
  Future<void> restore() => _plugin.restorePurchases();

  Future<void> _onPurchases(List<PurchaseDetails> purchases) async {
    for (final purchase in purchases) {
      switch (purchase.status) {
        case PurchaseStatus.pending:
          _events.add(
            IapEvent(IapEventKind.pending, productId: purchase.productID),
          );
        case PurchaseStatus.purchased:
        case PurchaseStatus.restored:
          // Finish the transaction first: an unacknowledged purchase is
          // refunded by the store after a few days.
          if (purchase.pendingCompletePurchase) {
            await _plugin.completePurchase(purchase);
          }
          _events.add(
            IapEvent(
              purchase.status == PurchaseStatus.restored
                  ? IapEventKind.restored
                  : IapEventKind.purchased,
              productId: purchase.productID,
            ),
          );
        case PurchaseStatus.canceled:
          _events.add(
            IapEvent(IapEventKind.canceled, productId: purchase.productID),
          );
        case PurchaseStatus.error:
          _events.add(
            IapEvent(
              IapEventKind.error,
              productId: purchase.productID,
              message:
                  purchase.error?.message ?? 'The purchase did not complete.',
            ),
          );
      }
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _events.close();
  }
}
