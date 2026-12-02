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
import 'package:pos_app/features/cart/domain/held_order.dart';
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

  ProviderContainer container(Override features) => ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          settingsBoxProvider.overrideWithValue(settingsBox),
          heldOrdersBoxProvider.overrideWithValue(heldBox),
          features,
        ],
      );

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('pos_held_total_');
    Hive.init(tmp.path);
    heldBox = await Hive.openBox<dynamic>('held_orders', bytes: Uint8List(0));
    settingsBox = await Hive.openBox<dynamic>('settings', bytes: Uint8List(0));
    db = openInMemoryDatabase();
    c = container(allFeaturesOn);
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

  CartItem line(int productId, double price, {bool taxable = true}) => CartItem(
      productId: productId,
      name: 'P$productId',
      unitPrice: price,
      quantity: 1,
      isTaxable: taxable);

  Future<int> rate(WidgetTester tester, String name, double r) async =>
      (await tester.runAsync(() => db.taxDao
          .upsertRate(TaxRatesCompanion.insert(name: name, rate: r))))!;

  Future<int> product(WidgetTester tester, String sku, double price) async =>
      (await tester.runAsync(() => seedProduct(db, sku: sku, price: price)))!;

  /// Opens the held-tickets sheet, reads the total it lists for [ticket],
  /// resumes the ticket and returns (listed, cart total after resume).
  Future<(double, double)> listThenResume(WidgetTester tester, HeldOrder ticket,
      {void Function()? listedCheck}) async {
    await tester.pumpWidget(app());
    await tester.pump();
    // The bar's animated border sits over the label; the tap still opens it.
    await tester.tap(find.textContaining('held ticket'), warnIfMissed: false);
    await pumpAsync(tester);
    final listed = c.read(heldTicketTotalProvider(ticket));
    expect(find.textContaining(listed.toStringAsFixed(2)), findsOneWidget,
        reason: 'the list shows it');
    listedCheck?.call();

    await tester.tap(find.text(ticket.label));
    await pumpAsync(tester);
    expect(c.read(cartSessionProvider).heldTicketId, ticket.id,
        reason: 'resumed');
    return (listed, c.read(cartSummaryProvider).total);
  }

  testWidgets(
      '100.00 of goods, 10% off, 13% added-on tax: the list shows 101.70, '
      'and so does the cart after resume', (tester) async {
    final a = await product(tester, 'A', 100);
    final vat = await rate(tester, 'VAT', 0.13);
    final ticket = c.read(heldOrdersProvider.notifier).hold(
          [line(a, 100)],
          ticketNumber: '#0001',
          orderDiscount: 10,
          orderDiscountIsPercent: true,
          taxRateIds: [vat],
        );
    expect(ticket.subtotal, 100.0, reason: 'the old figure');

    final (listed, cart) = await listThenResume(tester, ticket);
    expect(find.textContaining('100.00'), findsNothing);
    expect(listed, 101.70);
    expect(cart, listed);
  });

  testWidgets('a line whose product was deleted is left out, as on resume',
      (tester) async {
    final a = await product(tester, 'A', 10);
    final b = await product(tester, 'B', 5);
    final ticket = c.read(heldOrdersProvider.notifier).hold(
        [line(a, 10, taxable: false), line(b, 5, taxable: false)],
        ticketNumber: '#0001');
    await tester.runAsync(() => db.productsDao.softDelete(b));

    final (listed, cart) = await listThenResume(tester, ticket,
        // The count is of the lines resume loads, like the total.
        listedCheck: () =>
            expect(find.textContaining('1 items · '), findsOneWidget));
    expect(listed, 10.00);
    expect(cart, listed);
    expect(c.read(cartProvider), hasLength(1));
  });

  testWidgets('a ticket whose every product is gone is listed as empty',
      (tester) async {
    final a = await product(tester, 'A', 10);
    final ticket = c
        .read(heldOrdersProvider.notifier)
        .hold([line(a, 10, taxable: false)], ticketNumber: '#0001');
    await tester.runAsync(() => db.productsDao.softDelete(a));

    await tester.pumpWidget(app());
    await tester.pump();
    await tester.tap(find.textContaining('held ticket'), warnIfMissed: false);
    await pumpAsync(tester);

    expect(find.textContaining(kHeldTicketEmptyLabel), findsOneWidget);
    expect(find.textContaining('1 items'), findsNothing);
    expect(find.textContaining('10.00'), findsNothing);

    // Resume loads nothing, as listed.
    await tester.tap(find.text(ticket.label));
    await pumpAsync(tester);
    expect(c.read(cartProvider), isEmpty);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('the customer\'s default discount counts, as on resume',
      (tester) async {
    final a = await product(tester, 'A', 50);
    final who = (await tester.runAsync(() => db.customersDao.upsert(
        CustomersCompanion.insert(
            name: 'Asha',
            defaultDiscount: const Value(20),
            defaultDiscountIsPercent: const Value(true)))))!;
    final ticket = c.read(heldOrdersProvider.notifier).hold(
        [line(a, 50, taxable: false)],
        ticketNumber: '#0001', customerId: who, customerName: 'Asha');

    final (listed, cart) = await listThenResume(tester, ticket);
    expect(listed, 40.00);
    expect(cart, listed);
  });

  testWidgets('a ticket with no saved rates takes the default taxes',
      (tester) async {
    final a = await product(tester, 'A', 100);
    final gst = await rate(tester, 'GST', 0.10);
    await tester.runAsync(
        () => c.read(settingsProvider.notifier).setDefaultTaxIds([gst]));
    final ticket = c
        .read(heldOrdersProvider.notifier)
        .hold([line(a, 100)], ticketNumber: '#0001');
    expect(ticket.taxRateIds, isNull);

    final (listed, cart) = await listThenResume(tester, ticket);
    expect(listed, 110.00);
    expect(cart, listed);
  });

  testWidgets('with Taxes off no tax is added, as in the cart', (tester) async {
    c.dispose();
    c = container(featureFlagsProvider.overrideWithValue(
        FeatureFlags.only({...Feature.values}..remove(Feature.taxes))));
    final a = await product(tester, 'A', 100);
    final vat = await rate(tester, 'VAT', 0.13);
    final ticket = c
        .read(heldOrdersProvider.notifier)
        .hold([line(a, 100)], ticketNumber: '#0001', taxRateIds: [vat]);

    final (listed, cart) = await listThenResume(tester, ticket);
    expect(listed, 100.00);
    expect(cart, listed);
  });
}
