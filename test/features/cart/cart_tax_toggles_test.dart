// The cart's tax toggles and per-product rates, through the real providers
// and database: defaults from the Tax Rates toggles, toggles for one sale,
// products with their own rates, and own rates switched off.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cart/domain/held_order.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/cart/presentation/providers/held_orders_notifier.dart';
import 'package:pos_app/features/products/domain/products_provider.dart';

import '../../_support/temp_hive.dart';
import '../../_support/test_db.dart';

void main() {
  late AppDatabase db;
  late Box<dynamic> settings;
  late ProviderContainer c;

  setUp(() async {
    db = openInMemoryDatabase();
    settings = await openTempSettingsBox(more: ['held_orders']);
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  Future<void> start() async {
    c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      settingsBoxProvider.overrideWithValue(settings),
      heldOrdersBoxProvider.overrideWithValue(Hive.box('held_orders')),
    ]);
    c.listen(cartSummaryProvider, (_, __) {});
    await settle();
  }

  Future<int> addRate(String name, double rate, {bool inclusive = false}) =>
      db.taxDao.upsertRate(TaxRatesCompanion.insert(
          name: name,
          rate: rate,
          inclusionType: Value(inclusive ? 'inclusive' : 'exclusive')));

  Future<Product> addProduct(String name, double price) async {
    final id = await db.productsDao.upsert(
        ProductsCompanion.insert(sku: name, name: name, price: price));
    return (await db.productsDao.getById(id))!;
  }

  CartSummary summary() => c.read(cartSummaryProvider);
  List<(String, double)> rows() =>
      [for (final l in summary().taxLines) (l.name, l.amount)];

  test('a 1.2.0 single default becomes the cart\'s starting set', () async {
    final vat = await addRate('VAT', 0.13);
    await settings.put('default_tax_id', vat);
    await start();
    expect(c.read(selectedTaxRatesProvider), [vat]);
  });

  test('new sales start with every rate toggled on; toggles are per sale',
      () async {
    final cgst = await addRate('CGST', 0.09);
    final sgst = await addRate('SGST', 0.09);
    await settings.put('default_tax_ids', [cgst, sgst]);
    await start();
    final p = await addProduct('Tea', 100);
    await settle();

    c.read(cartProvider.notifier).addProduct(p);
    expect(rows(), [('CGST', 9.0), ('SGST', 9.0)]);
    expect(summary().total, 118);

    c.read(selectedTaxRatesProvider.notifier).toggle(sgst, false);
    expect(rows(), [('CGST', 9.0)]);
    expect(c.read(defaultTaxIdsProvider), [cgst, sgst],
        reason: 'the cart never changes the defaults');

    c.read(cartProvider.notifier).clear();
    expect(c.read(selectedTaxRatesProvider), [cgst, sgst],
        reason: 'the next sale starts from the defaults again');
  });

  test('a product with its own rates ignores the cart toggles', () async {
    final food = await addRate('MwSt 7', 0.07, inclusive: true);
    final drinks = await addRate('MwSt 19', 0.19, inclusive: true);
    await settings.put('default_tax_ids', [drinks]);
    await start();
    final bread = await addProduct('Bread', 3.50);
    final cola = await addProduct('Cola', 2.90);
    await db.taxDao.setProductTaxes(bread.id, [food]);
    await settle();

    c.read(cartProvider.notifier)
      ..addProduct(bread)
      ..addProduct(cola);
    // 3.50 × 7/107 = 0.229 → 0.23; 2.90 × 19/119 = 0.463 → 0.46.
    expect(rows(), [('MwSt 7', 0.23), ('MwSt 19', 0.46)]);
    expect(summary().total, 6.40);

    c.read(selectedTaxRatesProvider.notifier).clear();
    expect(rows(), [('MwSt 7', 0.23)],
        reason: 'the bread keeps its own rate with the cart\'s taxes off');
  });

  test('exempt wins over a product\'s own rates', () async {
    final food = await addRate('Food', 0.05);
    await start();
    final rice = await addProduct('Rice', 100);
    await db.productsDao
        .updateProduct(rice.id, const ProductsCompanion(isTaxable: Value(false)));
    await db.taxDao.setProductTaxes(rice.id, [food]);
    await settle();
    c.read(cartProvider.notifier).addProduct(
        (await db.productsDao.getById(rice.id))!);
    expect(summary().taxAmount, 0);
  });

  test('an own rate switched off: the product falls back to the defaults',
      () async {
    final vat = await addRate('VAT', 0.13);
    final cess = await addRate('Cess', 0.01);
    await settings.put('default_tax_ids', [vat]);
    await start();
    final p = await addProduct('Soap', 100);
    await db.taxDao.setProductTaxes(p.id, [cess]);
    await settle();
    c.read(cartProvider.notifier).addProduct(p);
    expect(rows(), [('VAT', 0.0), ('Cess', 1.0)],
        reason: 'the sale\'s VAT shows; only the soap\'s own Cess applies');

    final removed = await db.taxDao.setRateActive(cess, false);
    await settle();
    expect(removed, 1);
    expect(await db.taxDao.getAllProductTaxes(), isEmpty);
    expect(rows(), [('VAT', 13.0)]);
  });

  test('an own rate left inactive in the data (old backup) is ignored',
      () async {
    final vat = await addRate('VAT', 0.13);
    final old = await addRate('Old', 0.5);
    await settings.put('default_tax_ids', [vat]);
    await start();
    final p = await addProduct('Soap', 100);
    await db.taxDao.setProductTaxes(p.id, [old]);
    // Switched off behind the DAO's back: the row stays.
    await (db.update(db.taxRates)..where((t) => t.id.equals(old)))
        .write(const TaxRatesCompanion(isActive: Value(false)));
    await settle();
    c.read(cartProvider.notifier).addProduct(p);
    expect(rows(), [('VAT', 13.0)]);
  });

  test('own rates survive a held ticket: the lines take them from the product',
      () async {
    final vat = await addRate('VAT', 0.13);
    final food = await addRate('Food', 0.05);
    await settings.put('default_tax_ids', [vat]);
    await start();
    final bread = await addProduct('Bread', 100);
    final soap = await addProduct('Soap', 100);
    await db.taxDao.setProductTaxes(bread.id, [food]);
    await settle();
    c.read(cartProvider.notifier)
      ..addProduct(bread)
      ..addProduct(soap);
    final before = summary().total;
    expect(before, 218);

    c.read(heldOrdersProvider.notifier).holdCurrentCart();
    c.read(cartProvider.notifier).clear();
    expect(summary().total, 0);

    final HeldOrder ticket = c.read(heldOrdersProvider).single;
    final cart = c.read(cartProvider.notifier)..clearItems();
    for (final i in ticket.items) {
      cart.restoreItem(i);
    }
    c.read(cartSessionProvider.notifier).resumeTicket(ticket);
    expect(summary().total, before);
    expect(rows(), [('VAT', 13.0), ('Food', 5.0)]);
  });

  test('Taxes off: no rate and no product rate is read; no tax', () async {
    final food = await addRate('Food', 0.05);
    await settings.put(kFeaturesKey,
        FeatureFlags.only(Feature.values.toSet()..remove(Feature.taxes))
            .toStored());
    await start();
    final p = await addProduct('Bread', 100);
    await db.taxDao.setProductTaxes(p.id, [food]);
    await settle();
    c.read(cartProvider.notifier).addProduct(p);
    expect(summary().taxLines, isEmpty);
    expect(summary().total, 100);
    expect(c.exists(productTaxesStreamProvider), isFalse);
  });
}

/// Lets the Drift streams deliver.
Future<void> settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
