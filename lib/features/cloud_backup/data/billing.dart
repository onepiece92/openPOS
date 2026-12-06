import 'dart:async';

import 'package:in_app_purchase_platform_interface/in_app_purchase_platform_interface.dart';
import 'package:in_app_purchase_storekit/in_app_purchase_storekit.dart';
import 'package:in_app_purchase_storekit/store_kit_2_wrappers.dart';

import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';

/// Store billing for the Cloud backup subscription.
abstract class BillingService {
  /// The plans with the store's own prices; empty when the store is not
  /// available.
  Future<List<Plan>> loadPlans();

  /// Starts a purchase tied to [userId] (StoreKit `appAccountToken`).
  Future<void> buy(Plan p, {required String userId});

  Future<void> restorePurchases();

  /// The newest verified transaction for a Cloud backup product among the
  /// device's current entitlements (`Transaction.currentEntitlements`), or
  /// null.
  Future<PurchaseEvent?> latestEntitlement();

  /// Purchases, restores and `Transaction.updates`, as the store reports
  /// them.
  Stream<PurchaseEvent> get purchases;

  void dispose();
}

/// StoreKit 2 through `in_app_purchase_storekit` (the iOS implementation
/// of `in_app_purchase`, used directly so no Google Play Billing library
/// reaches an Android build). Created only when the user opens the
/// subscribe step, never at app start.
class StoreKitBilling implements BillingService {
  StoreKitBilling() {
    if (!_registered) {
      InAppPurchaseStoreKitPlatform.registerPlatform();
      _registered = true;
    }
    _iap = InAppPurchasePlatform.instance;
    _sub = _iap.purchaseStream.listen(_onUpdates);
  }

  static bool _registered = false;
  late final InAppPurchasePlatform _iap;
  late final StreamSubscription<List<PurchaseDetails>> _sub;
  final _out = StreamController<PurchaseEvent>.broadcast();

  @override
  Stream<PurchaseEvent> get purchases => _out.stream;

  @override
  Future<List<Plan>> loadPlans() async {
    if (!await _iap.isAvailable()) return const [];
    final res = await _iap.queryProductDetails(CloudConfig.productIds);
    final plans = [
      for (final p in res.productDetails)
        Plan(
          productId: p.id,
          title: p.title,
          price: p.price,
          yearly: p.id == CloudConfig.yearlyProductId,
          handle: p,
        ),
    ]..sort((a, b) => (a.yearly ? 1 : 0) - (b.yearly ? 1 : 0));
    return plans;
  }

  @override
  Future<void> buy(Plan p, {required String userId}) async {
    await _iap.buyNonConsumable(
        purchaseParam: PurchaseParam(
            productDetails: p.handle! as ProductDetails,
            applicationUserName: userId));
  }

  @override
  Future<void> restorePurchases() => _iap.restorePurchases();

  @override
  Future<PurchaseEvent?> latestEntitlement() async {
    final mine = [
      for (final t in await SK2Transaction.currentEntitlements())
        if (CloudConfig.productIds.contains(t.productId) &&
            (t.receiptData ?? '').isNotEmpty)
          t,
    ]..sort((a, b) => b.purchaseDate.compareTo(a.purchaseDate));
    if (mine.isEmpty) return null;
    // signedRenewalInfo is not exposed by in_app_purchase_storekit 0.4.17,
    // so `renewal` stays empty until a small native addition provides it.
    return PurchaseEvent(mine.first.productId, mine.first.receiptData!);
  }

  Future<void> _onUpdates(List<PurchaseDetails> list) async {
    for (final p in list) {
      switch (p.status) {
        case PurchaseStatus.purchased:
        case PurchaseStatus.restored:
          if (CloudConfig.productIds.contains(p.productID)) {
            _out.add(PurchaseEvent(
                p.productID, p.verificationData.serverVerificationData));
          }
        case PurchaseStatus.error:
          _out.add(PurchaseEvent(p.productID, '',
              error: p.error?.message ?? 'The purchase did not go through.'));
        case PurchaseStatus.pending:
        case PurchaseStatus.canceled:
          // No purchase and no error: the plan buttons come back. A
          // pending one (Ask to Buy) waits for approval, and the screen
          // says so.
          if (CloudConfig.productIds.contains(p.productID)) {
            _out.add(PurchaseEvent(p.productID, '',
                notBought: true, pending: p.status == PurchaseStatus.pending));
          }
      }
      if (p.pendingCompletePurchase) await _iap.completePurchase(p);
    }
  }

  @override
  void dispose() {
    _sub.cancel();
    _out.close();
  }
}
