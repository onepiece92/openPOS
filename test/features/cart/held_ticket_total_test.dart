import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cart/domain/cart_item.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/cart/presentation/providers/held_orders_notifier.dart';
import 'package:pos_app/features/cart/presentation/widgets/held_tickets_bar.dart';

import '../../_support/features.dart';
import '../../_support/sales.dart';
import '../../_support/test_db.dart';

/// The held-ticket list shows the ticket's real total — after its order
/// discount and tax — which is what the cart shows once it is resumed.
void main() {
  late Directory tmp;
  late Box<dynamic> heldBox;
  late Box<dynamic> settingsBox;
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('pos_held_total_');
    Hive.init(tmp.path);
    heldBox = await Hive.openBox<dynamic>('held_orders', bytes: Uint8List(0));
    settingsBox = await Hive.openBox<dynamic>('settings', bytes: Uint8List(0));
    db = openInMemoryDatabase();
    c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      settingsBoxProvider.overrideWithValue(settingsBox),
      heldOrdersBoxProvider.overrideWithValue(heldBox),
      allFeaturesOn,
    ]);
  });

  tearDown(() async {
    c.dispose();
    await db.close();
    await Hive.close();
    await tmp.delete(recursive: true);
  });

  Widget app() {
    final router = GoRouter(routes: [
      GoRoute(
          path: '/',
          builder: (_, __) =>
              const Scaffold(bottomNavigationBar: HeldTicketsBar())),
      GoRoute(path: '/cart', builder: (_, __) => const Text('cart detail')),
    ]);
    return UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(routerConfig: router),
    );
  }

  Future<void> pumpAsync(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets(
      '100.00 of goods, 10% off, 13% added-on tax: the list shows 101.70, '
      'and so does the cart after resume', (tester) async {
    final ids = (await tester.runAsync(() async {
      final p = await seedProduct(db, sku: 'A', price: 100);
      final r = await db.taxDao.upsertRate(TaxRatesCompanion.insert(
          name: 'VAT', rate: 0.13, inclusionType: const Value('exclusive')));
      return (p, r);
    }))!;
    final ticket = c.read(heldOrdersProvider.notifier).hold(
          [
            CartItem(
                productId: ids.$1,
                name: 'A',
                unitPrice: 100,
                quantity: 1,
                isTaxable: true),
          ],
          ticketNumber: '#0001',
          orderDiscount: 10,
          orderDiscountIsPercent: true,
          taxRateIds: [ids.$2],
        );
    expect(ticket.subtotal, 100.0, reason: 'the old figure');

    await tester.pumpWidget(app());
    await tester.pump();
    // The bar's animated border sits over the label; the tap still opens it.
    await tester.tap(find.textContaining('held ticket'), warnIfMissed: false);
    await pumpAsync(tester);

    expect(find.textContaining('101.70'), findsOneWidget);
    expect(find.textContaining('100.00'), findsNothing);
    final listed = c.read(heldTicketTotalProvider(ticket));

    await tester.tap(find.textContaining('#0001'));
    await pumpAsync(tester);

    expect(c.read(cartSessionProvider).heldTicketId, ticket.id,
        reason: 'resumed');
    expect(c.read(cartSummaryProvider).total, 101.70);
    expect(c.read(cartSummaryProvider).total, listed);
  });
}
