import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;

import 'package:pos_app/features/cloud_backup/data/billing.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';
import 'package:pos_app/features/cloud_backup/data/supabase_lite.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';

/// Restore purchases found no Cloud backup subscription on the device's
/// Apple Account.
const kCloudNoSubscriptionFound =
    'No active subscription found for this Apple Account.';

/// The outcome of one verify-purchase call: null message = verified.
typedef VerifyResult = ({bool ok, String? message});

/// Keeps the server's view of the subscription current from the device.
/// The 1.3.0 backend has no App Store Server API key, so the app is the
/// fallback for renewals the server missed: while Cloud backup is on and
/// someone is signed in it sends the newest verified StoreKit 2
/// transaction to `verify-purchase`
///  * at app start, at most once a day;
///  * on every `Transaction.updates` event (purchase, renewal, restore);
///  * on Restore purchases.
/// Exists only behind the Cloud backup entry point (iOS, feature on); the
/// store is touched only once someone is signed in.
class CloudPurchaseSync {
  CloudPurchaseSync({
    required this.api,
    required this.billingFactory,
    required this.lastVerifiedAt,
    required this.markVerified,
    this.status,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final SupabaseLite api;
  final BillingService Function() billingFactory;
  final DateTime? Function() lastVerifiedAt;
  final Future<void> Function(DateTime at) markVerified;
  final CloudStatusCache? status;
  final DateTime Function() _now;

  BillingService? _billing;
  StreamSubscription<PurchaseEvent>? _updates;
  final _results = StreamController<VerifyResult>.broadcast();

  /// Every verify-purchase outcome (the controller refreshes on success).
  Stream<VerifyResult> get results => _results.stream;

  final _notBought = StreamController<bool>.broadcast();

  /// The store ended a purchase without one and without an error:
  /// nothing was verified. True when it waits for approval (Ask to Buy),
  /// false when the user cancelled.
  Stream<bool> get notBought => _notBought.stream;

  /// The store, made on first use.
  BillingService get billing {
    final b = _billing ??= billingFactory();
    _updates ??= b.purchases.listen(_onUpdate);
    return b;
  }

  bool get _signedIn => api.session != null;

  /// App start (and after a sign-in): when signed in, listen for updates
  /// and send the current subscription unless that was done in the last
  /// day.
  Future<void> start() async {
    if (!_signedIn) await api.loadSession();
    if (!_signedIn) return;
    billing; // listens to Transaction.updates from now on
    final last = lastVerifiedAt();
    final now = _now();
    if (last != null &&
        !last.isAfter(now) &&
        now.difference(last) < const Duration(days: 1)) {
      return;
    }
    await sendLatest();
  }

  /// Sends the newest entitlement, if any. Never throws.
  Future<void> sendLatest() async {
    try {
      final e = await billing.latestEntitlement();
      if (e != null) await verify(e);
    } catch (e) {
      debugPrint('Cloud backup: entitlement check failed (${e.runtimeType})');
    }
  }

  /// Restore purchases: asks the store again and sends what it has. When
  /// the store has no Cloud backup subscription for this Apple Account,
  /// says so ([kCloudNoSubscriptionFound]) on [results].
  /// [storeAnswered]: called once the store's own part is over (its
  /// restore, and any sign-in it asked for); the entitlement lookup and
  /// the server check follow.
  Future<void> restore({void Function()? storeAnswered}) async {
    await billing.restorePurchases();
    storeAnswered?.call();
    final PurchaseEvent? e;
    try {
      e = await billing.latestEntitlement();
    } catch (x) {
      debugPrint('Cloud backup: entitlement check failed (${x.runtimeType})');
      return _results.add((ok: false, message: null));
    }
    if (e == null) {
      return _results.add((ok: false, message: kCloudNoSubscriptionFound));
    }
    await verify(e);
  }

  Future<void> _onUpdate(PurchaseEvent e) async {
    if (e.notBought) return _notBought.add(e.pending);
    if (e.error != null) {
      return _results.add((ok: false, message: e.error));
    }
    if (!_signedIn) return;
    await verify(e);
  }

  /// One verify-purchase call. Reports the outcome on [results].
  Future<void> verify(PurchaseEvent e) async {
    try {
      final r = await api.invoke('verify-purchase', {
        'platform': 'apple',
        'product_id': e.productId,
        'receipt': e.receipt,
        if (e.renewal != null) 'renewal': e.renewal,
      });
      if (r['access'] case final String a) await status?.setAccess(a);
      await markVerified(_now());
      _results.add((ok: true, message: null));
    } on CloudApiException catch (x) {
      _results.add((
        ok: false,
        message: x.code == 'linked_elsewhere' || x.code == 'account_mismatch'
            ? x.message
            : null,
      ));
    } catch (_) {
      _results.add((ok: false, message: null));
    }
  }

  void dispose() {
    _updates?.cancel();
    _billing?.dispose();
    _results.close();
    _notBought.close();
  }
}
