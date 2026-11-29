// "Tax rates for this product" on the product form: shown only with Taxes
// on, saved to product_taxes, and an own rate switched off is reported.
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cart/presentation/providers/held_orders_notifier.dart';
import 'package:pos_app/features/products/presentation/product_form_screen.dart';

import '../../_support/temp_hive.dart';
import '../../_support/test_db.dart';

void main() {
  late AppDatabase db;
  late Box<dynamic> settings;
  setUp(() async {
    db = openInMemoryDatabase();
    settings = await openTempSettingsBox(more: ['held_orders']);
  });
  tearDown(() => db.close());

  Future<void> pumpForm(WidgetTester tester, int productId,
      {bool taxes = true}) async {
    if (!taxes) {
      await settings.put(
          kFeaturesKey,
          FeatureFlags.only(Feature.values.toSet()..remove(Feature.taxes))
              .toStored());
    }
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 3000);
    addTearDown(tester.view.reset);
    final c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      settingsBoxProvider.overrideWithValue(settings),
      heldOrdersBoxProvider.overrideWithValue(Hive.box('held_orders')),
    ]);
    addTearDown(c.dispose);
    final router = GoRouter(initialLocation: '/edit', routes: [
      GoRoute(
          path: '/',
          builder: (_, __) => const Scaffold(body: Text('list')),
          routes: [
            GoRoute(
                path: 'edit',
                builder: (_, __) => ProductFormScreen(productId: productId)),
          ]),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c, child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
  }

  Future<int> rate(String name, double r) => db.taxDao
      .upsertRate(TaxRatesCompanion.insert(name: name, rate: r));

  testWidgets('picking rates saves them as the product\'s own',
      (tester) async {
    final food = await rate('Food', 0.07);
    await rate('Drinks', 0.19);
    final p = await db.productsDao
        .upsert(ProductsCompanion.insert(sku: 'B', name: 'Bread', price: 3.5));
    await pumpForm(tester, p);

    expect(find.text('Tax rates for this product'), findsOneWidget);
    expect(find.textContaining('None picked'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('product-tax-$food')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save Changes'));
    await tester.pumpAndSettle();
    expect(await db.taxDao.getAllProductTaxes(), {
      p: [food]
    });
  });

  testWidgets('Taxes off: not shown, and the product\'s rates are kept',
      (tester) async {
    final food = await rate('Food', 0.07);
    final p = await db.productsDao
        .upsert(ProductsCompanion.insert(sku: 'B', name: 'Bread', price: 3.5));
    await db.taxDao.setProductTaxes(p, [food]);
    await pumpForm(tester, p, taxes: false);

    expect(find.byKey(const ValueKey('product-tax-rates')), findsNothing);
    await tester.tap(find.text('Save Changes'));
    await tester.pumpAndSettle();
    expect(await db.taxDao.getAllProductTaxes(), {
      p: [food]
    });
  });

  testWidgets('an own rate switched off is reported and dropped on save',
      (tester) async {
    final old = await rate('Old cess', 0.01);
    final p = await db.productsDao
        .upsert(ProductsCompanion.insert(sku: 'B', name: 'Bread', price: 3.5));
    await db.taxDao.setProductTaxes(p, [old]);
    await (db.update(db.taxRates)..where((t) => t.id.equals(old)))
        .write(const TaxRatesCompanion(isActive: Value(false)));
    await rate('VAT', 0.13);
    await pumpForm(tester, p);

    expect(
        find.text('Old cess is switched off and no longer charged on this '
            'product; it uses the default taxes.'),
        findsOneWidget);
    await tester.tap(find.text('Save Changes'));
    await tester.pumpAndSettle();
    expect(await db.taxDao.getAllProductTaxes(), isEmpty);
  });
}
