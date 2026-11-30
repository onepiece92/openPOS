import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/tax/presentation/tax_settings_screen.dart';

import '../../_support/temp_hive.dart';
import '../../_support/test_db.dart';

void main() {
  late AppDatabase db;
  late Box<dynamic> box;
  setUp(() async {
    db = openInMemoryDatabase();
    box = await openTempSettingsBox();
  });
  tearDown(() => db.close());

  Future<ProviderContainer> pumpScreen(WidgetTester tester) async {
    final c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      settingsBoxProvider.overrideWithValue(box),
    ]);
    addTearDown(c.dispose);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const TaxSettingsScreen())
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c, child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
    return c;
  }

  Future<int> addRate(String name, double rate,
          {bool inclusive = false, bool compound = false}) =>
      db.taxDao.upsertRate(TaxRatesCompanion.insert(
          name: name,
          rate: rate,
          inclusionType: Value(inclusive ? 'inclusive' : 'exclusive'),
          isCompound: Value(compound)));

  testWidgets('each rate has a toggle; every rate on is on new sales',
      (tester) async {
    final cgst = await addRate('CGST', 0.09);
    final sgst = await addRate('SGST', 0.09);
    final c = await pumpScreen(tester);

    await tester.tap(find.byKey(ValueKey('tax-default-$cgst')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('tax-default-$sgst')));
    await tester.pumpAndSettle();
    expect(c.read(defaultTaxIdsProvider), [cgst, sgst]);
    expect(c.read(selectedTaxRatesProvider), [cgst, sgst]);
    expect(box.get('default_tax_ids'), [cgst, sgst]);
    expect(box.get('default_tax_id'), cgst,
        reason: 'the first is kept under the old key, for a downgrade');

    await tester.tap(find.byKey(ValueKey('tax-default-$cgst')));
    await tester.pumpAndSettle();
    expect(c.read(defaultTaxIdsProvider), [sgst]);
    expect(box.get('default_tax_id'), sgst);

    await tester.tap(find.byKey(ValueKey('tax-default-$sgst')));
    await tester.pumpAndSettle();
    expect(c.read(defaultTaxIdsProvider), isEmpty);
    expect(box.get('default_tax_id'), isNull);
    c.read(selectedTaxRatesProvider.notifier).reset();
    expect(c.read(selectedTaxRatesProvider), isEmpty,
        reason: 'new carts start bare');
  });

  testWidgets('an inclusive on-top rate is refused next to an exclusive one',
      (tester) async {
    final sc = await addRate('Service', 0.10);
    final vat = await addRate('VAT', 0.13, inclusive: true, compound: true);
    final c = await pumpScreen(tester);
    expect(find.textContaining('Inclusive · on top'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('tax-default-$sc')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('tax-default-$vat')));
    await tester.pumpAndSettle();
    expect(c.read(defaultTaxIdsProvider), [sc]);
    expect(find.textContaining("can't go with Service"), findsOneWidget);
  });

  testWidgets('deactivating a rate takes it off products, and says so',
      (tester) async {
    final keep = await addRate('VAT', 0.13);
    final gone = await addRate('Cess', 0.01);
    final p1 = await db.productsDao.upsert(
        ProductsCompanion.insert(sku: 'A', name: 'A', price: 1));
    final p2 = await db.productsDao.upsert(
        ProductsCompanion.insert(sku: 'B', name: 'B', price: 1));
    await db.taxDao.setProductTaxes(p1, [gone]);
    await db.taxDao.setProductTaxes(p2, [keep, gone]);
    final c = await pumpScreen(tester);
    await c.read(settingsProvider.notifier).setDefaultTaxIds([keep, gone]);
    await tester.pumpAndSettle();

    await tester.tap(find.byType(PopupMenuButton<String>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Deactivate'));
    await tester.pumpAndSettle();
    expect(find.text('Turn off Cess?'), findsOneWidget);
    expect(
        find.text('2 products will stop using it. '
            'It will no longer be added to new sales.'),
        findsOneWidget);
    await tester.tap(find.text('Turn off'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Cess deactivated and removed from 2 products'),
        findsOneWidget);
    expect(await db.taxDao.getAllProductTaxes(), {
      p2: [keep]
    }, reason: 'A goes back to the default taxes; B keeps its other rate');
    expect(c.read(defaultTaxIdsProvider), [keep]);
  });

  testWidgets('the form saves "Charge on top of other taxes"', (tester) async {
    final c = await pumpScreen(tester);
    expect(c, isNotNull);
    await tester.tap(find.byKey(const ValueKey('empty-tax-action')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).at(0), 'VAT');
    await tester.enterText(find.byType(TextFormField).at(1), '13');
    expect(find.text('Charge on top of other taxes'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tax-compound')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add Rate'));
    await tester.pumpAndSettle();
    final rate = (await db.taxDao.getAll()).single;
    expect(rate.isCompound, isTrue);
    expect(find.textContaining('Exclusive · on top'), findsOneWidget);
  });

  testWidgets('Cancel on the confirm keeps the rate and its products',
      (tester) async {
    final cess = await addRate('Cess', 0.01);
    final p = await db.productsDao.upsert(
        ProductsCompanion.insert(sku: 'A', name: 'A', price: 1));
    await db.taxDao.setProductTaxes(p, [cess]);
    await pumpScreen(tester);
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Deactivate'));
    await tester.pumpAndSettle();
    expect(find.text('1 product will stop using it.'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect((await db.taxDao.getById(cess))!.isActive, isTrue);
    expect(await db.taxDao.getAllProductTaxes(), {
      p: [cess]
    });
  });

  Future<void> editToInclusiveOnTop(WidgetTester tester, int id) async {
    await tester.tap(find.byType(PopupMenuButton<String>).at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Exclusive (added on top)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Inclusive (embedded in price)').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tax-compound')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save Changes'));
    await tester.pumpAndSettle();
  }

  testWidgets('an edit that would make an invalid mix with the defaults is '
      'refused', (tester) async {
    final sc = await addRate('Service', 0.10);
    final vat = await addRate('VAT', 0.13);
    final c = await pumpScreen(tester);
    await c.read(settingsProvider.notifier).setDefaultTaxIds([sc, vat]);
    await tester.pumpAndSettle();

    await editToInclusiveOnTop(tester, vat);
    expect(find.byKey(const ValueKey('tax-edit-refusal')), findsOneWidget);
    expect(find.textContaining("can't go with Service"), findsOneWidget);
    final saved = (await db.taxDao.getById(vat))!;
    expect((saved.inclusionType, saved.isCompound), ('exclusive', false));
  });

  testWidgets('…or with a product\'s own rates that hold it', (tester) async {
    final sc = await addRate('Service', 0.10);
    final vat = await addRate('VAT', 0.13);
    final p = await db.productsDao.upsert(
        ProductsCompanion.insert(sku: 'A', name: 'A', price: 1));
    await db.taxDao.setProductTaxes(p, [sc, vat]);
    await pumpScreen(tester);

    await editToInclusiveOnTop(tester, vat);
    expect(find.textContaining("on a product's own rates"), findsOneWidget);
    expect((await db.taxDao.getById(vat))!.isCompound, isFalse);
  });

  testWidgets('the same edit is fine when no set would mix it', (tester) async {
    await addRate('Service', 0.10);
    final vat = await addRate('VAT', 0.13);
    await pumpScreen(tester);
    await editToInclusiveOnTop(tester, vat);
    final saved = (await db.taxDao.getById(vat))!;
    expect((saved.inclusionType, saved.isCompound), ('inclusive', true));
  });
}
