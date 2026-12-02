// Known issue D5 (docs/known-issues.md): the top-products ex-VAT split
// shares an order's price-included VAT over every taxed line by its tax
// share, so in a sale that mixes an included rate and an added-on rate the
// added-on line is charged part of the included VAT. The order's total is
// right; only the split between products is off. Fixed in schema v17 with
// a per-line included-tax column.
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/core/database/app_database.dart';

import '../../_support/sales.dart';
import '../../_support/test_db.dart';

void main() {
  late AppDatabase db;
  setUp(() => db = openInMemoryDatabase());
  tearDown(() => db.close());

  test(
      'one sale: A at 113 with 13% included, B at 100 with 10% added on; '
      'each sold 100.00 ex-VAT', () async {
    final a = await seedProduct(db, sku: 'A', price: 113);
    final b = await seedProduct(db, sku: 'B', price: 100);
    final vat = await db.taxDao.upsertRate(TaxRatesCompanion.insert(
        name: 'VAT', rate: 0.13, inclusionType: const Value('inclusive')));
    final gst = await db.taxDao
        .upsertRate(TaxRatesCompanion.insert(name: 'GST', rate: 0.10));
    final when = DateTime(2026, 6, 10, 12);

    // Subtotal 213 (A's 113 already holds 13.00 VAT), +10.00 added on.
    final id = await db.ordersDao.insertOrder(OrdersCompanion.insert(
      subtotal: 213,
      taxTotal: const Value(23),
      total: 223,
      paymentMethod: 'cash',
      createdAt: Value(when),
    ));
    await db.ordersDao.insertItems([
      OrderItemsCompanion.insert(
          orderId: id,
          productId: a,
          productName: 'A',
          unitPrice: 113,
          quantity: 1,
          taxAmount: const Value(13),
          lineTotal: 113),
      OrderItemsCompanion.insert(
          orderId: id,
          productId: b,
          productName: 'B',
          unitPrice: 100,
          quantity: 1,
          taxAmount: const Value(10),
          lineTotal: 100),
    ]);
    await db.ordersDao.insertTaxLines([
      OrderTaxesCompanion.insert(
          orderId: id,
          taxRateId: vat,
          taxRateName: 'VAT',
          taxRatePercent: 0.13,
          taxableAmount: 100,
          taxAmount: 13,
          isInclusive: const Value(true)),
      OrderTaxesCompanion.insert(
          orderId: id,
          taxRateId: gst,
          taxRateName: 'GST',
          taxRatePercent: 0.10,
          taxableAmount: 100,
          taxAmount: 10),
    ]);

    final rows = await db.ordersDao.topSellingProductsForPeriod(
        DateTime(2026, 6, 10), DateTime(2026, 6, 10, 23, 59, 59));
    final sales = {
      for (final r in rows) r.name: (r.sales * 100).roundToDouble() / 100
    };
    // Today: A 105.65, B 94.35 (B carries 10/23 of A's 13.00 VAT).
    expect(sales, {'A': 100.00, 'B': 100.00});
  }, skip: 'known issue D5, fixed in schema v17');
}
