// A sale with several rates and per-product rates, written to the database:
// one order_taxes row per rate in display order, and each line's tax share
// from its own rates.
import 'package:drift/drift.dart' show Value, OrderingTerm;
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/services/audit_service.dart';
import 'package:pos_app/features/cart/data/place_order.dart';
import 'package:pos_app/features/cart/domain/cart_calculator.dart';
import 'package:pos_app/features/cart/domain/cart_item.dart';
import 'package:pos_app/features/cart/domain/cart_session.dart';

import '../../_support/test_db.dart';

void main() {
  late AppDatabase db;
  setUp(() => db = openInMemoryDatabase());
  tearDown(() => db.close());

  Future<TaxRate> rate(String name, double r,
      {bool inclusive = false, bool compound = false}) async {
    final id = await db.taxDao.upsertRate(TaxRatesCompanion.insert(
        name: name,
        rate: r,
        inclusionType: Value(inclusive ? 'inclusive' : 'exclusive'),
        isCompound: Value(compound)));
    return (await db.taxDao.getById(id))!;
  }

  Future<CartItem> line(String name, double price, {int qty = 1}) async {
    final id = await db.productsDao.upsert(
        ProductsCompanion.insert(sku: name, name: name, price: price));
    return CartItem(
        productId: id,
        name: name,
        unitPrice: price,
        quantity: qty,
        isTaxable: true);
  }

  final session =
      CartSession(ticketNumber: '#1', openedAt: DateTime(2026, 1, 1));

  test('Nepal: service + VAT on top write two rows, side by side first',
      () async {
    final vat = await rate('VAT', 0.13, compound: true);
    final sc = await rate('Service', 0.10);
    final cart = [await line('Thali', 1234.56)];
    final summary = CartCalculator.compute(
        items: cart, session: session, selectedRates: [vat, sc]);
    final id = await placeOrder(db, AuditService(db),
        cart: cart,
        summary: summary,
        session: session,
        paymentMethod: 'card',
        tenderedAmount: 0);

    final order = await db.ordersDao.getById(id);
    expect((order!.taxTotal, order.total), (300.00, 1534.56));
    final rows = await db.ordersDao.getTaxBreakdown(id);
    expect([for (final r in rows) (r.taxRateName, r.taxableAmount, r.taxAmount)],
        [('Service', 1234.56, 123.46), ('VAT', 1358.02, 176.54)]);
  });

  test('Germany: each line stores its own rate\'s tax', () async {
    final food = await rate('MwSt', 0.07, inclusive: true);
    final drinks = await rate('MwSt', 0.19, inclusive: true);
    final bread = await line('Bread', 3.50);
    final cola = await line('Cola', 2.90, qty: 2);
    final cart = [bread, cola];
    final summary = CartCalculator.compute(
        items: cart,
        session: session,
        selectedRates: [drinks],
        productRates: {
          bread.productId: [food]
        });
    final id = await placeOrder(db, AuditService(db),
        cart: cart,
        summary: summary,
        session: session,
        paymentMethod: 'cash',
        tenderedAmount: 20);

    final items = await (db.select(db.orderItems)
          ..where((i) => i.orderId.equals(id))
          ..orderBy([(i) => OrderingTerm.asc(i.id)]))
        .get();
    // 3.50 × 7/107 = 0.23; 5.80 × 19/119 = 0.93.
    expect([for (final i in items) i.taxAmount], [0.23, 0.93]);
    final rows = await db.ordersDao.getTaxBreakdown(id);
    expect([for (final r in rows) (r.taxRatePercent, r.taxAmount)],
        [(0.07, 0.23), (0.19, 0.93)]);
    expect((await db.ordersDao.getById(id))!.total, 9.30);
  });
}
