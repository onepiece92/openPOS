import 'dart:math' show Random;

import 'package:drift/drift.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/database/product_taxes_live.dart'
    show clearDeadProductTaxesOnce;
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/services/audit_service.dart';
import 'package:pos_app/core/utils/percent.dart' show formatPercentNumber;
import 'package:pos_app/features/backup/data/snapshot_providers.dart'
    show hasHeldTickets, hasShopData;
import 'package:pos_app/features/cart/data/place_order.dart';
import 'package:pos_app/features/cart/domain/cart_calculator.dart';
import 'package:pos_app/features/cart/domain/cart_item.dart';
import 'package:pos_app/features/cart/domain/cart_session.dart';
import 'package:pos_app/features/onboarding/domain/country_default.dart';
import 'package:pos_app/features/returns/domain/process_return.dart';
import 'package:pos_app/features/returns/domain/void_order.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_data.dart';
import 'package:pos_app/features/settings/data/factory_reset.dart'
    show kSampleShopExitKey;

/// Thrown when the shop already has data: the sample shop only ever loads
/// into an empty shop ([hasShopData] false), checked again inside the
/// loading transaction.
class SampleShopRefused implements Exception {
  const SampleShopRefused();
  @override
  String toString() => 'The sample shop can only be loaded into an empty shop.';
}

/// How many sample sales each day gets, oldest day (7 days ago) first,
/// then today's.
const kSampleDailyOrders = [4, 5, 4, 5, 4, 5, 4];
const kSampleTodayOrders = 3;

/// Every sample shop's number of sales (one is voided, one refunded).
final kSampleOrderCount =
    kSampleDailyOrders.fold(0, (a, b) => a + b) + kSampleTodayOrders;

/// Which sale (0-based, oldest first) is voided, and which refunded.
const kSampleVoidIndex = 6;
const kSampleRefundIndex = 15;
const kSampleVoidReason = 'Rung up by mistake';
const kSampleRefundReason = 'Customer returned the items';

/// Test hook: called after each sample sale is placed, inside the loading
/// transaction (a throw there models a kill mid-load).
typedef SampleOrderHook = void Function(int placed);

/// One planned sample sale.
class _PlannedSale {
  _PlannedSale(this.at, this.lines, this.method, this.customer);
  final DateTime at;
  final List<(int product, int qty)> lines;
  final String method;
  final int? customer;
}

/// The sample sales of [shop], oldest first: [kSampleOrderCount] of them
/// over the past 7 days and today, all before [now]. Deterministic for a
/// shop (seeded by its code), so tests can count on it.
List<_PlannedSale> _planSales(SampleShopData shop, DateTime now) {
  final rnd = Random(shop.code.codeUnits.fold<int>(7, (a, b) => a * 31 + b));
  final n = shop.products.length;
  final sales = <_PlannedSale>[];
  void add(DateTime at) {
    final i = sales.length;
    final lineCount = 1 + rnd.nextInt(3);
    final picked = <int>{};
    while (picked.length < lineCount) {
      picked.add(rnd.nextInt(n));
    }
    sales.add(_PlannedSale(
      at,
      [for (final p in picked) (p, 1 + rnd.nextInt(2))],
      i % 3 == 2 ? 'card' : 'cash',
      i % 4 == 1 ? (i ~/ 4) % shop.customers.length : null,
    ));
  }

  final today = DateTime(now.year, now.month, now.day);
  for (var d = 0; d < kSampleDailyOrders.length; d++) {
    final day = today.subtract(Duration(days: kSampleDailyOrders.length - d));
    final count = kSampleDailyOrders[d];
    for (var k = 0; k < count; k++) {
      // Spread over 8:00 to about 19:00.
      final minutes = 8 * 60 + k * (660 ~/ count) + rnd.nextInt(40);
      add(DateTime(day.year, day.month, day.day, 0, minutes));
    }
  }
  // Today's: always in the past, however early it is now.
  for (var k = kSampleTodayOrders; k > 0; k--) {
    add(now.subtract(Duration(minutes: 25 * k + rnd.nextInt(10))));
  }
  return sales;
}

/// Cash handed over: the total rounded up to a plain note.
double _tendered(double total) {
  final step = total < 20 ? 1 : (total < 500 ? 10 : 100);
  return (total / step).ceil() * step.toDouble();
}

/// Loads [shop] as the sample shop, then finishes setup with it, in this
/// order (so a kill anywhere leaves either an empty shop or a whole sample
/// shop, never a mix):
/// 1. the sample flag ([kSampleShopKey]) is written and flushed — data on
///    disk is never sample data without it;
/// 2. ONE database transaction re-checks that the shop is empty, no held
///    ticket included ([SampleShopRefused] otherwise), and writes the tax rate, categories,
///    products, customers and the sample sales — each through the real
///    [placeOrder] (stock, tax lines, invoice numbers), one of them voided
///    and one refunded through the real void and refund;
/// 3. any failure there rolls the transaction back and removes the flag;
/// 4. the settings setup would save ([finishSampleShopSetup]).
///
/// A kill after 1 and before 2 commits leaves an empty shop whose flag
/// setup ignores and clears; a kill after 2 and before 4 is finished by
/// setup ([finishSampleShopSetup] again, from the data on disk).
/// [now] and [afterOrder] are for tests.
Future<void> loadSampleShop({
  required AppDatabase db,
  required SettingsNotifier settings,
  required Box<dynamic> box,
  required SampleShopData shop,
  required CountryDefault country,
  required Box<dynamic> heldOrders,
  bool offerGuide = false,
  DateTime? now,
  SampleOrderHook? afterOrder,
}) async {
  // The products' own rates are real overrides (the one-time cleanup of
  // dead 1.2.0 rows must never take them): the database is normally marked
  // live at launch already; a no-op then. Before any rows exist.
  await clearDeadProductTaxesOnce(db);
  await settings.setSampleShop(shop.code);
  try {
    await db.transaction(() => _seed(db, shop, country,
        heldOrders: heldOrders,
        now: now ?? DateTime.now(),
        afterOrder: afterOrder));
  } catch (_) {
    await settings.setSampleShop(null);
    rethrow;
  }
  await finishSampleShopSetup(
      db: db,
      settings: settings,
      box: box,
      shop: shop,
      country: country,
      offerGuide: offerGuide);
}

/// The tax name and rate (percent) the sample shop of [shop] uses.
(String, double) sampleTax(SampleShopData shop, CountryDefault country) =>
    (shop.taxName ?? country.taxName, shop.taxRate ?? country.taxRate);

/// The currency code and symbol the sample shop of [shop] uses.
(String, String) sampleCurrency(SampleShopData shop, CountryDefault country) =>
    (shop.currency ?? country.currency, shop.symbol ?? country.symbol);

/// The name of the sample's rate of [percent]: the plain tax name when the
/// shop has one rate, else with its percent ("MwSt. 19%", "MwSt. 7%").
String sampleRateName(SampleShopData shop, String taxName, double percent) =>
    shop.ownRates.isEmpty
        ? taxName
        : '$taxName ${formatPercentNumber(percent)}%';

Future<void> _seed(
  AppDatabase db,
  SampleShopData shop,
  CountryDefault country, {
  required Box<dynamic> heldOrders,
  required DateTime now,
  SampleOrderHook? afterOrder,
}) async {
  if (hasHeldTickets(heldOrders) || await hasShopData(db)) {
    throw const SampleShopRefused();
  }
  final audit = AuditService(db);

  // ── Tax: the country's (or the sample's own) rate, exclusive, as setup
  //    would create it; none for a 0% country. It is created first (the
  //    lowest id: the default). Then the products' own rates (Germany's
  //    7%), which are no default: only the products that carry them use
  //    them.
  final (taxName, taxPercent) = sampleTax(shop, country);
  Future<TaxRate> createRate(double percent) async {
    final id = await db.taxDao.upsertRate(TaxRatesCompanion.insert(
      name: sampleRateName(shop, taxName, percent),
      rate: percent / 100.0,
      inclusionType: const Value('exclusive'),
      roundingMode: const Value('half_up'),
    ));
    return (await db.taxDao.getById(id))!;
  }

  TaxRate? rate;
  final ownRates = <double, TaxRate>{};
  if (taxPercent > 0) {
    rate = await createRate(taxPercent);
    for (final pct in shop.ownRates) {
      ownRates[pct] = await createRate(pct);
    }
  }

  // ── Categories.
  final categoryIds = <String, int>{};
  for (final (i, name) in shop.categories.indexed) {
    categoryIds[name] = await db.productsDao.upsertCategory(
        CategoriesCompanion.insert(name: name, sortOrder: Value(i)));
  }

  // ── Stock: each tracked product starts with what the completed sales
  //    take on top of its listed count, so it ends on that count. The void
  //    and the refund put back what they took.
  final sales = _planSales(shop, now);
  final sold = <int, int>{};
  for (final (i, sale) in sales.indexed) {
    if (i == kSampleVoidIndex || i == kSampleRefundIndex) continue;
    for (final (p, qty) in sale.lines) {
      sold[p] = (sold[p] ?? 0) + qty;
    }
  }

  // ── Products.
  final productIds = <int>[];
  for (final (i, p) in shop.products.indexed) {
    productIds.add(await db.productsDao.upsert(ProductsCompanion.insert(
      sku: '${shop.code}-${(i + 1).toString().padLeft(3, '0')}',
      name: p.name,
      price: p.price,
      isTaxable: Value(p.taxable),
      categoryId: Value(categoryIds[p.category]),
      stockQuantity: Value(p.stock == null ? 0 : p.stock! + (sold[i] ?? 0)),
    )));
  }

  // ── The products' own rates, as the product form saves them.
  final productRates = <int, List<TaxRate>>{};
  for (final (i, p) in shop.products.indexed) {
    final own = p.taxable ? ownRates[p.rate] : null;
    if (own == null) continue;
    await db.taxDao.setProductTaxes(productIds[i], [own.id]);
    productRates[productIds[i]] = [own];
  }

  // ── Customers: names only.
  final customerIds = [
    for (final name in shop.customers)
      await db.customersDao.upsert(CustomersCompanion.insert(name: name)),
  ];

  // ── Sales, through the till's own path.
  for (final (i, sale) in sales.indexed) {
    final cart = [
      for (final (p, qty) in sale.lines)
        CartItem(
          productId: productIds[p],
          name: shop.products[p].name,
          unitPrice: shop.products[p].price,
          quantity: qty,
          isTaxable: shop.products[p].taxable,
        ),
    ];
    final session = CartSession(
      ticketNumber: '',
      openedAt: sale.at,
      customerId: sale.customer == null ? null : customerIds[sale.customer!],
    );
    final summary = CartCalculator.compute(
      items: cart,
      session: session,
      selectedRates: [if (rate != null) rate],
      productRates: productRates,
    );
    final orderId = await placeOrder(
      db,
      audit,
      cart: cart,
      summary: summary,
      session: session,
      paymentMethod: sale.method,
      tenderedAmount: sale.method == 'cash' ? _tendered(summary.total) : 0,
      now: sale.at,
    );
    if (i == kSampleVoidIndex) {
      await voidOrder(db, audit,
          orderId: orderId, reason: kSampleVoidReason, trackStock: true);
      await _backdateUndo(db, orderId, sale.at.add(const Duration(minutes: 3)));
    } else if (i == kSampleRefundIndex) {
      await processReturn(db, audit,
          orderId: orderId,
          amount: summary.total,
          restock: true,
          reason: kSampleRefundReason,
          trackStock: true);
      await _backdateUndo(
          db, orderId, sale.at.add(const Duration(minutes: 40)));
    }
    afterOrder?.call(i + 1);
  }
}

/// The void and the refund stamp "now"; the sample's happened shortly
/// after their (backdated) sale: the order's void time, its Returns row,
/// its restock rows and their audit entries are moved to [at].
Future<void> _backdateUndo(AppDatabase db, int orderId, DateTime at) async {
  final order = await db.ordersDao.getById(orderId);
  await (db.update(db.orders)..where((o) => o.id.equals(orderId))).write(
      OrdersCompanion(
          updatedAt: Value(at),
          voidedAt:
              order?.voidedAt == null ? const Value.absent() : Value(at)));
  await (db.update(db.returns)..where((r) => r.orderId.equals(orderId)))
      .write(ReturnsCompanion(createdAt: Value(at)));
  await (db.update(db.stockAdjustments)
        ..where((s) =>
            s.orderId.equals(orderId) & s.reasonCode.isIn(['void', 'return'])))
      .write(StockAdjustmentsCompanion(createdAt: Value(at)));
  await (db.update(db.auditLog)
        ..where((a) =>
            a.entityType.equals('order') &
            a.entityId.equals(orderId) &
            a.action.isIn(['void', 'refund'])))
      .write(AuditLogCompanion(createdAt: Value(at)));
}

/// The settings setup saves, for the sample shop of [shop]: its name, its
/// currency ([sampleCurrency]), country and timezone, its tax rate as the default,
/// Taxes on when it has one, and setup complete (last, so the app opens on
/// the POS only once the rest is saved). Reads the tax rate from the
/// database, so it can also finish a load a kill interrupted after the
/// data committed. Clears the exit marker a previous "Start my real shop"
/// left for setup.
Future<void> finishSampleShopSetup({
  required AppDatabase db,
  required SettingsNotifier settings,
  required Box<dynamic> box,
  required SampleShopData shop,
  required CountryDefault country,
  bool offerGuide = false,
}) async {
  // The shop's rate was created first; the products' own rates are no
  // default.
  final rates = await db.taxDao.getActive();
  final taxId = rates.isEmpty ? null : rates.first.id;
  final (currency, symbol) = sampleCurrency(shop, country);
  await settings.setStoreProfile(name: shop.shopName);
  await settings.setCurrency(symbol: symbol, code: currency);
  await settings.setLocale(
      countryCode: country.code, timezone: country.timezone);
  if (taxId != null) await settings.setDefaultTaxId(taxId);
  await settings.setFeatures({Feature.taxes: taxId != null});
  await settings.markFeaturesIntroFresh();
  if (box.containsKey(kSampleShopExitKey)) await box.delete(kSampleShopExitKey);
  await settings.setOnboardingComplete(true, offerGuide: offerGuide);
}
