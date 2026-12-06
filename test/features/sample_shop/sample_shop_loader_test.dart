import 'package:drift/drift.dart' show OrderingTerm;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/database/product_taxes_live.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/backup/data/snapshot_providers.dart';
import 'package:pos_app/features/cart/data/ticket_sequence.dart'
    show kTicketSeqKey;
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart'
    show cloudShopIsEmptyProvider;
import 'package:pos_app/features/onboarding/data/country_repository.dart';
import 'package:pos_app/features/onboarding/domain/country_default.dart';
import 'package:pos_app/features/review/review_providers.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_data.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_loader.dart';
import 'package:pos_app/features/settings/data/factory_reset.dart';
import 'package:pos_app/features/usage/usage_providers.dart';

import '../../_support/sales.dart';
import '../../_support/temp_hive.dart';
import '../../_support/test_db.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized(); // rootBundle: country data
  late Box<dynamic> box;
  late AppDatabase db;
  late ProviderContainer c;
  late List<CountryDefault> countries;
  final now = DateTime(2026, 11, 27, 15, 30);

  setUp(() async {
    box = await openTempSettingsBox(more: ['held_orders']);
    db = openInMemoryDatabase();
    addTearDown(db.close);
    c = ProviderContainer(overrides: [
      settingsBoxProvider.overrideWithValue(box),
      databaseProvider.overrideWithValue(db),
    ]);
    addTearDown(c.dispose);
    countries = await CountryRepository.load();
  });

  CountryDefault country(String code) =>
      countries.firstWhere((x) => x.code == code);

  Future<void> load(String code, {SampleOrderHook? afterOrder}) =>
      loadSampleShop(
        db: db,
        settings: c.read(settingsProvider.notifier),
        box: box,
        shop: sampleShopFor(code)!,
        country: country(code),
        heldOrders: Hive.box<dynamic>('held_orders'),
        now: now,
        afterOrder: afterOrder,
      );

  test('the data: seven countries, generic names', () {
    expect(kSampleShopCountries, ['US', 'PH', 'IN', 'ZW', 'KE', 'DE', 'NP']);
    expect(sampleShopFor('GB'), isNull);
    for (final code in kSampleShopCountries) {
      final shop = sampleShopFor(code)!;
      expect(shop.code, code);
      expect(shop.customers, hasLength(3));
      // Every country is in the bundled country data.
      expect(countries.where((x) => x.code == code), hasLength(1));
      // Exactly one low item (stock 3).
      expect(shop.products.where((p) => p.stock == 3), hasLength(1),
          reason: code);
      expect(shop.products.map((p) => p.name).toSet(),
          hasLength(shop.products.length),
          reason: '$code: names are unique');
    }
    // Zimbabwe without the items still under tax review.
    final zw = sampleShopFor('ZW')!.products.map((p) => p.name).join('|');
    for (final dropped in ['Eggs', 'Mahewu', 'Maputi', 'Peanuts']) {
      expect(zw, isNot(contains(dropped)));
    }
    // Nepal: the owner-reviewed prices, sugar taxable.
    final np = {for (final p in sampleShopFor('NP')!.products) p.name: p};
    expect(np['Milk Chiya']!.price, 35);
    expect(np['Samosa']!.price, 25);
    expect(np['Instant Noodles']!.price, 25);
    expect(np['Sugar 1kg']!.taxable, isTrue);
    expect(sampleShopFor('NP')!.shopName, 'Kirana Pasal');
    // Germany: 19% for the shop, its own 7% on food, sweets, milk and the
    // newspaper; no other country has a product rate.
    final de = sampleShopFor('DE')!;
    expect(de.ownRates, [7.0]);
    expect(de.products.where((p) => p.rate == 7), hasLength(15));
    for (final code in kSampleShopCountries) {
      if (code != 'DE') expect(sampleShopFor(code)!.ownRates, isEmpty);
    }
    expect(kSampleOrderCount, inInclusiveRange(25, 40));
  });

  const productCounts = {
    'US': 23,
    'PH': 24,
    'IN': 23,
    'ZW': 23,
    'KE': 28,
    'DE': 26,
    'NP': 24,
  };

  // The tax and currency each sample uses (overrides of the country data
  // where it differs: the US example rate, India's 5% GST, Zimbabwe's USD
  // and 15.5% VAT, Germany's MwSt.).
  const expectedTax = {
    'US': ('Sales tax (example rate)', 8.0),
    'PH': ('VAT', 12.0),
    'IN': ('GST', 5.0),
    'ZW': ('VAT', 15.5),
    'KE': ('VAT', 16.0),
    'DE': ('MwSt.', 19.0),
    'NP': ('VAT', 13.0),
  };
  const expectedCurrency = {
    'US': ('USD', r'$'),
    'PH': ('PHP', '₱'),
    'IN': ('INR', '₹'),
    'ZW': ('USD', r'$'),
    'KE': ('KES', 'KSh'),
    'DE': ('EUR', '€'),
    'NP': ('NPR', 'Rs'),
  };

  for (final code in kSampleShopCountries) {
    test('$code loads with its currency, tax, products and sales', () async {
      final shop = sampleShopFor(code)!;
      final cd = country(code);
      await load(code);

      // Settings: the shop is set up, as the sample.
      final s = c.read(settingsProvider);
      expect(box.get(kSampleShopKey), code);
      expect(s.sampleShop, code);
      expect(s.onboardingComplete, isTrue);
      expect(s.businessName, shop.shopName);
      expect((s.currencyCode, s.currencySymbol), expectedCurrency[code]);
      expect(sampleCurrency(shop, cd), expectedCurrency[code]);
      expect(s.countryCode, code);
      expect(s.timezone, cd.timezone);

      // Tax: the shop's rate is the one default; a product's own rate
      // (Germany's 7%) is a rate of its own, no default.
      final (taxName, taxRate) = sampleTax(shop, cd);
      expect((taxName, taxRate), expectedTax[code]);
      final rates = await db.taxDao.getActive();
      expect(rates, hasLength(1 + shop.ownRates.length));
      expect(
          rates.first.name, shop.ownRates.isEmpty ? taxName : '$taxName 19%');
      expect(rates.first.rate, closeTo(taxRate / 100, 1e-9));
      expect(s.defaultTaxId, rates.first.id);
      expect(s.defaultTaxIds, [rates.first.id]);
      expect(s.features.isOn(Feature.taxes), isTrue);
      expect(await productTaxesLive(db), isTrue);
      final own = await db.taxDao.getAllProductTaxes();
      if (shop.ownRates.isEmpty) expect(own, isEmpty);

      // Catalogue.
      final products = await db.select(db.products).get();
      expect(products, hasLength(productCounts[code]));
      expect(products, hasLength(shop.products.length));
      expect(await db.select(db.categories).get(),
          hasLength(shop.categories.length));
      final customers = await db.select(db.customers).get();
      expect(customers.map((x) => x.name), shop.customers);
      expect(
          customers.every((x) => x.phone == null && x.email == null), isTrue);
      // Stock ends on the listed counts, after the sales.
      for (final p in shop.products) {
        final row = products.firstWhere((r) => r.name == p.name);
        expect(row.stockQuantity, p.stock ?? 0, reason: p.name);
        expect(row.isTaxable, p.taxable, reason: p.name);
      }

      // Sales: through placeOrder (gap-free invoices, stock-linked, tax
      // lines), backdated over the past week, one void and one refund.
      final orders = await (db.select(db.orders)
            ..orderBy([(o) => OrderingTerm.asc(o.id)]))
          .get();
      expect(orders, hasLength(kSampleOrderCount));
      expect([for (final o in orders) o.invoiceNo],
          [for (var i = 1; i <= kSampleOrderCount; i++) i]);
      expect(orders.every((o) => o.stockLinked == 1), isTrue);
      expect(orders.where((o) => o.status == 'voided'), hasLength(1));
      expect(orders.where((o) => o.status == 'refunded'), hasLength(1));
      expect(orders[kSampleVoidIndex].status, 'voided');
      expect(orders[kSampleRefundIndex].status, 'refunded');
      final weekAgo = DateTime(now.year, now.month, now.day)
          .subtract(const Duration(days: 7));
      for (final (i, o) in orders.indexed) {
        expect(o.createdAt.isBefore(now), isTrue);
        expect(o.createdAt.isBefore(weekAgo), isFalse);
        if (i > 0) {
          expect(o.createdAt.isAfter(orders[i - 1].createdAt), isTrue,
              reason: 'invoice order is time order');
        }
      }
      expect(orders.where((o) => o.createdAt.day == now.day), hasLength(3));
      final taxLines = await db.select(db.orderTaxes).get();
      expect(taxLines, isNotEmpty);
      expect(orders.any((o) => o.taxTotal > 0), isTrue);
      for (final o in orders) {
        final lines = taxLines.where((t) => t.orderId == o.id);
        expect(lines.fold<double>(0, (a, t) => a + t.taxAmount),
            closeTo(o.taxTotal, 0.005),
            reason: 'order ${o.invoiceNo}: tax lines add up');
      }
      final returns = await db.select(db.returns).get();
      expect(returns, hasLength(1));
      expect(returns.single.orderId, orders[kSampleRefundIndex].id);
      expect(returns.single.createdAt.isBefore(now), isTrue);
      expect(orders[kSampleVoidIndex].voidedAt!.isBefore(now), isTrue);
      // Every audit entry is backdated too.
      final audit = await db.select(db.auditLog).get();
      expect(audit, isNotEmpty);
      expect(audit.every((a) => a.createdAt.isBefore(now)), isTrue);
      final moves = await db.select(db.stockAdjustments).get();
      expect(moves.every((m) => m.createdAt.isBefore(now)), isTrue);
    });
  }

  test('Germany: 7% on its own products, 19% on the rest, per sale', () async {
    await load('DE');
    final rates = await db.taxDao.getActive();
    expect([for (final r in rates) (r.name, r.rate)],
        [('MwSt. 19%', 0.19), ('MwSt. 7%', 0.07)]);
    final (full, reduced) = (rates[0], rates[1]);
    expect(c.read(settingsProvider).defaultTaxIds, [full.id]);

    // The product form's own rates: the 15 reduced products, 7% only.
    final products = await db.select(db.products).get();
    final byName = {for (final p in products) p.name: p};
    final own = await db.taxDao.getAllProductTaxes();
    final shop = sampleShopFor('DE')!;
    for (final p in shop.products) {
      final id = byName[p.name]!.id;
      expect(own[id], p.rate == 7 ? [reduced.id] : isNull, reason: p.name);
    }

    // Each sale's tax lines: each rate on exactly its own products' lines.
    final items = await db.select(db.orderItems).get();
    final taxLines = await db.select(db.orderTaxes).get();
    final reducedIds = {
      for (final p in shop.products)
        if (p.rate == 7) byName[p.name]!.id,
    };
    var bothRates = 0;
    final orderIds = items.map((i) => i.orderId).toSet();
    for (final id in orderIds) {
      final lines = items.where((i) => i.orderId == id);
      double base(bool reducedLine) => lines
          .where((i) => reducedIds.contains(i.productId) == reducedLine)
          .fold(0.0, (a, i) => a + i.lineTotal);
      final taxes = taxLines.where((t) => t.orderId == id).toList();
      for (final (rate, reducedLine) in [(full, false), (reduced, true)]) {
        final t = taxes.where((t) => t.taxRateId == rate.id).firstOrNull;
        final b = base(reducedLine);
        if (b == 0) {
          expect(t, isNull);
        } else {
          expect(t!.taxableAmount, closeTo(b, 0.005));
          expect(t.taxAmount, closeTo(b * rate.rate, 0.006));
        }
      }
      if (taxes.length == 2) bothRates++;
    }
    expect(bothRates, greaterThan(0), reason: 'some sale mixes 7% and 19%');

    // The one-time 1.2.0 cleanup never takes them.
    await clearDeadProductTaxesOnce(db);
    expect(await db.taxDao.getAllProductTaxes(), own);
  });

  test('refused on a shop with data, checked inside the transaction', () async {
    // Data the offer check could have missed (written after it).
    await seedProduct(db, sku: 'MINE');
    await expectLater(load('US'), throwsA(isA<SampleShopRefused>()));
    expect(box.containsKey(kSampleShopKey), isFalse);
    expect(c.read(settingsProvider).sampleShop, isNull);
    expect(await db.select(db.products).get(), hasLength(1));
    expect(await db.select(db.orders).get(), isEmpty);
    expect(c.read(settingsProvider).onboardingComplete, isFalse);
  });

  test('refused when only a held ticket exists: the loader itself checks',
      () async {
    await Hive.box<dynamic>('held_orders').put('t1', {'id': 't1'});
    await expectLater(load('US'), throwsA(isA<SampleShopRefused>()));
    expect(box.containsKey(kSampleShopKey), isFalse);
    expect(await db.select(db.products).get(), isEmpty);
    expect(c.read(settingsProvider).onboardingComplete, isFalse);
  });

  test('a ticket counter alone is no held ticket', () async {
    await Hive.box<dynamic>('held_orders').put(kTicketSeqKey, 4);
    await load('US');
    expect(box.get(kSampleShopKey), 'US');
  });

  test('refused when only a tax rate exists (anything hasShopData sees)',
      () async {
    await db.taxDao.upsertRate(TaxRatesCompanion.insert(name: 'VAT', rate: 1));
    await expectLater(load('NP'), throwsA(isA<SampleShopRefused>()));
    expect(await db.select(db.products).get(), isEmpty);
  });

  test('killed part-way through the load: nothing half loaded, no flag',
      () async {
    await expectLater(
      load('KE', afterOrder: (n) {
        if (n == 10) throw StateError('killed');
      }),
      throwsStateError,
    );
    expect(await hasShopData(db), isFalse);
    expect(await db.select(db.auditLog).get(), isEmpty);
    expect(await db.select(db.stockAdjustments).get(), isEmpty);
    expect(box.containsKey(kSampleShopKey), isFalse);
    expect(c.read(settingsProvider).onboardingComplete, isFalse);
    // And it can be loaded again afterwards.
    await load('KE');
    expect(await db.select(db.orders).get(), hasLength(kSampleOrderCount));
  });

  test('a data commit whose setup a kill cut short is finished from disk',
      () async {
    await load('IN');
    // As if killed before the settings: only the flag and the data.
    for (final k in box.keys.toList()) {
      if (k != kSampleShopKey) await box.delete(k);
    }
    c.read(settingsProvider.notifier).reload();
    await finishSampleShopSetup(
        db: db,
        settings: c.read(settingsProvider.notifier),
        box: box,
        shop: sampleShopFor('IN')!,
        country: country('IN'));
    final s = c.read(settingsProvider);
    expect(s.onboardingComplete, isTrue);
    expect(s.currencyCode, 'INR');
    expect(s.defaultTaxId, (await db.taxDao.getAll()).single.id);
  });

  test(
      'a German load cut short before setup: finished with 19% as the '
      'only default', () async {
    await load('DE');
    for (final k in box.keys.toList()) {
      if (k != kSampleShopKey) await box.delete(k);
    }
    c.read(settingsProvider.notifier).reload();
    await finishSampleShopSetup(
        db: db,
        settings: c.read(settingsProvider.notifier),
        box: box,
        shop: sampleShopFor('DE')!,
        country: country('DE'));
    final s = c.read(settingsProvider);
    final rates = await db.taxDao.getActive();
    expect(s.defaultTaxIds, [rates.first.id]);
    expect(rates.first.name, 'MwSt. 19%');
    expect((s.currencyCode, s.businessName), ('EUR', 'Eck-Café'));
  });

  test(
      'killed part-way through the German load (product rates written): '
      'nothing half loaded', () async {
    await expectLater(
      load('DE', afterOrder: (n) {
        if (n == 3) throw StateError('killed');
      }),
      throwsStateError,
    );
    expect(await hasShopData(db), isFalse);
    expect(await db.taxDao.getAllProductTaxes(), isEmpty);
    expect(box.containsKey(kSampleShopKey), isFalse);
  });

  test('a load clears the country hint a previous exit left', () async {
    await box.put(kSampleShopExitKey, 'PH');
    await load('PH');
    expect(box.containsKey(kSampleShopExitKey), isFalse);
  });

  group('paused while the flag is set', () {
    test('automatic backups do not run', () async {
      await load('US');
      await box.put(kAutoBackupEnabled, true);
      c.read(settingsProvider.notifier).reload();
      autoBackupLastError.value = null;
      final zip = await c.read(snapshotCoordinatorProvider).runAutoBackupIfDue(
            now: now,
          );
      expect(zip, isNull);
      // It stopped before trying anything (no backup folder exists in
      // this test, so getting further would have recorded a failure).
      expect(autoBackupLastError.value, isNull);
      expect(c.read(settingsProvider).autoBackupLastAt, isNull);
      // Without the flag the same call does try (and here fails: no
      // backup folder in a unit test).
      await c.read(settingsProvider.notifier).setSampleShop(null);
      await c.read(snapshotCoordinatorProvider).runAutoBackupIfDue(now: now);
      expect(autoBackupLastError.value, isNotNull);
      autoBackupLastError.value = null;
    });

    test('no backup is taken before a reset of the sample shop', () async {
      await load('US');
      expect(await c.read(preResetBackupNeededProvider)(), isFalse);
      await c.read(settingsProvider.notifier).setSampleShop(null);
      expect(await c.read(preResetBackupNeededProvider)(), isTrue);
    });

    test('usage counting is paused, and resumes without the flag', () async {
      final counter = c.read(usageCounterProvider);
      expect(counter.countingEnabled, isTrue);
      expect(c.read(usageCountingActiveProvider), isTrue);
      await load('NP');
      expect(c.read(usageCountingActiveProvider), isFalse);
      expect(counter.countingEnabled, isFalse);
      await c.read(settingsProvider.notifier).setSampleShop(null);
      expect(c.read(usageCountingActiveProvider), isTrue);
      expect(counter.countingEnabled, isTrue);
    });

    test('the store-review prompt is suppressed', () async {
      final review = c.read(reviewControllerProvider);
      expect(review.enabled!(), isTrue);
      await load('PH');
      expect(review.enabled!(), isFalse);
    });
  });

  test('automatic Cloud backup never uploads the sample shop', () async {
    await load('US');
    // Orders and products are there, but the shop is the sample's: the
    // automatic upload's empty-shop guard says nothing to back up.
    expect(await c.read(cloudShopIsEmptyProvider)(), isTrue);
    // The same data in a real shop is backed up.
    await c.read(settingsProvider.notifier).setSampleShop(null);
    expect(await c.read(cloudShopIsEmptyProvider)(), isFalse);
  });
}
