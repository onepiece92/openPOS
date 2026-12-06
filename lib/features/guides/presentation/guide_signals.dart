import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/cart/presentation/providers/held_orders_notifier.dart';
import 'package:pos_app/features/guides/guide.dart';

/// The app state guides read beyond route and cart ([GuideSignal]). Each is
/// watched by the overlay only while a guide that asks for it runs, and is
/// gone (auto-dispose) with it.

/// [GuideSignal.products]: products in the shop, live.
final guideProductCountProvider = StreamProvider.autoDispose<int>((ref) {
  final db = ref.watch(databaseProvider);
  return db
      .customSelect('SELECT COUNT(*) AS n FROM products',
          readsFrom: {db.products})
      .watchSingle()
      .map((r) => r.read<int>('n'));
});

/// [GuideSignal.days]: whether a day is open, and how many were closed.
final guideDaysProvider =
    StreamProvider.autoDispose<({bool open, int closed})>((ref) {
  final db = ref.watch(databaseProvider);
  return db
      .customSelect(
          'SELECT COALESCE(SUM(closed_at IS NULL), 0) AS open_days, '
          'COALESCE(SUM(closed_at IS NOT NULL), 0) AS closed_days '
          'FROM shifts',
          readsFrom: {db.shifts})
      .watchSingle()
      .map((r) => (
            open: r.read<int>('open_days') > 0,
            closed: r.read<int>('closed_days')
          ));
});

/// Builds the world for [signals] from what is loaded; null while a
/// signal the guide needs has not loaded yet (the start must not be
/// measured against a half-loaded state).
GuideWorld? readGuideWorld(
  WidgetRef ref, {
  required String location,
  required Set<GuideSignal> signals,
}) {
  final cart = ref.read(cartProvider);
  var products = 0;
  if (signals.contains(GuideSignal.products)) {
    final v = ref.read(guideProductCountProvider);
    if (!v.hasValue) return null;
    products = v.value!;
  }
  var held = const <String>{};
  String? resumed;
  if (signals.contains(GuideSignal.heldTickets)) {
    held = {for (final t in ref.read(activeHeldOrdersProvider)) t.id};
    resumed = ref.read(cartSessionProvider).heldTicketId;
  }
  var dayOpen = false;
  var closed = 0;
  if (signals.contains(GuideSignal.days)) {
    final v = ref.read(guideDaysProvider);
    if (!v.hasValue) return null;
    dayOpen = v.value!.open;
    closed = v.value!.closed;
  }
  return GuideWorld(
    location: location,
    cartItems: cart.length,
    products: products,
    heldTickets: held,
    resumedTicket: resumed,
    dayOpen: dayOpen,
    daysClosed: closed,
  );
}
